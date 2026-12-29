import Foundation
import OSLog
import Security

/// Keychain status codes only; no item content reaches the log.
private let codexKeychainLog = Logger(subsystem: "com.magrathean.CodexexApp", category: "keychain")

/// Asks the system not to suspend or end the process until the returned closure has run.
public typealias CodexActivity = @Sendable (String) async -> (@Sendable () async -> Void)

public let codexNoActivity: CodexActivity = { _ in {} }

public enum CodexSecureRandom {
    public static func flowID() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw CodexSignInError.badResponse("Could not start sign-in securely.")
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum CodexSecureAccessibility: Sendable {
    case afterFirstUnlockThisDeviceOnly
    case whenUnlockedThisDeviceOnly
}

public protocol CodexSecureDataStoring: Sendable {
    func load(service: String, account: String) throws -> Data?
    func save(
        _ data: Data,
        service: String,
        account: String,
        accessibility: CodexSecureAccessibility
    ) throws
    func remove(service: String, account: String) throws
}

#if os(macOS)
/// Whether macOS may ask the person about the login Keychain. Only a sign-in may: nobody may be there to
/// answer a background check, and an open question would hold up every later call.
public enum CodexKeychainQuestions {
    @TaskLocal public static var areAllowed = false
    /// The system setting counts for the whole process, so one Keychain call runs at a time.
    private static let lock = NSLock()

    static func perform(
        setAllowed: (Bool) -> Void = { _ = SecKeychainSetUserInteractionAllowed($0) },
        _ call: () -> OSStatus
    ) -> OSStatus {
        lock.withLock {
            setAllowed(areAllowed)
            defer { setAllowed(false) }
            return call()
        }
    }
}
#endif

/// The login Keychain holds the sign-in or could take it, but is locked or did not give access.
public struct CodexKeychainRefusal: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }

    /// The iPhone has no such question, and its errors stay as they were.
    static func error(for status: OSStatus, message: String) -> Error {
        #if os(macOS)
        let refusals = [
            errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed, errSecUserCanceled
        ]
        if refusals.contains(status) { return CodexKeychainRefusal(message: message) }
        #endif
        return CodexSignInError.secureStoreFailure(message)
    }
}

public struct CodexKeychainDataStore: CodexSecureDataStoring, Sendable {
    private let namesNoSynchronisation: Bool

    /// The Mac names on its items that they are not synchronised. The iPhone queries stay without that.
    public init(namesNoSynchronisation: Bool = false) {
        self.namesNoSynchronisation = namesNoSynchronisation
    }

    public func load(service: String, account: String) throws -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = Self.perform { SecItemCopyMatching(query as CFDictionary, &item) }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            codexKeychainLog.error("Read failed with status \(status, privacy: .public)")
            throw CodexKeychainRefusal.error(for: status, message: "Could not read saved sign-in.")
        }
        return data
    }

    public func save(
        _ data: Data,
        service: String,
        account: String,
        accessibility: CodexSecureAccessibility
    ) throws {
        let query = baseQuery(service: service, account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibilityValue(accessibility)
        ]

        var addQuery = query
        attributes.forEach { addQuery[$0.key] = $0.value }
        try CodexKeychainSaveStateMachine.perform(
            update: { Self.perform { SecItemUpdate(query as CFDictionary, attributes as CFDictionary) } },
            add: { Self.perform { SecItemAdd(addQuery as CFDictionary, nil) } },
            retryUpdate: { Self.perform { SecItemUpdate(query as CFDictionary, attributes as CFDictionary) } }
        )
    }

    public func remove(service: String, account: String) throws {
        let query = baseQuery(service: service, account: account)
        let status = Self.perform { SecItemDelete(query as CFDictionary) }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            codexKeychainLog.error("Delete failed with status \(status, privacy: .public)")
            throw CodexKeychainRefusal.error(for: status, message: "Could not delete saved sign-in.")
        }
    }

    private static func perform(_ call: () -> OSStatus) -> OSStatus {
        #if os(macOS)
        return CodexKeychainQuestions.perform(call)
        #else
        return call()
        #endif
    }

    private func baseQuery(service: String, account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if namesNoSynchronisation { query[kSecAttrSynchronizable as String] = false }
        return query
    }

    public func accessibilityValue(_ accessibility: CodexSecureAccessibility) -> CFString {
        switch accessibility {
        case .afterFirstUnlockThisDeviceOnly:
            return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        case .whenUnlockedThisDeviceOnly:
            return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
    }
}

public enum CodexKeychainSaveStateMachine {
    public static func perform(
        update: () -> OSStatus,
        add: () -> OSStatus,
        retryUpdate: () -> OSStatus
    ) throws {
        let updateStatus = update()
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            codexKeychainLog.error("Update failed with status \(updateStatus, privacy: .public)")
            throw CodexKeychainRefusal.error(for: updateStatus, message: "Could not update saved sign-in.")
        }

        let addStatus = add()
        if addStatus == errSecSuccess { return }
        let retryStatus = addStatus == errSecDuplicateItem ? retryUpdate() : addStatus
        guard retryStatus == errSecSuccess else {
            codexKeychainLog.error("Add failed with status \(retryStatus, privacy: .public)")
            throw CodexKeychainRefusal.error(for: retryStatus, message: "Could not save sign-in.")
        }
    }
}

/// Remembers that OpenAI ended the sign-in, so that a later launch without tokens can say so.
/// Holds no account data.
public struct CodexSignInExpiryMarker: Sendable {
    public let key: String
    /// Nil names the app's own defaults.
    public var suiteName: String?

    public init(key: String, suiteName: String? = nil) {
        self.key = key
        self.suiteName = suiteName
    }

    public var isSet: Bool {
        get { defaults.bool(forKey: key) }
        nonmutating set {
            if newValue {
                defaults.set(true, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    private var defaults: UserDefaults {
        suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }
}

/// What the Keychain holds for the sign-in.
public enum CodexSavedSignIn: Sendable {
    case missing
    case damaged
    case tokens(CodexSignInTokens)

    public func usableTokens() throws -> CodexSignInTokens? {
        switch self {
        case .missing: return nil
        case .tokens(let tokens): return tokens
        case .damaged:
            throw CodexSignInError.secureStoreFailure("Saved sign-in is damaged. Reset or sign in again.")
        }
    }
}

/// A sign-in that an earlier version kept outside the Keychain.
public protocol CodexEarlierSignIn: Sendable {
    /// Moves it into the Keychain where that is safe, and returns the sign-in to use.
    func load(
        saved: () throws -> CodexSavedSignIn,
        save: (CodexSignInTokens) throws -> Void
    ) throws -> CodexSignInTokens?
    /// Throws when the sign-in itself could not be removed.
    func remove() throws
}

/// The iPhone keeps Keychain items when the app is deleted, so a new installation finds this sign-in again.
/// It is not cleared at a first launch: before the first unlock the preferences can look empty,
/// and such a check would sign out people who never deleted the app.
public struct CodexTokenStore: Sendable {
    private let backend: any CodexSecureDataStoring
    private let service: String
    private let account = "chatgpt-tokens"
    private let earlierSignIn: (any CodexEarlierSignIn)?

    public init(
        backend: any CodexSecureDataStoring,
        service: String,
        earlierSignIn: (any CodexEarlierSignIn)? = nil
    ) {
        self.backend = backend
        self.service = service
        self.earlierSignIn = earlierSignIn
    }

    public func load() throws -> CodexSignInTokens? {
        guard let earlierSignIn else { return try saved().usableTokens() }
        return try earlierSignIn.load(saved: { try saved() }, save: { try write($0) })
    }

    public func save(_ tokens: CodexSignInTokens) throws {
        try write(tokens)
        // The new sign-in replaces the earlier one. A file that stays behind is older and is not used.
        try? earlierSignIn?.remove()
    }

    /// The earlier sign-in goes first, so that a sign-out cannot bring it back.
    public func clear() throws {
        var firstError: Error?
        do { try earlierSignIn?.remove() } catch { firstError = error }
        do {
            try backend.remove(service: service, account: account)
        } catch {
            if firstError == nil { firstError = error }
        }
        if let firstError { throw firstError }
    }

    private func saved() throws -> CodexSavedSignIn {
        guard let data = try backend.load(service: service, account: account) else { return .missing }
        guard let tokens = try? JSONDecoder().decode(CodexSignInTokens.self, from: data) else { return .damaged }
        return .tokens(tokens)
    }

    private func write(_ tokens: CodexSignInTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        try backend.save(
            data,
            service: service,
            account: account,
            accessibility: .afterFirstUnlockThisDeviceOnly
        )
    }
}

public struct CodexPendingAuthRecord: Codable, Equatable, Sendable {
    public let flowID: String
    public let userCode: String
    public let deviceAuthID: String
    /// OpenAI can ask for a slower pace while the code is pending.
    public var interval: Int
    public let createdAt: Date
    public let expiresAt: Date
    public var lastPolledAt: Date?
    public var nextPollAt: Date?
    public var approved: CodexApprovedAuthRecord?
    public var exchangedTokens: CodexSignInTokens?

    public init(
        flowID: String,
        userCode: String,
        deviceAuthID: String,
        interval: Int,
        createdAt: Date,
        expiresAt: Date,
        lastPolledAt: Date?,
        nextPollAt: Date? = nil,
        approved: CodexApprovedAuthRecord? = nil,
        exchangedTokens: CodexSignInTokens? = nil
    ) {
        self.flowID = flowID
        self.userCode = userCode
        self.deviceAuthID = deviceAuthID
        self.interval = interval
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.lastPolledAt = lastPolledAt
        self.nextPollAt = nextPollAt
        self.approved = approved
        self.exchangedTokens = exchangedTokens
    }

    public var deviceAuthStart: CodexDeviceAuthStart {
        CodexDeviceAuthStart(
            flowID: flowID,
            verificationURL: CodexSignInService.verificationURL,
            userCode: userCode
        )
    }
}

public struct CodexApprovedAuthRecord: Codable, Equatable, Sendable {
    public let authorizationCode: String
    public let codeVerifier: String

    public init(_ response: CodexDeviceApprovedResponse) {
        authorizationCode = response.authorizationCode
        codeVerifier = response.codeVerifier
    }
}

public struct CodexPendingAuthStore: Sendable {
    public static let ttl: TimeInterval = 10 * 60
    static let invalidCodeMessage = "OpenAI returned an invalid sign-in code."
    static let longestInterval = 60

    private let backend: any CodexSecureDataStoring
    private let service: String
    private let account = "chatgpt-pending-device-auth"

    public init(backend: any CodexSecureDataStoring, service: String) {
        self.backend = backend
        self.service = service
    }

    public func load(now: Date = Date()) throws -> CodexPendingAuthRecord? {
        guard let data = try backend.load(service: service, account: account) else { return nil }
        let record: CodexPendingAuthRecord
        do {
            record = try JSONDecoder().decode(CodexPendingAuthRecord.self, from: data)
        } catch {
            try? clear()
            throw CodexSignInError.signInExpired
        }
        guard Self.isValid(record, now: now) else {
            try clear()
            throw CodexSignInError.signInExpired
        }
        return record
    }

    public func save(_ record: CodexPendingAuthRecord) throws {
        guard Self.isValid(record, now: record.createdAt) else {
            throw CodexSignInError.badResponse(Self.invalidCodeMessage)
        }
        try backend.save(
            JSONEncoder().encode(record),
            service: service,
            account: account,
            accessibility: .whenUnlockedThisDeviceOnly
        )
    }

    public func clear() throws {
        try backend.remove(service: service, account: account)
    }

    private static func isValid(_ record: CodexPendingAuthRecord, now: Date) -> Bool {
        let allowedFlowIDCharacters = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"
        )
        return record.expiresAt > now
            && record.createdAt <= now.addingTimeInterval(5 * 60)
            && record.expiresAt.timeIntervalSince(record.createdAt) <= ttl + 1
            && (32 ... 96).contains(record.flowID.count)
            && record.flowID.unicodeScalars.allSatisfy(allowedFlowIDCharacters.contains)
            && record.userCode.isEmpty == false
            && record.userCode.count <= 64
            && record.deviceAuthID.isEmpty == false
            && record.deviceAuthID.count <= 512
            && (1 ... longestInterval).contains(record.interval)
            && (record.lastPolledAt.map { $0 >= record.createdAt && $0 <= record.expiresAt } ?? true)
            && (record.nextPollAt.map { $0 >= record.createdAt && $0 <= record.expiresAt } ?? true)
            && (record.approved.map(Self.isValid) ?? true)
            && (record.exchangedTokens.map(Self.isValid) ?? true)
            && (record.exchangedTokens == nil || record.approved != nil)
    }

    private static func isValid(_ approved: CodexApprovedAuthRecord) -> Bool {
        approved.authorizationCode.isEmpty == false
            && approved.authorizationCode.utf8.count <= 16 * 1_024
            && approved.codeVerifier.isEmpty == false
            && approved.codeVerifier.utf8.count <= 8 * 1_024
    }

    private static func isValid(_ tokens: CodexSignInTokens) -> Bool {
        tokens.idToken.isEmpty == false
            && tokens.idToken.utf8.count <= 64 * 1_024
            && tokens.accessToken.isEmpty == false
            && tokens.accessToken.utf8.count <= 64 * 1_024
            && tokens.hasUsableRefreshToken
            && tokens.refreshToken.utf8.count <= 64 * 1_024
            && tokens.expiresAt >= tokens.createdAt
    }
}

public enum CodexCredentialRefreshResult: Sendable, Equatable {
    case ready(generation: UInt64, tokens: CodexSignInTokens)
    case superseded
}

public enum CodexPendingAuthResumeAction: Sendable, Equatable {
    case wait(nextPollAt: Date, isApproved: Bool)
    case poll(generation: UInt64, pending: CodexPendingAuthRecord)
    case exchange(generation: UInt64, approved: CodexApprovedAuthRecord)
    case persist(generation: UInt64, tokens: CodexSignInTokens)
}

private struct CodexTokenRefreshLease: Sendable {
    let id: UUID
    let task: Task<CodexSignInTokens, Error>
    /// Renewed tokens that still have to be saved, with the way to revoke them.
    var unsaved: (tokens: CodexSignInTokens, revoke: @Sendable (CodexSignInTokens) -> Void)?
}

private struct CodexPendingAuthOperationKey: Hashable, Sendable {
    let generation: UInt64
    let flowID: String
}

private struct CodexPendingAuthOperationLease: Sendable {
    let id: UUID
    let task: Task<CodexPollResult, Error>
}

private actor CodexPendingAuthSingleFlight {
    private var leases: [CodexPendingAuthOperationKey: CodexPendingAuthOperationLease] = [:]

    func lease(
        key: CodexPendingAuthOperationKey,
        operation: @escaping @Sendable () async throws -> CodexPollResult
    ) -> CodexPendingAuthOperationLease {
        if let existing = leases[key] { return existing }
        let lease = CodexPendingAuthOperationLease(
            id: UUID(),
            task: Task { try await operation() }
        )
        leases[key] = lease
        return lease
    }

    func remove(key: CodexPendingAuthOperationKey, id: UUID) {
        guard leases[key]?.id == id else { return }
        leases[key] = nil
    }
}

/// Serializes credential epochs across every foreground/background service
/// instance in this process. Network work happens outside this lock; writes
/// only commit when the epoch captured before the request is still current.
public final class CodexCredentialCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    /// Keyed by the refresh token, which may be used only once, so a new epoch joins a running refresh.
    /// Read and written only under `lock`.
    private var refreshLeases: [String: CodexTokenRefreshLease] = [:]
    private let pendingAuthSingleFlight = CodexPendingAuthSingleFlight()
    private let beginActivity: CodexActivity
    private var generation: UInt64 = 0
    /// Changes only when the saved sign-in is replaced or removed, not when its tokens are renewed.
    private var signIn: UInt64 = 0
    /// Changes when a sign-in is begun or cancelled, which supersedes the checks that are under way.
    private var pendingFlowEpoch: UInt64 = 0

    public init(beginActivity: @escaping CodexActivity = codexNoActivity) {
        self.beginActivity = beginActivity
    }

    public func loadTokens(
        from store: CodexTokenStore
    ) throws -> (generation: UInt64, signIn: UInt64, tokens: CodexSignInTokens?) {
        try lock.withLock { (generation, signIn, try store.load()) }
    }

    public func recoverPending(
        tokenStore: CodexTokenStore,
        pendingStore: CodexPendingAuthStore
    ) throws -> CodexPendingAuthRecord? {
        try lock.withLock {
            if try tokenStore.load() != nil {
                try pendingStore.clear()
                return nil
            }
            return try pendingStore.load()
        }
    }

    /// The pending sign-in of this flow. Nil when there is none, or when it has expired.
    public func pendingSignIn(
        flowID: String,
        store: CodexPendingAuthStore
    ) throws -> CodexPendingAuthRecord? {
        try lock.withLock { try Self.pending(flowID: flowID, store: store) }
    }

    public func beginPendingFlow(pendingStore: CodexPendingAuthStore) throws -> UInt64 {
        try lock.withLock {
            generation &+= 1
            pendingFlowEpoch &+= 1
            try pendingStore.clear()
            return generation
        }
    }

    public func refreshTokens(
        _ originalTokens: CodexSignInTokens,
        expectedGeneration: UInt64,
        store: CodexTokenStore,
        checksStore: Bool = false,
        operation: @escaping @Sendable (CodexSignInTokens) async throws -> CodexSignInTokens,
        revoke: @escaping @Sendable (CodexSignInTokens) -> Void = { _ in }
    ) async throws -> CodexCredentialRefreshResult {
        let endActivity = await beginActivity("Token refresh")
        defer { Task { await endActivity() } }

        let refreshToken = originalTokens.refreshToken
        // The check and the lease share one critical section. Between two, a running renewal could finish and
        // drop its lease, and this caller would send the used refresh token again.
        let started = try lock.withLock {
            () throws -> (signIn: UInt64, pendingFlowEpoch: UInt64, lease: CodexTokenRefreshLease)? in
            guard generation == expectedGeneration, try store.load() == originalTokens else { return nil }
            if checksStore { try store.save(originalTokens) }
            if let running = refreshLeases[refreshToken] { return (signIn, pendingFlowEpoch, running) }
            let lease = CodexTokenRefreshLease(id: UUID(), task: Task { try await operation(originalTokens) })
            refreshLeases[refreshToken] = lease
            return (signIn, pendingFlowEpoch, lease)
        }
        guard let started else { return .superseded }
        let lease = started.lease

        let refreshedTokens: CodexSignInTokens
        do {
            refreshedTokens = try await lease.task.value
        } catch {
            _ = lock.withLock { removeRefreshLease(refreshToken: refreshToken, id: lease.id) }
            throw error
        }
        // A Keychain failure leaves the lease in place, so the next check saves these tokens
        // instead of sending a refresh token that has already been used.
        return try lock.withLock { () throws -> CodexCredentialRefreshResult in
            let current: CodexSignInTokens?
            do {
                current = try store.load()
                if current == originalTokens { try store.save(refreshedTokens) }
            } catch {
                if signIn == started.signIn {
                    if refreshLeases[refreshToken]?.id == lease.id {
                        refreshLeases[refreshToken]?.unsaved = (refreshedTokens, revoke)
                    }
                } else if removeRefreshLease(refreshToken: refreshToken, id: lease.id) {
                    revoke(refreshedTokens)
                }
                throw error
            }
            // Nothing below can fail. Only the caller that removes the lease may revoke its tokens.
            let ownsLease = removeRefreshLease(refreshToken: refreshToken, id: lease.id)
            if current == refreshedTokens {
                // Another caller saved them. A check from before a new epoch stays superseded.
                guard pendingFlowEpoch == started.pendingFlowEpoch else { return .superseded }
                return .ready(generation: generation, tokens: refreshedTokens)
            }
            guard current == originalTokens else {
                // Signed out meanwhile, which revoked the old token: nobody will use the new one.
                // Within the same sign-in another caller has saved a newer one, so this one stays valid.
                if signIn != started.signIn, ownsLease { revoke(refreshedTokens) }
                return .superseded
            }
            // Sample data or a cancelled sign-in began a new epoch: keep the tokens, but not this check.
            guard generation == expectedGeneration else { return .superseded }
            generation &+= 1
            return .ready(generation: generation, tokens: refreshedTokens)
        }
    }

    /// Call only under `lock`.
    @discardableResult
    private func removeRefreshLease(refreshToken: String, id: UUID) -> Bool {
        guard refreshLeases[refreshToken]?.id == id else { return false }
        refreshLeases[refreshToken] = nil
        return true
    }

    /// Call only under `lock`, once the sign-in has ended. `handled` is revoked or in use already.
    private func discardUnsavedRenewals(except handled: String?) {
        for (refreshToken, lease) in refreshLeases {
            guard let unsaved = lease.unsaved else { continue }
            refreshLeases[refreshToken] = nil
            if unsaved.tokens.refreshToken != handled { unsaved.revoke(unsaved.tokens) }
        }
    }

    public func savePending(
        _ pending: CodexPendingAuthRecord,
        expectedGeneration: UInt64,
        to store: CodexPendingAuthStore
    ) throws -> Bool {
        try lock.withLock {
            guard generation == expectedGeneration else { return false }
            try store.save(pending)
            return true
        }
    }

    /// With `interruptible`, a cancelled caller also cancels the shared check.
    public func performPendingSignIn(
        flowID: String,
        interruptible: Bool = false,
        operation: @escaping @Sendable () async throws -> CodexPollResult
    ) async throws -> CodexPollResult {
        let key = lock.withLock {
            CodexPendingAuthOperationKey(generation: generation, flowID: flowID)
        }
        let lease = await pendingAuthSingleFlight.lease(key: key, operation: operation)
        do {
            let result = try await withTaskCancellationHandler {
                try await lease.task.value
            } onCancel: {
                if interruptible { lease.task.cancel() }
            }
            await pendingAuthSingleFlight.remove(key: key, id: lease.id)
            return result
        } catch {
            await pendingAuthSingleFlight.remove(key: key, id: lease.id)
            throw error
        }
    }

    public func claimPendingSignIn(
        flowID: String,
        store: CodexPendingAuthStore,
        now: Date = Date()
    ) throws -> CodexPendingAuthResumeAction {
        try lock.withLock {
            guard var pending = try store.load(now: now), pending.flowID == flowID else {
                throw CodexSignInError.signInExpired
            }
            let currentGeneration = generation
            if let exchangedTokens = pending.exchangedTokens {
                return .persist(generation: currentGeneration, tokens: exchangedTokens)
            }
            if let nextPollAt = pending.nextPollAt, nextPollAt > now {
                return .wait(nextPollAt: nextPollAt, isApproved: pending.approved != nil)
            }

            // The clock can have been set back since the code was created.
            let polledAt = max(now, pending.createdAt)
            pending.lastPolledAt = polledAt
            pending.nextPollAt = min(
                pending.expiresAt,
                polledAt.addingTimeInterval(TimeInterval(pending.interval))
            )
            try store.save(pending)
            if let approved = pending.approved {
                return .exchange(generation: currentGeneration, approved: approved)
            }
            return .poll(generation: currentGeneration, pending: pending)
        }
    }

    public func markApproved(
        _ approved: CodexApprovedAuthRecord,
        flowID: String,
        expectedGeneration: UInt64,
        store: CodexPendingAuthStore
    ) throws -> Bool {
        try lock.withLock {
            guard generation == expectedGeneration,
                  var pending = try store.load(),
                  pending.flowID == flowID else { return false }
            pending.approved = approved
            pending.exchangedTokens = nil
            try store.save(pending)
            return true
        }
    }

    public func markExchanged(
        _ tokens: CodexSignInTokens,
        flowID: String,
        expectedGeneration: UInt64,
        store: CodexPendingAuthStore
    ) throws -> Bool {
        try lock.withLock {
            guard generation == expectedGeneration,
                  var pending = try store.load(),
                  pending.flowID == flowID,
                  pending.approved != nil else { return false }
            pending.exchangedTokens = tokens
            try store.save(pending)
            return true
        }
    }

    public func deferPendingSignIn(
        flowID: String,
        expectedGeneration: UInt64,
        retryAfter: Date?,
        slowDown: Bool = false,
        store: CodexPendingAuthStore,
        now: Date = Date()
    ) throws -> Bool {
        try lock.withLock {
            guard generation == expectedGeneration,
                  var pending = try store.load(now: now),
                  pending.flowID == flowID else { return false }
            if slowDown {
                pending.interval = min(CodexPendingAuthStore.longestInterval, pending.interval + 5)
            }
            let intervalDate = now.addingTimeInterval(TimeInterval(pending.interval))
            var next = max(pending.nextPollAt ?? intervalDate, retryAfter ?? intervalDate)
            if slowDown { next = max(next, intervalDate) }
            pending.nextPollAt = min(pending.expiresAt, next)
            try store.save(pending)
            return true
        }
    }

    /// `didSave` runs as soon as the tokens are saved, before anything else can fail.
    public func finishSignIn(
        tokens: CodexSignInTokens,
        expectedGeneration: UInt64,
        tokenStore: CodexTokenStore,
        pendingStore: CodexPendingAuthStore,
        didSave: () -> Void = {}
    ) throws -> Bool {
        try lock.withLock {
            guard generation == expectedGeneration else { return false }
            try tokenStore.save(tokens)
            didSave()
            generation &+= 1
            signIn &+= 1
            discardUnsavedRenewals(except: tokens.refreshToken)
            try pendingStore.clear()
            return true
        }
    }

    public func clearPending(
        expectedGeneration: UInt64,
        store: CodexPendingAuthStore
    ) throws -> Bool {
        try lock.withLock {
            guard generation == expectedGeneration else { return false }
            try store.clear()
            return true
        }
    }

    public func cancelSignIn(pendingStore: CodexPendingAuthStore) throws {
        try lock.withLock {
            generation &+= 1
            pendingFlowEpoch &+= 1
            try pendingStore.clear()
        }
    }

    /// Cancels only the flow that is named, and does nothing for any other.
    public func cancelSignIn(flowID: String, pendingStore: CodexPendingAuthStore) throws {
        try lock.withLock {
            guard try Self.pending(flowID: flowID, store: pendingStore) != nil else { return }
            generation &+= 1
            pendingFlowEpoch &+= 1
            try pendingStore.clear()
        }
    }

    /// `revoke` receives the tokens that were saved, once the local copy is dealt with.
    public func signOut(
        tokenStore: CodexTokenStore,
        pendingStore: CodexPendingAuthStore,
        revoke: (CodexSignInTokens) -> Void = { _ in }
    ) throws {
        try lock.withLock {
            generation &+= 1
            signIn &+= 1
            let savedTokens = try? tokenStore.load()
            var firstError: Error?
            do { try tokenStore.clear() } catch { firstError = error }
            do { try pendingStore.clear() } catch { if firstError == nil { firstError = error } }
            if let savedTokens { revoke(savedTokens) }
            discardUnsavedRenewals(except: savedTokens?.refreshToken)
            if let firstError { throw firstError }
        }
    }

    /// Only while `refused` is still the saved sign-in: another check can have renewed it meanwhile.
    public func clearExpiredCredentials(
        _ refused: CodexSignInTokens,
        expectedGeneration: UInt64,
        tokenStore: CodexTokenStore,
        pendingStore: CodexPendingAuthStore
    ) throws -> Bool {
        try lock.withLock {
            guard generation == expectedGeneration, try tokenStore.load() == refused else { return false }
            generation &+= 1
            signIn &+= 1
            var firstError: Error?
            do { try tokenStore.clear() } catch { firstError = error }
            do { try pendingStore.clear() } catch { if firstError == nil { firstError = error } }
            if let firstError { throw firstError }
            return true
        }
    }

    public func isCurrent(_ expectedGeneration: UInt64) -> Bool {
        lock.withLock { generation == expectedGeneration }
    }

    public func isCurrentSignIn(_ expectedSignIn: UInt64) -> Bool {
        lock.withLock { signIn == expectedSignIn }
    }

    private static func pending(
        flowID: String,
        store: CodexPendingAuthStore
    ) throws -> CodexPendingAuthRecord? {
        do {
            let record = try store.load()
            return record?.flowID == flowID ? record : nil
        } catch CodexSignInError.signInExpired {
            return nil
        }
    }
}
