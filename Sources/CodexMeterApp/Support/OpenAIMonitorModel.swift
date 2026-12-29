import Foundation
import Observation
import CodexMeterCore

@MainActor @Observable
final class OpenAIMonitorModel {
    private(set) var hasKey = false
    private(set) var isValidated = false
    /// OpenAI refused the saved credential at the last check.
    private var wasRefused = false
    private(set) var deletionPending = false
    private(set) var isRefreshing = false
    private(set) var keyKind: OpenAIAPIKeyKind = .regular
    private(set) var organizationID: String?
    private(set) var report: OpenAIAPIReport?
    private(set) var balance: OpenAICreditBalance?
    private(set) var balanceError: String?
    private(set) var error: String?
    /// Why the last entered key was refused while the saved connection stays in use.
    private(set) var replacementError: String?
    private(set) var validatedAt: Date?
    /// When the saved connection was last tried, also when the check failed or could not send a request.
    /// A locked key or a cancelled check does not count, so the source stays due.
    private(set) var lastTriedAt: Date?
    /// Checks in a row that ended because OpenAI could not be reached or had a server error. A skipped, running
    /// or cancelled check does not count. A success, a refusal and any other failed request end the row.
    private(set) var unreachableChecks = 0
    private(set) var unofficialBalanceEnabled = false
    /// The kind being verified while a replacement is pending; the saved connection is unchanged until it succeeds.
    private(set) var pendingReplacementKind: OpenAIAPIKeyKind?
    /// Set when Refresh is pressed inside the 60-second guard.
    private(set) var nextCheckAt: Date?
    private(set) var refreshNotice: String?
    private(set) var billingSignIn: OpenAIBillingSignInOutcome = .idle
    private let clock: () -> Date
    private let client: OpenAIAPIClient
    private let loadCredential: () throws -> OpenAIAPICredential?
    private let persistCredential: (OpenAIAPICredential) throws -> Void
    private let deleteCredential: () throws -> Void
    private let loadConsent: () -> Bool
    private let persistConsent: (Bool) throws -> Void
    private let persistDeletionPending: (Bool) -> Void
    private var generation = 0
    private var lastAttempt: Date?
    private var preview = false
    private var refreshTask: Task<Void, Never>?
    private var consentRevokedInSession = false

    init(client: OpenAIAPIClient = OpenAIAPIClient(), store: OpenAIAPICredentialStore = OpenAIAPICredentialStore(), preview: Bool = false,
         load: (() throws -> OpenAIAPICredential?)? = nil,
         persist: ((OpenAIAPICredential) throws -> Void)? = nil,
         delete: (() throws -> Void)? = nil,
         loadConsent: (() -> Bool)? = nil,
         persistConsent: ((Bool) throws -> Void)? = nil,
         loadDeletionPending: (() -> Bool)? = nil,
         persistDeletionPending: ((Bool) -> Void)? = nil,
         clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        self.client = client
        self.loadCredential = load ?? { try store.load() }
        self.persistCredential = persist ?? { try store.save($0) }
        self.deleteCredential = delete ?? { try store.delete() }
        self.loadConsent = loadConsent ?? { UserDefaults.standard.bool(forKey: "codexex.unofficialOpenAIBalanceConsent.v2") }
        self.persistConsent = persistConsent ?? { UserDefaults.standard.set($0, forKey: "codexex.unofficialOpenAIBalanceConsent.v2") }
        // The shared mark belongs to the app's own Keychain item. A test that replaces the removal must never leave it behind.
        let removesSavedKey = delete == nil
        self.persistDeletionPending = persistDeletionPending ?? {
            if removesSavedKey { UserDefaults.standard.set($0, forKey: "codexex.openAIAPIKeyRemovalPending") }
        }
        self.preview = preview
        guard !preview else { return }
        unofficialBalanceEnabled = self.loadConsent()
        // An earlier disconnect could not remove the key, so finish it instead of using that key again.
        if loadDeletionPending?() ?? (removesSavedKey && UserDefaults.standard.bool(forKey: "codexex.openAIAPIKeyRemovalPending")) { disconnect(); return }
        do {
            if let credential = try loadCredential() {
                hasKey = true; keyKind = credential.kind; organizationID = credential.organizationID
                if credential.kind == .billingSession && !unofficialBalanceEnabled { self.error = Self.balanceDisabledMessage }
            }
        } catch { self.error = error.localizedDescription }
    }
    var connectionStatus: OpenAIConnectionStatus {
        OpenAIConnectionStatus(.init(hasKey: hasKey, kind: keyKind, isValidated: isValidated, isRefreshing: isRefreshing,
                                     hasReport: report != nil, hasBalance: balance != nil,
                                     balanceMonitoringEnabled: unofficialBalanceEnabled, hasError: error != nil,
                                     lastSuccessfulCheck: validatedAt))
    }
    /// A new billing sign-in helps only when OpenAI refused the saved session or balance access is off.
    var needsReconnect: Bool { hasKey && keyKind == .billingSession && (wasRefused || !unofficialBalanceEnabled) }
    /// The key exists but could not be read while the device was locked, which says nothing about the last reading.
    var keyIsLocked: Bool { error == OpenAIAPICredentialStore.CredentialError.locked.localizedDescription }
    /// Whether a check can return the dollars remaining. A locked key has an unknown kind, so it counts as one that can.
    var canCheckBalance: Bool { unofficialBalanceEnabled && (keyIsLocked || (hasKey && keyKind == .billingSession)) }
    var organizationText: String { organizationID.map { "Organization: \($0)" } ?? "Default billing organization" }
    /// Shown before unofficial balance access is enabled.
    var unofficialBalanceWarning: String { Self.unofficialBalanceRisk + (billingSignInImpact.map { "\n\n" + $0 } ?? "") }
    /// Shown beside Disconnect.
    var disconnectNote: String? {
        keyKind == .billingSession ? "Disconnect removes only the copy that Codexex keeps. The session may stay valid until you log out of all sessions at OpenAI." : nil
    }
    /// Continue may only imply a verified choice when nothing is pending or failed.
    var canContinue: Bool { isValidated && !isRefreshing && error == nil && replacementError == nil && pendingReplacementKind == nil }
    /// Warning shown before saving a key of `kind` over the saved one.
    func replacementImpact(for kind: OpenAIAPIKeyKind) -> String? {
        OpenAIReplacementImpact.describe(current: hasKey ? keyKind : nil, new: kind)
    }
    /// Shown before the billing sign-in opens. Nil when it would only renew a billing session or nothing is saved.
    var billingSignInImpact: String? { keyKind == .billingSession ? nil : replacementImpact(for: .billingSession) }
    func cancelBillingSignIn() { if !billingSignIn.isFinished && billingSignIn != .validating { billingSignIn = .cancelled } }
    func beginBillingSignIn() { billingSignIn = .waitingForSignIn }

    func setPreview(_ enabled: Bool) {
        guard enabled != preview else { return }
        preview = enabled
        cancelPendingRequest()
        lastAttempt = nil; lastTriedAt = nil; unreachableChecks = 0
        isValidated = false
        wasRefused = false
        report = nil
        balance = nil
        balanceError = nil
        error = nil
        if !enabled && !deletionPending {
            unofficialBalanceEnabled = !consentRevokedInSession && loadConsent()
            do {
                let credential = try loadCredential()
                hasKey = credential != nil; keyKind = credential?.kind ?? .regular; organizationID = credential?.organizationID
                if credential?.kind == .billingSession && !unofficialBalanceEnabled { self.error = Self.balanceDisabledMessage }
            }
            catch { self.error = error.localizedDescription }
        }
    }
    /// Stops the running check and clears its progress, its notice and the last refused key.
    private func cancelPendingRequest() {
        generation += 1
        refreshTask?.cancel()
        isRefreshing = false
        // The stopped check can no longer report an outcome, so the sign-in sheet must not wait for one.
        if billingSignIn == .validating { billingSignIn = .cancelled }
        pendingReplacementKind = nil
        replacementError = nil
        refreshNotice = nil; nextCheckAt = nil
    }
    private func setDeletionPending(_ pending: Bool) {
        deletionPending = pending
        persistDeletionPending(pending)
    }
    /// A refused new key says nothing about the saved connection, so it is not a failed check of it.
    private func reportSaveFailure(_ message: String) {
        if hasKey { replacementError = message } else { error = message }
    }
    /// `onSaved` runs only once the key has been verified and stored, so the caller can keep a refused key on screen.
    func saveKey(_ key: String, kind: OpenAIAPIKeyKind, organizationID: String? = nil, onSaved: @escaping @MainActor () -> Void = {}) {
        guard !preview else { return }
        replacementError = nil
        guard kind != .billingSession || unofficialBalanceEnabled else { if kind == .billingSession { billingSignIn = .failed(Self.balanceDisabledMessage) }; reportSaveFailure(Self.balanceDisabledMessage); return }
        let credential = OpenAIAPICredential(key: key.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, organizationID: organizationID)
        do {
            try OpenAIAPIClient.validateCredential(credential.key, kind: credential.kind)
            try OpenAIAPIClient.validateOrganizationID(credential.organizationID)
        }
        catch { reportSaveFailure(error.localizedDescription); return }
        generation += 1
        refreshTask?.cancel()
        isRefreshing = true
        if !hasKey { error = nil }
        refreshNotice = nil; nextCheckAt = nil
        pendingReplacementKind = hasKey ? kind : nil
        if kind == .billingSession { billingSignIn = .validating }
        let currentGeneration = generation
        let now = clock()
        let allowUnofficial = unofficialBalanceEnabled
        refreshTask = Task { [weak self, client] in
            do {
                let result = try await Self.fetch(client: client, credential: credential, now: now, allowUnofficial: allowUnofficial)
                guard let self, self.generation == currentGeneration, !self.preview, !Task.isCancelled else { return }
                // Persist only after the selected capability has succeeded, and only while still authorized.
                try self.persistCredential(credential)
                self.setDeletionPending(false)
                self.error = nil
                self.hasKey = true; self.keyKind = kind; self.organizationID = credential.organizationID; self.isValidated = true; self.report = result.report
                self.wasRefused = false
                self.balance = result.balance; self.balanceError = result.balanceError
                self.validatedAt = now; self.lastAttempt = now; self.lastTriedAt = now; self.unreachableChecks = 0; self.isRefreshing = false
                self.pendingReplacementKind = nil
                if kind == .billingSession { self.billingSignIn = .succeeded }
                onSaved()
            } catch {
                guard let self, self.generation == currentGeneration, !self.preview, !Task.isCancelled else { return }
                var message = (error as? OpenAIAPIError)?.localizedDescription
                    ?? (error as? OpenAIAPICredentialStore.CredentialError)?.localizedDescription
                    ?? "The read-only API check failed. Try again later."
                if self.hasKey { message += " " + OpenAIReplacementImpact.retainedNotice(current: self.keyKind) }
                self.reportSaveFailure(message)
                self.pendingReplacementKind = nil
                if kind == .billingSession { self.billingSignIn = .failed(message) }
                self.isRefreshing = false
            }
        }
    }
    /// Cancelling the caller also stops the request, so an expired background refresh ends at once. A caller
    /// that found a request of somebody else passes false: cancelling it then ends only the wait.
    func waitForPendingRequest(ownsRequest: Bool = true) async {
        guard let task = refreshTask else { return }
        guard ownsRequest else {
            let (requestEnd, end) = AsyncStream.makeStream(of: Never.self)
            Task { await task.value; end.finish() }
            for await _ in requestEnd {}
            return
        }
        let currentGeneration = generation
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if Task.isCancelled, isRefreshing, generation == currentGeneration { cancelPendingRequest(); lastTriedAt = nil }
    }

    /// The native confirmation dialog is the only UI entry point for enabling this.
    /// Withdrawal cancels every pending result before clearing unofficial data.
    func setUnofficialBalanceEnabled(_ enabled: Bool) {
        guard !preview, enabled != unofficialBalanceEnabled else { return }
        // Revocation takes effect in memory even if writing its preference fails.
        if !enabled { unofficialBalanceEnabled = false; consentRevokedInSession = true }
        cancelPendingRequest()
        balance = nil
        balanceError = enabled ? nil : Self.balanceDisabledMessage
        lastAttempt = nil; lastTriedAt = nil; unreachableChecks = 0
        if keyKind == .billingSession { isValidated = false; validatedAt = nil }
        do {
            try persistConsent(enabled)
            unofficialBalanceEnabled = enabled
            if enabled { consentRevokedInSession = false }
            error = nil
        } catch {
            self.error = "The unofficial balance preference could not be saved. Balance access is disabled for this session."
            unofficialBalanceEnabled = false
        }
    }

    func disconnect() {
        guard !preview else { return }
        cancelPendingRequest()
        hasKey = false; isValidated = false; wasRefused = false; organizationID = nil; report = nil; balance = nil; balanceError = nil; error = nil; validatedAt = nil; lastAttempt = nil; lastTriedAt = nil; unreachableChecks = 0
        do { try deleteCredential(); setDeletionPending(false) }
        catch {
            setDeletionPending(true)
            self.error = "Monitoring stopped, but Keychain could not remove the API key. Unlock the device and retry removal."
        }
    }
    /// The Disconnect button: balance access goes off, and the credential and the browser sign-in are removed.
    func disconnectAndClearSignIn() {
        setUnofficialBalanceEnabled(false)
        disconnect()
        Task { await OpenAIBillingWebsiteData.clear() }
    }
    /// A reset clears the stored settings, and with them the mark of a removal that did not finish.
    func keepPendingRemoval() {
        if deletionPending { persistDeletionPending(true) }
    }
    /// An automatic check that comes too early is skipped without a notice, because nobody asked for it.
    /// Returns whether this call started a request, and not one that was running already.
    @discardableResult
    func refresh(automatic: Bool = false) -> Bool {
        // A background launch can precede device unlock. Retry only the existing
        // saved credential; a pending disconnect must never resume access.
        if !preview, !deletionPending, !hasKey, error != nil {
            do {
                if let credential = try loadCredential() {
                    hasKey = true; keyKind = credential.kind; organizationID = credential.organizationID
                }
            } catch { return false }
        }
        guard !preview, hasKey, !isRefreshing else { return false }
        let now = clock()
        // A negative interval means that the clock was set back, which must not block checks.
        if let last = lastAttempt, (0..<60).contains(now.timeIntervalSince(last)) {
            guard !automatic else { return false }
            let next = last.addingTimeInterval(60)
            nextCheckAt = next
            refreshNotice = "The last check was moments ago. Next check available at \(next.formatted(date: .omitted, time: .standard))."
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(next.timeIntervalSince(now)))
                guard let self, self.nextCheckAt == next else { return }
                self.nextCheckAt = nil; self.refreshNotice = nil
            }
            return false
        }
        nextCheckAt = nil; refreshNotice = nil
        let credential: OpenAIAPICredential
        do {
            guard let stored = try loadCredential() else { hasKey = false; return false }
            guard stored.kind != .billingSession || unofficialBalanceEnabled else {
                self.error = Self.balanceDisabledMessage
                self.isValidated = false
                lastTriedAt = now
                return false
            }
            credential = stored
        } catch {
            self.error = error.localizedDescription
            if !keyIsLocked { lastTriedAt = now }
            return false
        }
        lastAttempt = now; lastTriedAt = now
        isRefreshing = true
        error = nil; replacementError = nil
        let currentGeneration = generation
        let allowUnofficial = unofficialBalanceEnabled
        refreshTask = Task { [weak self, client] in
            do {
                let result = try await Self.fetch(client: client, credential: credential, now: now, allowUnofficial: allowUnofficial)
                guard let self, self.generation == currentGeneration, !Task.isCancelled else { return }
                self.report = result.report; self.balance = result.balance; self.balanceError = result.balanceError
                self.isValidated = true; self.validatedAt = now; self.unreachableChecks = 0; self.isRefreshing = false
                self.wasRefused = false
            } catch {
                guard let self, self.generation == currentGeneration, !Task.isCancelled else { return }
                self.error = (error as? OpenAIAPIError)?.localizedDescription ?? "The read-only API check failed. Try again later."
                // The previous report and balance stay (with their own check times) so they are visibly retained, not silently dropped.
                self.isValidated = false; self.balanceError = nil; self.isRefreshing = false
                self.unreachableChecks = error as? OpenAIAPIError == .unavailable ? self.unreachableChecks + 1 : 0
                switch error as? OpenAIAPIError {
                case .unauthorized, .permissionDenied: self.balance = nil; self.wasRefused = true
                default: break
                }
            }
        }
        return true
    }
    /// Part of every text that a person reads before the billing sign-in.
    static let sessionTokenNote = "Codexex copies the session token that the billing page uses. This token gives access to your OpenAI account and stays in the Keychain until you replace it or disconnect."
    private static let unofficialBalanceRisk = "This is not an official or provider-approved method. It uses an undocumented billing endpoint and may breach account terms, resulting in account restrictions, suspension or a ban. \(sessionTokenNote) Sign-in cookies persist in the app’s own browser storage across retries and restarts. Disable stops monitoring; Disconnect, Remove saved browser sign-in or Reset App also clears the browser login. Private endpoints may change or stop working. Enable only if you accept these risks."
    private static let balanceDisabledMessage = "Unofficial balance access is disabled. Review the account-risk warning to enable it, or open API billing."
    private struct FetchResult: Sendable {
        let report: OpenAIAPIReport?
        let balance: OpenAICreditBalance?
        let balanceError: String?
    }
    private nonisolated static func fetch(client: OpenAIAPIClient, credential: OpenAIAPICredential, now: Date, allowUnofficial: Bool) async throws -> FetchResult {
        try Task.checkCancellation()
        try OpenAIAPIClient.validateCredential(credential.key, kind: credential.kind)
        if credential.kind == .billingSession {
            let balance = try await client.balance(key: credential.key, organizationID: credential.organizationID, now: now, allowUnofficial: allowUnofficial)
            return FetchResult(report: nil, balance: balance, balanceError: nil)
        }
        let report: OpenAIAPIReport?
        if credential.kind == .admin { report = try await client.report(key: credential.key, now: now) }
        else { try await client.validate(key: credential.key); report = nil }
        // An API key never goes to the private billing endpoint, even while unofficial access is on.
        return FetchResult(report: report, balance: nil, balanceError: allowUnofficial
            ? "An API key cannot show the dollars remaining. That needs the billing sign-in, which replaces the key."
            : "Automatic dollars remaining are not available through documented public APIs. Unofficial balance access is disabled.")
    }

}
