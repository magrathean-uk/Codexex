#if os(macOS)
import Foundation
import XPC

/// What the XPC service asks of the Mac sign-in.
public protocol CodexAccountSession: Sendable {
    func fetchSnapshot() async throws -> CodexServiceSnapshotResponse
    func beginSignIn() async throws -> CodexDeviceAuthStart
    func pollSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult
    func cancelSignIn(flowID: String) async throws
    func signOut() async throws
}

/// The sentence that the app shows. It decides by the text whether a sign-in can still be checked.
struct CodexMacSignInError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// The flow that stored the saved sign-in: an opaque random ID, no account data. A caller that got no
/// answer asks again, perhaps after the service was restarted, and must not take the flow for expired.
struct CodexFinishedSignInMarker: Sendable {
    static let key = "mac.finishedSignInFlow"

    /// Nil names the process's own defaults.
    let suiteName: String?

    var flowID: String? {
        get { defaults.string(forKey: Self.key) }
        nonmutating set {
            if let newValue {
                defaults.set(newValue, forKey: Self.key)
            } else {
                defaults.removeObject(forKey: Self.key)
            }
        }
    }

    private var defaults: UserDefaults {
        suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }
}

public final class CodexMacAccountSession: CodexAccountSession {
    static let keychainService = "com.magrathean.CodexexApp.macOS"
    static let expiryMarkerKey = "mac.signInExpired"
    private static let pendingMessage = "Still waiting for approval. Finish in Safari, then check again."

    /// One for the process, so that every connection shares one view of the sign-in.
    public static let sharedCoordinator = CodexCredentialCoordinator(beginActivity: keepProcessAlive)
    private static let sharedSession = CodexSignInService.makeSession()

    /// Keeps the service from being ended as idle while a request has no reply to hold it.
    private static let keepProcessAlive: CodexActivity = { _ in
        xpc_transaction_begin()
        return { xpc_transaction_end() }
    }

    private let service: CodexSignInService
    private let coordinator: CodexCredentialCoordinator
    private let tokenStore: CodexTokenStore
    private let pendingStore: CodexPendingAuthStore
    private let finished: CodexFinishedSignInMarker
    private let revocationLimit: Duration

    public convenience init(coordinator: CodexCredentialCoordinator = CodexMacAccountSession.sharedCoordinator) {
        self.init(
            session: Self.sharedSession,
            backend: CodexKeychainDataStore(namesNoSynchronisation: true),
            earlierSignIn: CodexLegacySignInFile(
                folder: URL.applicationSupportDirectory.appending(path: "Codexex/Helper", directoryHint: .isDirectory)
            ),
            coordinator: coordinator,
            suiteName: nil,
            beginActivity: Self.keepProcessAlive
        )
    }

    public init(
        session: URLSession,
        backend: any CodexSecureDataStoring,
        earlierSignIn: (any CodexEarlierSignIn)?,
        coordinator: CodexCredentialCoordinator,
        suiteName: String?,
        revocationLimit: Duration = .seconds(4),
        beginActivity: @escaping CodexActivity = codexNoActivity
    ) {
        let tokenStore = CodexTokenStore(
            backend: backend,
            service: Self.keychainService,
            earlierSignIn: earlierSignIn
        )
        let pendingStore = CodexPendingAuthStore(backend: backend, service: Self.keychainService)
        let finished = CodexFinishedSignInMarker(suiteName: suiteName)
        self.coordinator = coordinator
        self.tokenStore = tokenStore
        self.pendingStore = pendingStore
        self.finished = finished
        self.revocationLimit = revocationLimit
        service = CodexSignInService(
            client: CodexSignInService.Client(
                userAgent: "codexex-mac",
                executablePath: "Codexex",
                quotaRequestTimeout: 12,
                interruptsSignInCheck: true,
                keepsSignInAfterUnreadableReply: true,
                endsPendingSignInAfterReading: false,
                keepsRefusedSignIn: true,
                checksStoreBeforeRenewal: true
            ),
            session: session,
            keychain: tokenStore,
            pendingStore: pendingStore,
            credentialCoordinator: coordinator,
            expiryMarker: CodexSignInExpiryMarker(key: Self.expiryMarkerKey, suiteName: suiteName),
            beginActivity: beginActivity,
            didStoreSignIn: { finished.flowID = $0 }
        )
    }

    public func fetchSnapshot() async throws -> CodexServiceSnapshotResponse {
        let check = await service.checkQuota()
        try Task.checkCancellation()
        return try Self.response(for: check)
    }

    public func beginSignIn() async throws -> CodexDeviceAuthStart {
        do {
            let start = try await CodexKeychainQuestions.$areAllowed.withValue(true) {
                try await service.requestSignIn()
            }
            finished.flowID = nil
            return start
        } catch {
            try Task.checkCancellation()
            throw Self.beginError(error)
        }
    }

    public func pollSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        try await CodexKeychainQuestions.$areAllowed.withValue(true) { try await checkSignIn(flowID: flowID) }
    }

    private func checkSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        do {
            if finished.flowID == flowID, try savedTokens() != nil {
                return CodexDeviceAuthPollResult(status: .signedIn)
            }
            switch try await service.checkSignIn(flowID: flowID) {
            case .signedIn:
                return CodexDeviceAuthPollResult(status: .signedIn)
            case .pending:
                return CodexDeviceAuthPollResult(status: .pending, message: Self.pendingMessage)
            }
        } catch let failure as CodexSignInStepFailure {
            try Task.checkCancellation()
            if failure.step == .approval, (failure.underlying as? CodexSignInHTTPFailure)?.status == 429 {
                return CodexDeviceAuthPollResult(status: .pending, message: Self.pendingMessage)
            }
            throw Self.pollError(failure)
        }
    }

    /// Cancelling the flow that stored the saved sign-in signs out. Any other flow leaves it in place.
    public func cancelSignIn(flowID: String) async throws {
        do {
            if finished.flowID == flowID, try savedTokens() != nil {
                try await removeSignIn()
                return
            }
            // A run that stopped between saving the tokens and noting the flow left both.
            if let exchanged = try coordinator.pendingSignIn(flowID: flowID, store: pendingStore)?.exchangedTokens,
               try savedTokens()?.refreshToken == exchanged.refreshToken {
                try await removeSignIn()
                return
            }
            try await service.cancelSignIn(flowID: flowID)
        } catch {
            throw CodexMacSignInError(message: "failed to remove the cancelled sign-in")
        }
    }

    public func signOut() async throws {
        do {
            try await removeSignIn()
        } catch {
            throw CodexMacSignInError(message: "failed to remove the saved sign-in")
        }
    }

    private func removeSignIn() async throws {
        try await service.signOut(waitingForRevocation: revocationLimit)
        finished.flowID = nil
    }

    private func savedTokens() throws -> CodexSignInTokens? {
        try coordinator.loadTokens(from: tokenStore).tokens
    }

    static func response(for check: CodexQuotaCheck) throws -> CodexServiceSnapshotResponse {
        switch check.outcome {
        case .loaded(let snapshot):
            return CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
        case .signedOut:
            return failed(.signedOut, "Not signed in. Use the button below.", authMode: nil)
        case .authExpired:
            return failed(.signInExpired, "Your ChatGPT sign-in expired or was revoked. Sign in again.", authMode: nil)
        case .superseded:
            throw CancellationError()
        case .unavailable(_, _, let retry):
            let reply = response(for: check.failure ?? CodexQuotaFailure(stage: .quota, kind: .other))
            return CodexServiceSnapshotResponse(
                authMode: reply.authMode, snapshot: nil, errorMessage: reply.errorMessage,
                errorCode: reply.errorCode, retryAfter: retry.retryAfter
            )
        }
    }

    private static func response(for failure: CodexQuotaFailure) -> CodexServiceSnapshotResponse {
        switch (failure.stage, failure.kind) {
        case (_, .storageRefused):
            // Still signed in, so the app keeps the last reading and its reminder.
            return failed(
                .signInUnreadable,
                "macOS did not give access to your saved sign-in. Unlock the login Keychain and refresh, "
                    + "or sign out and sign in again."
            )
        case (.storage, _), (_, .storage):
            return failed(
                .signInUnreadable,
                "Your saved sign-in could not be read. Refresh to try again, or sign in again.",
                authMode: nil
            )
        case (_, .offline):
            return failed(.offline, "No internet connection. Try again when you are online.")
        case (_, .unreachable):
            return failed(.offline, "Could not reach OpenAI. Try again.")
        case (_, .timedOut):
            return failed(.timedOut, "OpenAI took too long to respond. Try again.")
        case (.renewal, .http(429)):
            return failed(.rateLimited, "ChatGPT sign-in refresh is rate-limited. Try again shortly.")
        case (.renewal, .http(500 ..< 600)):
            return failed(
                .serverUnavailable,
                "OpenAI sign-in service is temporarily unavailable. Try again shortly."
            )
        case (.renewal, _):
            return failed(.other, "Could not refresh ChatGPT sign-in. Check your connection and try again.")
        case (.quota, .http(403)):
            return failed(
                .refused,
                "Quota access is unavailable for this account. Your ChatGPT sign-in is still active."
            )
        case (.quota, .http(429)):
            return failed(.rateLimited, "Quota refresh is rate-limited. Try again shortly.")
        case (.quota, .http(500 ..< 600)):
            return failed(.serverUnavailable, "OpenAI quota service is temporarily unavailable. Try again shortly.")
        case (.quota, .http(401)):
            return failed(.other, "Quota access is temporarily unavailable. Your ChatGPT sign-in is still active.")
        case (.quota, .invalidReply):
            return failed(.invalidReply, "OpenAI sent an unexpected reply. Try again.")
        case (.quota, .noQuota(let block)):
            return failed(
                .noQuota,
                block?.message ?? "Signed in, but no quota windows were returned for this account."
            )
        case (.quota, _):
            return failed(.other, "Quota is temporarily unavailable. Refresh again shortly.")
        }
    }

    private static func failed(
        _ code: CodexServiceErrorCode,
        _ message: String,
        authMode: CodexAuthMode? = .chatGPT
    ) -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(authMode: authMode, snapshot: nil, errorMessage: message, errorCode: code)
    }

    private static func beginError(_ error: Error) -> Error {
        if let failure = error as? CodexSignInHTTPFailure {
            if failure.status == 404 {
                return CodexMacSignInError(
                    message: "device code login is not enabled for this Codex server. "
                        + "Use the browser login or verify the server URL."
                )
            }
            return CodexMacSignInError(message: "device code request failed with status \(statusText(failure.status))")
        }
        if let urlError = error as? URLError { return connectionError(urlError) }
        if error is DecodingError { return unexpectedReply }
        if error as? CodexSignInError == .badResponse(CodexPendingAuthStore.invalidCodeMessage) {
            return CodexMacSignInError(message: "device auth server returned invalid sign-in data")
        }
        return error
    }

    private static func pollError(_ failure: CodexSignInStepFailure) -> Error {
        let error = failure.underlying
        if let urlError = error as? URLError { return connectionError(urlError) }
        if let http = error as? CodexSignInHTTPFailure {
            let status = statusText(http.status)
            switch (failure.step, http.isTransient) {
            case (.approval, true):
                return CodexMacSignInError(message: "device auth temporarily failed with status \(status)")
            case (.approval, false):
                return CodexMacSignInError(message: "device auth failed with status \(status). Start again.")
            case (.exchange, true):
                return CodexMacSignInError(message: "token endpoint temporarily failed with status \(status)")
            case (.exchange, false):
                return CodexMacSignInError(message: "token endpoint returned status \(status). Start again.")
            }
        }
        if error is DecodingError { return unexpectedReply }
        if case .badResponse? = error as? CodexSignInError {
            // Tokens that cannot be used have ended the flow. An unreadable approval has not.
            return failure.step == .exchange
                ? CodexMacSignInError(message: "token endpoint returned invalid credentials. Start again.")
                : unexpectedReply
        }
        return error
    }

    private static let unexpectedReply = CodexMacSignInError(message: "OpenAI sent an unexpected reply. Try again.")

    private static func connectionError(_ error: URLError) -> CodexMacSignInError {
        switch CodexSignInService.kind(of: error) {
        case .offline:
            return CodexMacSignInError(message: "No internet connection. Try again when you are online.")
        case .timedOut:
            return CodexMacSignInError(message: "OpenAI took too long to respond. Try again.")
        default:
            return CodexMacSignInError(message: "Could not reach OpenAI. Try again.")
        }
    }

    /// The form in which the helper named a status. The app looks for "429" in it.
    static func statusText(_ status: Int) -> String {
        let reasons = [
            400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
            408: "Request Timeout", 409: "Conflict", 410: "Gone", 422: "Unprocessable Entity",
            425: "Too Early", 429: "Too Many Requests", 500: "Internal Server Error",
            501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout"
        ]
        return "\(status) \(reasons[status] ?? "<unknown status code>")"
    }
}
#endif
