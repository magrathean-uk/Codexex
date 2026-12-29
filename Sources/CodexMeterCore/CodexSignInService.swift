import Foundation

public enum CodexSignInError: LocalizedError, Equatable {
    case notSignedIn
    case signInExpired
    case badResponse(String)
    case requestFailed(Int)
    case secureStoreFailure(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Not signed in. Sign in with ChatGPT to read your Codex quota."
        case .signInExpired:
            return "Sign-in code expired. Start again."
        case .badResponse(let message), .secureStoreFailure(let message):
            return message
        case .requestFailed(let status):
            switch status {
            case 401:
                return "Sign-in expired. Sign in again."
            case 403:
                return "OpenAI denied the request. Try again later."
            case 408:
                return "OpenAI took too long to respond. Try again."
            case 425, 429:
                return "OpenAI is rate-limiting requests. Try again soon."
            case 500 ..< 600:
                return "OpenAI is having trouble right now. Try again soon."
            default:
                return "OpenAI returned \(status). Try again."
            }
        }
    }
}

public struct CodexRetryMetadata: Equatable, Sendable {
    public let retryAfter: Date?
    public let isTransient: Bool

    public init(retryAfter: Date?, isTransient: Bool) {
        self.retryAfter = retryAfter
        self.isTransient = isTransient
    }

    public static let immediate = CodexRetryMetadata(retryAfter: nil, isTransient: true)
}

public enum CodexSnapshotOutcome: Equatable, Sendable {
    case loaded(CodexSnapshot)
    case signedOut
    case authExpired(String)
    case unavailable(message: String, hasStoredCredentials: Bool, retry: CodexRetryMetadata)
    case superseded
}

/// Why a check brought no reading, for a caller that has its own sentences.
public struct CodexQuotaFailure: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case storage
        case renewal
        case quota
    }

    public enum Kind: Equatable, Sendable {
        case offline
        case unreachable
        case timedOut
        case http(status: Int)
        case invalidReply
        case noQuota(CodexUsageBlock?)
        case storage
        /// The Mac's login Keychain is locked or did not give access. The sign-in is still there.
        case storageRefused
        case other
    }

    public let stage: Stage
    public let kind: Kind

    public init(stage: Stage, kind: Kind) {
        self.stage = stage
        self.kind = kind
    }
}

public struct CodexQuotaCheck: Equatable, Sendable {
    public let outcome: CodexSnapshotOutcome
    public let failure: CodexQuotaFailure?

    public init(outcome: CodexSnapshotOutcome, failure: CodexQuotaFailure? = nil) {
        self.outcome = outcome
        self.failure = failure
    }
}

public enum CodexPollResult: Equatable, Sendable {
    case pending(String)
    case signedIn
}

struct CodexSignInHTTPFailure: LocalizedError {
    let status: Int
    let retryAfter: Date?
    let errorCode: String?

    var errorDescription: String? {
        CodexSignInError.requestFailed(status).localizedDescription
    }

    /// The rule of the Codex client. A 403 without a known code may come from a firewall or a bot check.
    var isAuthenticationFailure: Bool {
        status == 401
            || (status == 400 && errorCode == "invalid_grant")
            || errorCode.map(Self.rejectedRefreshTokenCodes.contains) ?? false
    }
    private static let rejectedRefreshTokenCodes: Set = [
        "refresh_token_expired", "refresh_token_reused", "refresh_token_invalidated"
    ]
    var isPendingDeviceAuthorization: Bool {
        status == 403 || status == 404 || errorCode == "authorization_pending"
    }
    var isTransient: Bool {
        status == 408 || status == 425 || status == 429 || (500 ..< 600).contains(status)
    }
}

/// A sign-in check that failed, with the request that failed.
struct CodexSignInStepFailure: Error {
    enum Step {
        case approval
        case exchange
    }

    let step: Step
    let underlying: Error
}

public actor CodexSignInService {
    /// What differs between the apps that use this service.
    public struct Client: Sendable {
        public let userAgent: String
        /// Named in a reading as the program that took it.
        public let executablePath: String
        public let quotaRequestTimeout: TimeInterval
        /// A cancelled caller also stops the request that asks whether the code was approved.
        public let interruptsSignInCheck: Bool
        /// A successful reply that cannot be read does not end the pending sign-in.
        public let keepsSignInAfterUnreadableReply: Bool
        /// A successful reading ends a sign-in that is still pending.
        public let endsPendingSignInAfterReading: Bool
        /// A sign-in that OpenAI refuses stays saved until a sign-out or a new sign-in, and with it the pending one.
        public let keepsRefusedSignIn: Bool
        /// Writes the saved sign-in once more before a renewal. A Keychain that refuses this stops the renewal
        /// before the refresh token, which works only once, has been used.
        public let checksStoreBeforeRenewal: Bool

        public init(
            userAgent: String,
            executablePath: String,
            quotaRequestTimeout: TimeInterval,
            interruptsSignInCheck: Bool = false,
            keepsSignInAfterUnreadableReply: Bool = false,
            endsPendingSignInAfterReading: Bool = true,
            keepsRefusedSignIn: Bool = false,
            checksStoreBeforeRenewal: Bool = false
        ) {
            self.userAgent = userAgent
            self.executablePath = executablePath
            self.quotaRequestTimeout = quotaRequestTimeout
            self.interruptsSignInCheck = interruptsSignInCheck
            self.keepsSignInAfterUnreadableReply = keepsSignInAfterUnreadableReply
            self.endsPendingSignInAfterReading = endsPendingSignInAfterReading
            self.keepsRefusedSignIn = keepsRefusedSignIn
            self.checksStoreBeforeRenewal = checksStoreBeforeRenewal
        }
    }

    public static let verificationURL = URL(string: "https://auth.openai.com/codex/device")!
    public static let requestTimeout: TimeInterval = 20
    public static let resourceTimeout: TimeInterval = 30
    private static let revokeTimeout: TimeInterval = 10

    private let client: Client
    private let session: URLSession
    private let keychain: CodexTokenStore
    private let pendingStore: CodexPendingAuthStore
    public nonisolated let credentialCoordinator: CodexCredentialCoordinator
    private let expiryMarker: CodexSignInExpiryMarker
    private let beginActivity: CodexActivity
    /// Called with the flow whose sign-in has just been saved.
    private let didStoreSignIn: @Sendable (String) -> Void
    /// The saved sign-in that the last loaded reading belongs to.
    private var readingSignIn: UInt64?
    private let issuer = URL(string: "https://auth.openai.com")!
    private let chatGPTBaseURL = URL(string: "https://chatgpt.com/backend-api")!
    private let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"

    public init(
        client: Client,
        session: URLSession,
        keychain: CodexTokenStore,
        pendingStore: CodexPendingAuthStore,
        credentialCoordinator: CodexCredentialCoordinator,
        expiryMarker: CodexSignInExpiryMarker,
        beginActivity: @escaping CodexActivity = codexNoActivity,
        didStoreSignIn: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.client = client
        self.session = session
        self.keychain = keychain
        self.pendingStore = pendingStore
        self.credentialCoordinator = credentialCoordinator
        self.expiryMarker = expiryMarker
        self.beginActivity = beginActivity
        self.didStoreSignIn = didStoreSignIn
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }

    public func fetchSnapshot() async throws -> CodexSnapshotOutcome {
        await checkQuota().outcome
    }

    public func checkQuota() async -> CodexQuotaCheck {
        var generation: UInt64
        let signIn: UInt64
        let storedTokens: CodexSignInTokens
        do {
            let loaded = try credentialCoordinator.loadTokens(from: keychain)
            generation = loaded.generation
            signIn = loaded.signIn
            guard let tokens = loaded.tokens else {
                return CodexQuotaCheck(outcome: expiryMarker.isSet ? Self.authExpired : .signedOut)
            }
            storedTokens = tokens
        } catch {
            return unavailable(error, stage: .storage)
        }

        guard storedTokens.hasUsableRefreshToken else {
            return endRefusedSignIn(storedTokens, generation: generation)
        }

        var tokens = storedTokens
        var didRefreshTokens = false
        if tokens.shouldRefresh {
            do {
                let refreshResult = try await credentialCoordinator.refreshTokens(
                    tokens,
                    expectedGeneration: generation,
                    store: keychain,
                    checksStore: client.checksStoreBeforeRenewal,
                    operation: { [self] tokens in
                        try await refresh(tokens: tokens)
                    },
                    revoke: renewalRevocation
                )
                switch refreshResult {
                case .ready(let refreshedGeneration, let refreshedTokens):
                    generation = refreshedGeneration
                    tokens = refreshedTokens
                    didRefreshTokens = true
                case .superseded:
                    return Self.superseded
                }
                try Task.checkCancellation()
            } catch let failure as CodexSignInHTTPFailure where failure.isAuthenticationFailure {
                return endRefusedSignIn(tokens, generation: generation)
            } catch is CancellationError {
                return Self.superseded
            } catch {
                guard credentialCoordinator.isCurrent(generation) else { return Self.superseded }
                return unavailable(error, stage: .renewal)
            }
        }

        let check = await fetchUsageSnapshot(
            tokens: tokens,
            generation: generation,
            mayRefreshAfterUnauthorized: didRefreshTokens == false
        )
        if case .loaded = check.outcome { readingSignIn = signIn }
        return check
    }

    /// Names the account exactly as `fetchSnapshot` does, so both resolve to the same history scope.
    public func savedAccount() async -> CodexAccount? {
        (try? credentialCoordinator.loadTokens(from: keychain))?.tokens?.account
    }

    /// Tells at any later moment whether the last loaded reading still belongs to the saved sign-in.
    /// A sign-out or a new sign-in through any service in this process ends that; a token renewal does not.
    public func lastReadingCheck() -> @Sendable () -> Bool {
        guard let readingSignIn else { return { false } }
        return { [credentialCoordinator] in credentialCoordinator.isCurrentSignIn(readingSignIn) }
    }

    private func fetchUsageSnapshot(
        tokens: CodexSignInTokens,
        generation: UInt64,
        mayRefreshAfterUnauthorized: Bool
    ) async -> CodexQuotaCheck {
        let url = chatGPTBaseURL.appending(path: "wham/usage")
        var request = URLRequest(url: url, timeoutInterval: client.quotaRequestTimeout)
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountID = tokens.accountID {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        if CodexChatGPTAuthParsing.usesFedRAMPRouting(idToken: tokens.idToken) {
            request.setValue("true", forHTTPHeaderField: "X-OpenAI-Fedramp")
        }

        do {
            let data = try await data(for: request)
            guard credentialCoordinator.isCurrent(generation) else { return Self.superseded }
            let snapshot = try CodexRateLimitPayloadMapper.snapshot(
                from: data,
                executablePath: client.executablePath,
                account: tokens.account
            )
            if client.endsPendingSignInAfterReading {
                _ = try? credentialCoordinator.clearPending(
                    expectedGeneration: generation,
                    store: pendingStore
                )
            }
            let limit = snapshot.codexLimit
            guard limit?.resolvedPeriods.isEmpty == false || hasUsableCredits(limit?.credits) else {
                return CodexQuotaCheck(
                    outcome: .unavailable(
                        message: limit?.usageBlock?.message ?? "No quota data yet. Try again.",
                        hasStoredCredentials: true,
                        retry: .immediate
                    ),
                    failure: CodexQuotaFailure(stage: .quota, kind: .noQuota(limit?.usageBlock))
                )
            }
            return CodexQuotaCheck(outcome: .loaded(snapshot))
        } catch let failure as CodexSignInHTTPFailure where failure.status == 401 {
            guard credentialCoordinator.isCurrent(generation) else { return Self.superseded }
            guard mayRefreshAfterUnauthorized else {
                return usageAuthorizationUnavailable(status: failure.status)
            }
            return await refreshAfterUsageRejection(
                tokens: tokens,
                generation: generation
            )
        } catch let failure as CodexSignInHTTPFailure where failure.status == 403 {
            guard credentialCoordinator.isCurrent(generation) else { return Self.superseded }
            return usageAuthorizationUnavailable(status: failure.status)
        } catch is CancellationError {
            return Self.superseded
        } catch {
            guard credentialCoordinator.isCurrent(generation) else { return Self.superseded }
            return unavailable(error, stage: .quota)
        }
    }

    private func hasUsableCredits(_ credits: CodexCredits?) -> Bool {
        guard let credits else { return false }
        return credits.unlimited || credits.balanceAmount != nil
    }

    private func refreshAfterUsageRejection(
        tokens: CodexSignInTokens,
        generation: UInt64
    ) async -> CodexQuotaCheck {
        do {
            let refreshResult = try await credentialCoordinator.refreshTokens(
                tokens,
                expectedGeneration: generation,
                store: keychain,
                checksStore: client.checksStoreBeforeRenewal,
                operation: { [self] tokens in
                    try await refresh(tokens: tokens)
                },
                revoke: renewalRevocation
            )
            switch refreshResult {
            case .ready(let refreshedGeneration, let refreshedTokens):
                try Task.checkCancellation()
                return await fetchUsageSnapshot(
                    tokens: refreshedTokens,
                    generation: refreshedGeneration,
                    mayRefreshAfterUnauthorized: false
                )
            case .superseded:
                return Self.superseded
            }
        } catch let failure as CodexSignInHTTPFailure where failure.isAuthenticationFailure {
            return endRefusedSignIn(tokens, generation: generation)
        } catch is CancellationError {
            return Self.superseded
        } catch {
            guard credentialCoordinator.isCurrent(generation) else { return Self.superseded }
            return unavailable(error, stage: .renewal)
        }
    }

    public func recoverPendingSignIn() async throws -> CodexDeviceAuthStart? {
        try credentialCoordinator.recoverPending(
            tokenStore: keychain,
            pendingStore: pendingStore
        )?.deviceAuthStart
    }

    public func beginSignIn() async throws -> CodexDeviceAuthStart {
        do {
            return try await requestSignIn()
        } catch let failure as CodexSignInHTTPFailure where failure.status == 401 || failure.status == 403 {
            throw CodexSignInError.badResponse(
                "OpenAI refused to start the sign-in. Check your network or VPN and try again."
            )
        }
    }

    /// `beginSignIn` with the failure as it happened.
    func requestSignIn() async throws -> CodexDeviceAuthStart {
        let generation = try credentialCoordinator.beginPendingFlow(pendingStore: pendingStore)

        let url = issuer.appending(path: "api/accounts/deviceauth/usercode")
        let payload = try JSONEncoder().encode(UserCodeRequest(clientID: clientID))
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let data = try await self.data(for: request)
        guard credentialCoordinator.isCurrent(generation) else { throw CancellationError() }
        let response = try JSONDecoder().decode(CodexDeviceUserCodeResponse.self, from: data)
        let now = Date()
        let record = CodexPendingAuthRecord(
            flowID: try CodexSecureRandom.flowID(),
            userCode: response.userCode,
            deviceAuthID: response.deviceAuthID,
            interval: min(max(response.interval, 1), 30),
            createdAt: now,
            expiresAt: now.addingTimeInterval(CodexPendingAuthStore.ttl),
            lastPolledAt: nil
        )
        guard try credentialCoordinator.savePending(
            record,
            expectedGeneration: generation,
            to: pendingStore
        ) else { throw CancellationError() }
        expiryMarker.isSet = false
        return record.deviceAuthStart
    }

    public func pollSignIn(flowID: String) async throws -> CodexPollResult {
        do {
            return try await checkSignIn(flowID: flowID)
        } catch let failure as CodexSignInStepFailure {
            guard failure.underlying is URLError else { throw failure.underlying }
            switch failure.step {
            case .approval:
                throw CodexSignInError.badResponse("Could not check sign-in. Check your connection and try again.")
            case .exchange:
                throw CodexSignInError.badResponse("Could not finish sign-in. Check your connection and try again.")
            }
        }
    }

    /// `pollSignIn` with the failure of a request as it happened.
    func checkSignIn(flowID: String) async throws -> CodexPollResult {
        try await credentialCoordinator.performPendingSignIn(
            flowID: flowID,
            interruptible: client.interruptsSignInCheck
        ) { [self] in
            try await performPollSignIn(flowID: flowID)
        }
    }

    private func performPollSignIn(flowID: String) async throws -> CodexPollResult {
        switch try credentialCoordinator.claimPendingSignIn(
            flowID: flowID,
            store: pendingStore
        ) {
        case .wait(let nextPollAt, let isApproved):
            return .pending(Self.pendingMessage(nextPollAt: nextPollAt, isApproved: isApproved, now: Date()))
        case .poll(let generation, let pending):
            return try await pollForApproval(
                flowID: flowID,
                generation: generation,
                pending: pending
            )
        case .exchange(let generation, let approved):
            return try await exchangeAndFinish(
                flowID: flowID,
                generation: generation,
                approved: approved
            )
        case .persist(let generation, let tokens):
            return try persistExchangedTokens(
                tokens,
                flowID: flowID,
                generation: generation
            )
        }
    }

    private func pollForApproval(
        flowID: String,
        generation: UInt64,
        pending: CodexPendingAuthRecord
    ) async throws -> CodexPollResult {

        let url = issuer.appending(path: "api/accounts/deviceauth/token")
        let payload = try JSONEncoder().encode(
            TokenPollRequest(deviceAuthID: pending.deviceAuthID, userCode: pending.userCode)
        )
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let approved: CodexDeviceApprovedResponse
        do {
            approved = try JSONDecoder().decode(
                CodexDeviceApprovedResponse.self,
                from: try await data(for: request)
            )
        } catch let failure as CodexSignInHTTPFailure
            where failure.errorCode == "slow_down" || failure.isPendingDeviceAuthorization {
            guard try credentialCoordinator.deferPendingSignIn(
                flowID: flowID,
                expectedGeneration: generation,
                retryAfter: failure.retryAfter,
                slowDown: failure.errorCode == "slow_down",
                store: pendingStore
            ) else { throw CancellationError() }
            return .pending("Still waiting. Finish in Safari, then check again.")
        } catch let failure as CodexSignInHTTPFailure where failure.isTransient {
            guard try credentialCoordinator.deferPendingSignIn(
                flowID: flowID,
                expectedGeneration: generation,
                retryAfter: failure.retryAfter,
                store: pendingStore
            ) else { throw CancellationError() }
            throw CodexSignInStepFailure(step: .approval, underlying: failure)
        } catch let error as URLError {
            throw CodexSignInStepFailure(step: .approval, underlying: error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if client.keepsSignInAfterUnreadableReply == false || Self.isUnreadableReply(error) == false {
                _ = try? credentialCoordinator.clearPending(
                    expectedGeneration: generation,
                    store: pendingStore
                )
            }
            throw CodexSignInStepFailure(step: .approval, underlying: error)
        }

        let approvedRecord = CodexApprovedAuthRecord(approved)
        guard try credentialCoordinator.markApproved(
            approvedRecord,
            flowID: flowID,
            expectedGeneration: generation,
            store: pendingStore
        ) else { throw CancellationError() }
        return try await exchangeAndFinish(
            flowID: flowID,
            generation: generation,
            approved: approvedRecord
        )
    }

    public func cancelSignIn() async throws {
        try credentialCoordinator.cancelSignIn(pendingStore: pendingStore)
    }

    /// Cancels only when the pending sign-in is this flow.
    public func cancelSignIn(flowID: String) async throws {
        try credentialCoordinator.cancelSignIn(flowID: flowID, pendingStore: pendingStore)
    }

    public func signOut() async throws {
        try await signOut(waitingForRevocation: nil)
    }

    /// The local copy goes first. With a limit, the call returns when the revocation has ended or the
    /// limit has passed; neither a failure nor the limit leaves a sign-in behind.
    public func signOut(waitingForRevocation limit: Duration?) async throws {
        var revocation: Task<Void, Never>?
        var failure: Error?
        do {
            try credentialCoordinator.signOut(
                tokenStore: keychain,
                pendingStore: pendingStore,
                revoke: { revocation = revokeRefreshToken(of: $0) }
            )
            expiryMarker.isSet = false
        } catch {
            failure = error
        }
        if let limit, let revocation {
            await Self.wait(for: revocation, atMost: limit)
        }
        if let failure { throw failure }
    }

    private static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let waiter = Task {
            await task.value
            continuation.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.finish()
        }
        for await _ in stream {}
        timer.cancel()
        _ = waiter
    }

    /// A pending save may outlive this service. Keep only what the request needs.
    private nonisolated var renewalRevocation: @Sendable (CodexSignInTokens) -> Void {
        { [session, beginActivity, issuer, clientID] tokens in
            _ = Self.revokeRefreshToken(
                of: tokens, session: session, beginActivity: beginActivity, issuer: issuer, clientID: clientID
            )
        }
    }

    /// Sends the revocation of the Codex client. A sign-out does not depend on its result.
    private nonisolated func revokeRefreshToken(of tokens: CodexSignInTokens) -> Task<Void, Never>? {
        Self.revokeRefreshToken(
            of: tokens, session: session, beginActivity: beginActivity, issuer: issuer, clientID: clientID
        )
    }

    private nonisolated static func revokeRefreshToken(
        of tokens: CodexSignInTokens, session: URLSession, beginActivity: @escaping CodexActivity,
        issuer: URL, clientID: String
    ) -> Task<Void, Never>? {
        guard tokens.hasUsableRefreshToken,
              let payload = try? JSONEncoder().encode(
                RevokeTokenRequest(token: tokens.refreshToken, clientID: clientID)
              ) else { return nil }
        var request = URLRequest(url: issuer.appending(path: "oauth/revoke"), timeoutInterval: Self.revokeTimeout)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return Task { [session, beginActivity, request] in
            let endActivity = await beginActivity("Revoke sign-in")
            _ = try? await session.data(for: request)
            await endActivity()
        }
    }

    private func exchangeAndFinish(
        flowID: String,
        generation: UInt64,
        approved: CodexApprovedAuthRecord
    ) async throws -> CodexPollResult {
        let tokens: CodexSignInTokens
        do {
            // The code works only once, so a cancelled caller does not stop its exchange.
            let request = Task { try await self.exchange(approved: approved) }
            tokens = try await request.value
        } catch let failure as CodexSignInHTTPFailure where failure.isTransient {
            guard try credentialCoordinator.deferPendingSignIn(
                flowID: flowID,
                expectedGeneration: generation,
                retryAfter: failure.retryAfter,
                store: pendingStore
            ) else { throw CancellationError() }
            throw CodexSignInStepFailure(step: .exchange, underlying: failure)
        } catch let error as URLError {
            throw CodexSignInStepFailure(step: .exchange, underlying: error)
        } catch {
            if client.keepsSignInAfterUnreadableReply == false || (error is DecodingError) == false {
                _ = try? credentialCoordinator.clearPending(
                    expectedGeneration: generation,
                    store: pendingStore
                )
            }
            throw CodexSignInStepFailure(step: .exchange, underlying: error)
        }

        let isStillWanted: Bool
        do {
            isStillWanted = try credentialCoordinator.markExchanged(
                tokens,
                flowID: flowID,
                expectedGeneration: generation,
                store: pendingStore
            )
        } catch {
            // The code expired during the exchange, or its record cannot be updated. The code works only
            // once, so the tokens are saved at once instead of being lost.
            do {
                return try persistExchangedTokens(tokens, flowID: flowID, generation: generation)
            } catch {
                _ = revokeRefreshToken(of: tokens)
                throw error
            }
        }
        guard isStillWanted else {
            // Signed out or cancelled meanwhile: nobody will use these tokens.
            _ = revokeRefreshToken(of: tokens)
            throw CancellationError()
        }
        return try persistExchangedTokens(tokens, flowID: flowID, generation: generation)
    }

    private func persistExchangedTokens(
        _ tokens: CodexSignInTokens,
        flowID: String,
        generation: UInt64
    ) throws -> CodexPollResult {
        guard try credentialCoordinator.finishSignIn(
            tokens: tokens,
            expectedGeneration: generation,
            tokenStore: keychain,
            pendingStore: pendingStore,
            didSave: { didStoreSignIn(flowID) }
        ) else { throw CancellationError() }
        return .signedIn
    }

    private func exchange(approved: CodexApprovedAuthRecord) async throws -> CodexSignInTokens {
        let url = issuer.appending(path: "oauth/token")
        let fields = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: approved.authorizationCode),
            URLQueryItem(name: "redirect_uri", value: issuer.appending(path: "deviceauth/callback").absoluteString),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code_verifier", value: approved.codeVerifier)
        ]

        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.httpBody = Self.formBody(fields)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let response = try JSONDecoder().decode(
            CodexTokenExchangeResponse.self,
            from: try await data(for: request)
        )
        return try CodexSignInTokens(response: response)
    }

    private func refresh(tokens: CodexSignInTokens) async throws -> CodexSignInTokens {
        guard tokens.hasUsableRefreshToken else { throw CodexSignInError.notSignedIn }
        let url = issuer.appending(path: "oauth/token")
        let fields = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: tokens.refreshToken),
            URLQueryItem(name: "client_id", value: clientID)
        ]

        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.httpBody = Self.formBody(fields)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let response = try JSONDecoder().decode(
            CodexTokenExchangeResponse.self,
            from: try await data(for: request)
        )
        return try CodexSignInTokens(response: response, previous: tokens)
    }

    /// Encodes fields as `application/x-www-form-urlencoded`, in their order.
    static func formBody(_ fields: [URLQueryItem]) -> Data? {
        var components = URLComponents()
        components.queryItems = fields
        // URLComponents leaves a plus sign as it is, and form data reads that as a space. A percent sign in a
        // value is already escaped here, so nothing is encoded twice.
        return components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
    }

    private func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw CodexSignInError.badResponse("OpenAI returned an invalid response.")
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw CodexSignInHTTPFailure(
                status: http.statusCode,
                retryAfter: Self.retryAfter(from: http),
                errorCode: Self.errorCode(from: data)
            )
        }
        return data
    }

    private func endRefusedSignIn(_ refused: CodexSignInTokens, generation: UInt64) -> CodexQuotaCheck {
        do {
            if client.keepsRefusedSignIn {
                let saved = try credentialCoordinator.loadTokens(from: keychain)
                guard saved.generation == generation, saved.tokens == refused else { return Self.superseded }
                return CodexQuotaCheck(outcome: Self.authExpired)
            }
            guard try credentialCoordinator.clearExpiredCredentials(
                refused,
                expectedGeneration: generation,
                tokenStore: keychain,
                pendingStore: pendingStore
            ) else { return Self.superseded }
            // Kept here because a background wake can end before its model applies this outcome.
            expiryMarker.isSet = true
            return CodexQuotaCheck(outcome: Self.authExpired)
        } catch {
            return unavailable(error, stage: .storage)
        }
    }

    private static let authExpired = CodexSnapshotOutcome.authExpired("Sign-in expired. Sign in again.")
    private static let superseded = CodexQuotaCheck(outcome: .superseded)

    private func unavailable(_ error: Error, stage: CodexQuotaFailure.Stage) -> CodexQuotaCheck {
        let failure = error as? CodexSignInHTTPFailure
        let retryAfter = failure?.retryAfter
        // A rate limit without a waiting time is no reason to ask again before the next regular check.
        let transient = failure.map { $0.isTransient && ($0.status != 429 || $0.retryAfter != nil) } ?? true
        return CodexQuotaCheck(
            outcome: .unavailable(
                message: Self.message(for: error),
                hasStoredCredentials: true,
                retry: CodexRetryMetadata(retryAfter: retryAfter, isTransient: transient)
            ),
            failure: CodexQuotaFailure(stage: stage, kind: error is CodexKeychainRefusal || stage != .storage ? Self.kind(of: error) : .storage)
        )
    }

    private func usageAuthorizationUnavailable(status: Int) -> CodexQuotaCheck {
        let message = status == 403
            ? "OpenAI denied access to quota data. Try again later."
            : "OpenAI did not accept the refreshed session. Try again later."
        return CodexQuotaCheck(
            outcome: .unavailable(
                message: message,
                hasStoredCredentials: true,
                retry: CodexRetryMetadata(retryAfter: nil, isTransient: false)
            ),
            failure: CodexQuotaFailure(stage: .quota, kind: .http(status: status))
        )
    }

    static func kind(of error: Error) -> CodexQuotaFailure.Kind {
        if let urlError = error as? URLError { return connectionKind(urlError.code) }
        if let failure = error as? CodexSignInHTTPFailure { return .http(status: failure.status) }
        if isUnreadableReply(error) { return .invalidReply }
        if case .secureStoreFailure? = error as? CodexSignInError { return .storage }
        if error is CodexKeychainRefusal { return .storageRefused }
        return .other
    }

    private static func connectionKind(_ code: URLError.Code) -> CodexQuotaFailure.Kind {
        switch code {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed,
             .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .timedOut:
            return .timedOut
        case .networkConnectionLost, .cannotConnectToHost, .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            return .unreachable
        default:
            return .other
        }
    }

    private static func isUnreadableReply(_ error: Error) -> Bool {
        if error is DecodingError { return true }
        if case .badResponse? = error as? CodexSignInError { return true }
        return false
    }

    /// Only the code leaves the reply; its text never reaches a message or a log.
    private nonisolated static func errorCode(from data: Data) -> String? {
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return reply["error"] as? String
            ?? (reply["error"] as? [String: Any])?["code"] as? String
            ?? reply["code"] as? String
    }

    public nonisolated static func retryAfter(from response: HTTPURLResponse) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.isEmpty == false else { return nil }
        if let seconds = TimeInterval(raw) {
            // "inf" and "nan" also parse as numbers, and a sleep of that length would stop the app.
            guard seconds.isFinite else { return nil }
            return Date().addingTimeInterval(min(max(0, seconds), 24 * 60 * 60))
        }
        return HTTPDateFormatter.date(from: raw)
    }

    private nonisolated static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "No internet connection. Try again when you are online."
            case .networkConnectionLost:
                return "The connection to OpenAI was interrupted. Try again."
            case .timedOut:
                return "OpenAI took too long to respond. Try again."
            default:
                return "Could not reach OpenAI. Try again."
            }
        }
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }

    private nonisolated static func pendingMessage(nextPollAt: Date, isApproved: Bool, now: Date) -> String {
        let seconds = max(1, Int(ceil(nextPollAt.timeIntervalSince(now))))
        let wait = seconds == 1 ? "1 second" : "\(seconds) seconds"
        return isApproved
            ? "Approved. Check again in \(wait) to finish signing in."
            : "Still waiting. Check again in \(wait)."
    }
}

public struct CodexSignInTokens: Codable, Equatable, Sendable {
    public let idToken: String
    public let accessToken: String
    public let refreshToken: String
    public let createdAt: Date
    public let expiresAt: Date
    public let email: String?
    public let accountID: String?
    public let planType: String?

    public var account: CodexAccount {
        CodexAccount(
            authType: "chatGPT",
            email: email,
            planType: planType,
            workspaceHash: CodexAccountScope.workspaceHash(accountID: accountID)
        )
    }
    public var shouldRefresh: Bool { Date() >= expiresAt.addingTimeInterval(-120) }
    public var hasUsableRefreshToken: Bool {
        refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    public init(
        idToken: String,
        accessToken: String,
        refreshToken: String,
        createdAt: Date,
        expiresAt: Date,
        email: String? = nil,
        accountID: String? = nil,
        planType: String? = nil
    ) {
        self.idToken = idToken
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.email = email
        self.accountID = accountID
        self.planType = planType
    }

    init(
        response: CodexTokenExchangeResponse,
        previous: CodexSignInTokens? = nil,
        now: Date = Date()
    ) throws {
        let resolvedRefreshToken = response.refreshToken ?? previous?.refreshToken
        let hasUsableIDToken = response.idToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            && response.idToken.utf8.count <= 64 * 1_024
        guard let resolvedIDToken = hasUsableIDToken ? response.idToken : previous?.idToken else {
            throw CodexSignInError.badResponse("OpenAI returned an invalid identity token. Try again.")
        }
        guard response.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              response.accessToken.utf8.count <= 64 * 1_024 else {
            throw CodexSignInError.badResponse("OpenAI returned an invalid access token. Try again.")
        }
        guard let resolvedRefreshToken,
              resolvedRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              resolvedRefreshToken.utf8.count <= 64 * 1_024 else {
            throw CodexSignInError.badResponse("OpenAI did not return a refresh token. Start sign-in again.")
        }
        let expiresIn = response.expiresIn ?? 3_600
        guard (1 ... 365 * 24 * 60 * 60).contains(expiresIn) else {
            throw CodexSignInError.badResponse("OpenAI returned an invalid session lifetime. Try again.")
        }
        idToken = resolvedIDToken
        accessToken = response.accessToken
        refreshToken = resolvedRefreshToken
        createdAt = now
        expiresAt = now.addingTimeInterval(TimeInterval(expiresIn))
        let claims = CodexChatGPTAuthParsing.claims(fromJWT: resolvedIDToken)
        email = claims.email ?? previous?.email
        accountID = claims.accountID ?? previous?.accountID
        planType = claims.planType ?? previous?.planType
    }
}

private enum HTTPDateFormatter {
    static func date(from value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return formatter.date(from: value)
    }
}

private struct UserCodeRequest: Encodable {
    let clientID: String

    enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
    }
}

private struct TokenPollRequest: Encodable {
    let deviceAuthID: String
    let userCode: String

    enum CodingKeys: String, CodingKey {
        case deviceAuthID = "device_auth_id"
        case userCode = "user_code"
    }
}

private struct RevokeTokenRequest: Encodable {
    let token: String
    let tokenTypeHint = "refresh_token"
    let clientID: String

    enum CodingKeys: String, CodingKey {
        case token
        case tokenTypeHint = "token_type_hint"
        case clientID = "client_id"
    }
}
