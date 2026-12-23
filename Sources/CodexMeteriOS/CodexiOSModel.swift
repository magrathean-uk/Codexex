import Foundation
import Observation
import UIKit
import CodexMeterCore

enum CodexiOSLiveAccountState: Equatable {
    case checking
    case signedOut
    case authExpired
    case unavailable
    case pendingSignIn
    case signedIn
}

protocol CodexiOSServiceProtocol: Sendable {
    /// The account of the sign-in saved on this device, read without contacting the provider.
    func savedAccount() async -> CodexAccount?
    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome
    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart?
    func beginSignIn() async throws -> CodexiOSDeviceAuthStart
    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult
    func cancelSignIn() async throws
    func signOut() async throws
}

extension CodexiOSServiceProtocol {
    /// A service that names no saved account never has stored readings attributed to it.
    func savedAccount() async -> CodexAccount? { nil }
}

extension CodexiOSService {
    /// Reads the app's own saved sign-in and names the account exactly as `fetchSnapshot` does,
    /// so both resolve to the same history scope.
    func savedAccount() async -> CodexAccount? {
        guard let tokens = try? CodexiOSCredentialCoordinator.shared.loadTokens(from: CodexiOSTokenStore()).tokens else {
            return nil
        }
        return CodexAccount(authType: "chatGPT", email: tokens.email, planType: tokens.planType)
    }
}

typealias CodexiOSOpenURLAction = @MainActor @Sendable (URL) async -> Bool
typealias CodexiOSCopyTextAction = @MainActor @Sendable (String) -> Void

private let codexiOSSharedUsageHistoryStore = CodexUsageHistoryStore()
private let codexiOSSharedLiveActivityManager = CodexiOSLiveActivitySerialManager(
    manager: CodexiOSLiveActivity()
)

@MainActor
@Observable
final class CodexiOSModel {
    private let service: any CodexiOSServiceProtocol
    private let defaults: UserDefaults
    private let openURLAction: CodexiOSOpenURLAction
    private let copyTextAction: CodexiOSCopyTextAction
    let historyStore: CodexUsageHistoryStore
    let liveActivityManager: any CodexiOSLiveActivityManaging
    private let backgroundRefreshScheduler: any CodexiOSBackgroundRefreshScheduling
    private let pushRegistrationManager: any CodexiOSPushRegistering
    private let widgetPublisher: any CodexiOSWidgetPublishing
    private let notificationScheduler: CodexiOSQuotaNotificationScheduler
    private let backgroundRefreshStatus: @MainActor () -> UIBackgroundRefreshStatus
    private var hasInstalledWidgets = false

    let apiMonitor: OpenAIMonitorModel

    var hasCompletedOnboarding: Bool
    var previewModeEnabled: Bool
    var snapshot: CodexSnapshot?
    var usageHistory: [CodexUsageHistorySample] = []
    /// Why history could not be read or saved, if it could not. The quota display is unaffected.
    var usageHistoryFailure: String?
    /// Opaque identity of the account that owns `usageHistory`; nil when no account is active.
    private(set) var activeAccountScope: CodexAccountScope?
    var isRefreshing = false
    var isSigningIn = false
    var isResetting = false
    /// Why the last reset was incomplete. Kept apart from `errorMessage`, which also carries quota errors.
    var resetFailureMessage: String?
    var statusMessage = "Checking saved account."
    /// The latest approval outcome, shared with the Mac wording; views choose feedback from it
    /// instead of comparing message text. Nil once a new request starts or sign-in completes.
    var signInApproval: CodexSignInApprovalOutcome?
    var errorMessage: String?
    var deviceCode: String?
    var verificationURL: URL?
    var flowID: String?
    /// True from the moment a new code is issued until the person opens the browser or puts it off.
    var isSignInCodePresented = false
    /// True once the browser has opened for the pending code; then checking is the next step.
    private(set) var hasOpenedSignInPage = false
    var lastUpdatedAt: Date?
    var retryAvailableAt: Date?
    private(set) var hasCheckedLiveActivityAvailability = false
    private(set) var isLiveActivityAvailable = false
    private(set) var isLiveActivityRunning = false
    private(set) var isLiveActivityTransitioning = false
    private(set) var isLiveActivityStale = false
    private(set) var liveActivityID: String?
    /// Live Activity start/stop problems. Scoped to the Live Activity control: they never
    /// mark the dashboard or widget readings stale.
    private(set) var liveActivityMessage: String?
    /// The widget tap the app was opened with, until the dashboard or recovery sheet has acted on it.
    private(set) var requestedWidgetLink: MonitoringWidgetLink?
    /// Advances at a subscription retry deadline so controls re-enable without another refresh.
    private(set) var retryCooldownEpoch = 0
    private var retryCooldownTask: Task<Void, Never>?
    private(set) var liveAccountState: CodexiOSLiveAccountState
    private(set) var quotaNotificationsEnabled: Bool
    private(set) var quotaNotificationAuthorizationState: CodexNotificationAuthorizationState = .unknown
    private(set) var isUpdatingQuotaNotifications = false
    /// Background App Refresh is off or restricted, so no check runs while the app is closed.
    private(set) var isBackgroundRefreshBlocked = false
    /// The first launch check has ended. Later checks show their progress in place.
    private(set) var hasFinishedStart = false

    private var liveActivityGeneration = 0
    private var liveActivityOperationCount = 0
    private var accountOperationGeneration: UInt64 = 0
    /// Separate from the account generation, so a cancelled request cannot end the progress of the next one.
    private var signInOperation = 0
    private var startTask: Task<Void, Never>?
    /// The reading rebuilt from history at launch, if one was shown.
    private var restoredReading: CodexSnapshot?
    private var retriesTransientAccountFailure = false
    private var isHandlingBackgroundRefresh = false

    init(
        service: any CodexiOSServiceProtocol = CodexiOSService(),
        defaults: UserDefaults = .standard,
        historyStore: CodexUsageHistoryStore = codexiOSSharedUsageHistoryStore,
        liveActivityManager: (any CodexiOSLiveActivityManaging)? = nil,
        liveActivityCoordinator: any CodexiOSLiveActivityManaging = codexiOSSharedLiveActivityManager,
        backgroundRefreshScheduler: any CodexiOSBackgroundRefreshScheduling = CodexiOSSystemBackgroundRefreshScheduler(),
        pushRegistrationManager: any CodexiOSPushRegistering = codexiOSSharedPushRegistrationManager,
        widgetPublisher: any CodexiOSWidgetPublishing = CodexiOSWidgetPublisher(),
        notificationCenter: any CodexiOSNotificationCenter = CodexiOSSystemNotificationCenter(),
        backgroundRefreshStatus: @escaping @MainActor () -> UIBackgroundRefreshStatus = {
            UIApplication.shared.backgroundRefreshStatus
        },
        apiMonitor: OpenAIMonitorModel? = nil,
        openURLAction: @escaping CodexiOSOpenURLAction = { url in
            await UIApplication.shared.open(url)
        },
        copyTextAction: @escaping CodexiOSCopyTextAction = { text in
            UIPasteboard.general.setItems(
                [["public.utf8-plain-text": text]],
                options: [
                    .localOnly: true,
                    .expirationDate: Date().addingTimeInterval(CodexiOSPendingAuthStore.ttl)
                ]
            )
        }
    ) {
        self.service = service
        self.defaults = defaults
        self.openURLAction = openURLAction
        self.copyTextAction = copyTextAction
        self.historyStore = historyStore
        self.liveActivityManager = if let liveActivityManager {
            CodexiOSLiveActivitySerialManager(manager: liveActivityManager)
        } else {
            liveActivityCoordinator
        }
        self.backgroundRefreshScheduler = backgroundRefreshScheduler
        self.pushRegistrationManager = pushRegistrationManager
        self.widgetPublisher = widgetPublisher
        self.backgroundRefreshStatus = backgroundRefreshStatus
        let notificationScheduler = CodexiOSQuotaNotificationScheduler(center: notificationCenter, defaults: defaults)
        self.notificationScheduler = notificationScheduler
        quotaNotificationsEnabled = notificationScheduler.isEnabled
        self.apiMonitor = apiMonitor ?? OpenAIMonitorModel()
        let storedPreviewModeEnabled = defaults.bool(forKey: CodexiOSSettingsKeys.previewModeEnabled)
        hasCompletedOnboarding = defaults.bool(forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        previewModeEnabled = storedPreviewModeEnabled
        liveAccountState = storedPreviewModeEnabled ? .signedOut : .checking
        self.apiMonitor.setPreview(storedPreviewModeEnabled)
        if storedPreviewModeEnabled {
            applyPreviewSnapshot()
        }
        observeWidgetData()
    }

    var isSignedIn: Bool {
        liveAccountState == .signedIn
    }

    var isCheckingSavedAccount: Bool {
        liveAccountState == .checking
    }

    var canAutoRefresh: Bool {
        guard previewModeEnabled == false else { return false }
        return isSignedIn
            || (liveAccountState == .unavailable && retriesTransientAccountFailure)
            || apiMonitor.hasKey
    }

    /// Sign-in, sign-out and reset own the account state until they finish. A check that starts meanwhile
    /// could bring the previous account's quota back or replace the sign-in instructions.
    var isAccountChanging: Bool {
        isSigningIn || hasPendingSignIn || isResetting
            || (liveAccountState == .signedOut && isLiveActivityTransitioning)
    }

    /// One cooldown shared by every subscription retry control.
    var isRetryCoolingDown: Bool {
        _ = retryCooldownEpoch
        guard let retryAvailableAt else { return false }
        return retryAvailableAt > Date()
    }

    /// True when any source that can be refreshed was last checked at least `interval` ago (or never).
    func isRefreshDue(interval: TimeInterval, now: Date = Date()) -> Bool {
        var checkDates: [Date?] = []
        if isSignedIn || liveAccountState == .unavailable { checkDates.append(lastUpdatedAt) }
        if apiMonitor.hasKey { checkDates.append(apiMonitor.balance?.fetchedAt ?? apiMonitor.validatedAt) }
        guard checkDates.isEmpty == false else { return false }
        return checkDates.contains { date in
            guard let date else { return true }
            let age = now.timeIntervalSince(date)
            // A check from the future means that the clock was set back since.
            return age >= interval || age < -CodexQuotaFreshness.futureTolerance
        }
    }

    /// Whether a Live Activity can be started now, and why not otherwise.
    var liveActivityStartUnavailableReason: String? {
        if previewModeEnabled {
            return "Live Activities are not available with sample data. Leave sample data to start one."
        }
        guard isSignedIn, let snapshot else {
            return "Sign in and check your allowance before starting a Live Activity."
        }
        guard CodexLiveActivityPresentation.state(snapshot: snapshot, showFiveHour: false) != nil else {
            return "A Live Activity needs a confirmed weekly allowance, and the latest reading has none."
        }
        return nil
    }

    var canStartLiveActivity: Bool { liveActivityStartUnavailableReason == nil }

    var hasPendingSignIn: Bool {
        liveAccountState == .pendingSignIn && flowID != nil
    }

    func start() async {
        if let startTask {
            await startTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStart()
        }
        startTask = task
        await task.value
    }

    private func performStart() async {
        defer { hasFinishedStart = true }
        let accountGeneration = accountOperationGeneration
        let previewModeAtStart = previewModeEnabled
        // Device-only and first, so no later step that waits for the network can hide the last reading.
        if previewModeAtStart == false {
            await restoreLastReading(accountGeneration: accountGeneration)
        }
        await recoverLiveActivity()
        await synchronizeWidgetAvailability()
        guard startupIsCurrent(
            accountGeneration: accountGeneration,
            previewModeAtStart: previewModeAtStart
        ) else { return }
        apiMonitor.setPreview(previewModeEnabled)
        if previewModeEnabled {
            applyPreviewSnapshot()
            await updateLiveActivity(with: snapshot)
            return
        }
        do {
            let pending = try await service.recoverPendingSignIn()
            guard startupIsCurrent(
                accountGeneration: accountGeneration,
                previewModeAtStart: previewModeAtStart
            ) else { return }
            if let pending {
                // This code can have been used in the browser before the app closed.
                applyPendingSignIn(pending, pageWasOpened: true, message: "Resuming ChatGPT sign-in.")
                await checkSignIn()
                return
            }
        } catch {
            guard startupIsCurrent(
                accountGeneration: accountGeneration,
                previewModeAtStart: previewModeAtStart
            ) else { return }
            if error as? CodexiOSError == .signInExpired {
                clearPendingSignIn()
                liveAccountState = .signedOut
                retriesTransientAccountFailure = false
                errorMessage = nil
                signInApproval = .expired
                statusMessage = CodexiOSError.signInExpired.localizedDescription
            } else {
                liveAccountState = .unavailable
                retriesTransientAccountFailure = false
                applyError(message(for: error))
            }
            return
        }
        guard startupIsCurrent(
            accountGeneration: accountGeneration,
            previewModeAtStart: previewModeAtStart
        ) else { return }
        await refresh(automatic: true)
    }

    /// Shows the newest stored reading of the saved account, with its own check time, while that
    /// account is being checked. Another account's history is never used.
    private func restoreLastReading(accountGeneration: UInt64) async {
        guard let account = await service.savedAccount(),
              let scope = CodexAccountScope(account: account) else { return }
        let history = await historyStore.loadResult(scope: scope)
        // A check, sign-out or preview that finished meanwhile has already decided what to show.
        guard startupIsCurrent(accountGeneration: accountGeneration, previewModeAtStart: false),
              snapshot == nil,
              activeAccountScope == nil,
              liveAccountState == .checking || liveAccountState == .unavailable,
              let reading = Self.lastReading(in: history.samples, account: account) else { return }
        activeAccountScope = scope
        usageHistory = history.samples
        usageHistoryFailure = history.failure
        restoredReading = reading
        snapshot = reading
        lastUpdatedAt = reading.capturedAt
    }

    /// Credits are left out: history keeps only a balance, not whether the credit was unlimited.
    private static func lastReading(in samples: [CodexUsageHistorySample], account: CodexAccount) -> CodexSnapshot? {
        guard let newest = samples.max(by: { $0.capturedAt < $1.capturedAt }) else { return nil }
        func window(_ stored: CodexUsageHistoryWindow?) -> CodexQuotaWindow? {
            stored.map {
                CodexQuotaWindow(
                    usedPercent: $0.usedPercent,
                    windowDurationMinutes: $0.windowDurationMinutes,
                    resetsAt: $0.resetsAt
                )
            }
        }
        let limit = CodexLimit(
            id: "codex",
            rawLimitName: nil,
            bucket: .codex,
            primary: window(newest.fiveHour),
            secondary: window(newest.weekly),
            // The period of each stored window was already established when it was recorded.
            untaggedWindowFallback: .positional
        )
        guard limit.resolvedPeriods.isEmpty == false else { return nil }
        return CodexSnapshot(
            capturedAt: newest.capturedAt,
            executablePath: "Codexex iOS",
            account: account,
            limits: [limit]
        )
    }

    /// The shown reading, unless it was only rebuilt from history. Widgets, Live Activities and
    /// reminders keep what they last published until a check confirms a reading.
    private var checkedSnapshot: CodexSnapshot? {
        snapshot == restoredReading ? nil : snapshot
    }

    /// `automatic` is for checks that nobody asked for, so the API monitor explains no wait.
    func refresh(automatic: Bool = false) async {
        await refresh(includeAPIMonitor: true, prioritizeQuota: false, automatic: automatic)
    }

    private func refresh(includeAPIMonitor: Bool, prioritizeQuota: Bool, automatic: Bool) async {
        guard isRefreshing == false else { return }
        guard previewModeEnabled == false else {
            applyPreviewSnapshot()
            return
        }
        let generation = accountOperationGeneration
        isRefreshing = true
        defer {
            isRefreshing = false
            publishWidgetData()
            scheduleBackgroundLiveActivityRefreshIfNeeded()
        }
        // Each source loads on its own: the API check runs in its own task, so a slow or failed
        // API never delays the subscription reading (and the inverse). In the foreground both start
        // together; a short background budget reads the subscription first, then the API.
        if includeAPIMonitor && !prioritizeQuota { apiMonitor.refresh(automatic: automatic) }
        await refreshSubscription(generation: generation)
        guard !Task.isCancelled, generation == accountOperationGeneration, !previewModeEnabled else { return }
        if includeAPIMonitor && prioritizeQuota {
            apiMonitor.refresh(automatic: automatic)
            await apiMonitor.waitForPendingRequest()
        }
    }

    private func refreshSubscription(generation: UInt64) async {
        if let retryAvailableAt, retryAvailableAt > Date() {
            statusMessage = "Try again \(Self.relativeDescription(for: retryAvailableAt))."
            scheduleRetryCooldownRecovery()
            return
        }
        defer { scheduleRetryCooldownRecovery() }
        let checkStartedAt = Date()
        do {
            let outcome = try await service.fetchSnapshot()
            guard Task.isCancelled == false,
                  generation == accountOperationGeneration,
                  previewModeEnabled == false else { return }
            await applySnapshotOutcome(outcome, checkStartedAt: checkStartedAt)
        } catch {
            guard Task.isCancelled == false,
                  generation == accountOperationGeneration,
                  previewModeEnabled == false else { return }
            if liveAccountState == .checking {
                liveAccountState = .unavailable
                retriesTransientAccountFailure = true
            }
            applyError(message(for: error))
            await markLiveActivityStale(checkStartedAt: checkStartedAt)
        }
    }

    private func scheduleRetryCooldownRecovery() {
        retryCooldownTask?.cancel()
        retryCooldownTask = nil
        guard let deadline = retryAvailableAt, deadline > Date() else { return }
        retryCooldownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow + 0.05))
            guard Task.isCancelled == false, let self else { return }
            self.retryCooldownEpoch &+= 1
        }
    }

    func beginSignIn() async {
        guard isSigningIn == false else { return }
        accountOperationGeneration &+= 1
        let generation = accountOperationGeneration
        retriesTransientAccountFailure = false
        let operation = beginSignInOperation()
        errorMessage = nil
        retryAvailableAt = nil
        statusMessage = "Starting ChatGPT sign-in."
        signInApproval = nil
        defer { endSignInOperation(operation) }

        do {
            let auth = try await service.beginSignIn()
            guard generation == accountOperationGeneration else { return }
            // Safari asks for this code, so it opens only once the person has seen it here.
            applyPendingSignIn(
                auth, pageWasOpened: false, message: "Copy the code, then open your browser to enter it."
            )
            signInApproval = .waiting
            isSignInCodePresented = true
        } catch {
            guard generation == accountOperationGeneration else { return }
            clearPendingSignIn()
            liveAccountState = .signedOut
            applyError(message(for: error))
        }
    }

    func checkSignIn() async {
        guard let flowID else { return }
        guard isSigningIn == false else { return }
        let generation = accountOperationGeneration
        let operation = beginSignInOperation()
        errorMessage = nil
        defer { endSignInOperation(operation) }

        do {
            switch try await service.pollSignIn(flowID: flowID) {
            case .pending(let message):
                guard generation == accountOperationGeneration else { return }
                liveAccountState = .pendingSignIn
                retriesTransientAccountFailure = false
                statusMessage = message
                signInApproval = .stillPending
            case .signedIn:
                guard generation == accountOperationGeneration else { return }
                liveAccountState = .signedIn
                retriesTransientAccountFailure = false
                signInApproval = nil
                statusMessage = "Signed in."
                clearPendingSignIn()
                completeOnboarding()
                await refresh(automatic: true)
            }
        } catch {
            guard generation == accountOperationGeneration else { return }
            if error as? CodexiOSError == .signInExpired {
                clearPendingSignIn()
                liveAccountState = .signedOut
                retriesTransientAccountFailure = false
                errorMessage = nil
                signInApproval = .expired
                statusMessage = CodexiOSError.signInExpired.localizedDescription
            } else {
                liveAccountState = .pendingSignIn
                retriesTransientAccountFailure = false
                applyError(message(for: error))
            }
        }
    }

    func restartSignIn() async {
        await cancelSignIn()
        await beginSignIn()
    }

    private func beginSignInOperation() -> Int {
        signInOperation += 1
        isSigningIn = true
        return signInOperation
    }

    private func endSignInOperation(_ operation: Int) {
        if operation == signInOperation { isSigningIn = false }
    }

    func cancelSignIn() async {
        accountOperationGeneration &+= 1
        // A check may still be running; it no longer counts, so "Start again" can begin at once.
        signInOperation += 1
        isSigningIn = false
        clearPendingSignIn()
        liveAccountState = .signedOut
        retriesTransientAccountFailure = false
        errorMessage = nil
        retryAvailableAt = nil
        statusMessage = "Sign-in cancelled."
        signInApproval = .cancelled
        do {
            try await service.cancelSignIn()
        } catch {
            liveAccountState = .unavailable
            retriesTransientAccountFailure = false
            applyError(message(for: error))
        }
    }

    func checkSignInAfterReturn() async {
        guard hasPendingSignIn else { return }
        statusMessage = "Checking sign-in."
        await checkSignIn()
    }

    func handleSceneDidBecomeActive(
        autoCheckSignInOnReturn: Bool,
        refreshWhenActive: Bool
    ) async {
        await synchronizeWidgetAvailability()
        // The system may have ended the activity (expiry or the user); reconcile before anything reads the flags.
        await recoverLiveActivity()
        await refreshQuotaNotificationAuthorization()
        guard previewModeEnabled == false else { return }
        if autoCheckSignInOnReturn, hasPendingSignIn {
            await checkSignInAfterReturn()
        } else if refreshWhenActive, canAutoRefresh {
            guard isRefreshDue(interval: liveActivityCadence) else { return }
            await refresh(automatic: true)
        }
    }

    func copyCode() {
        guard let deviceCode else { return }
        copyTextAction(deviceCode)
        statusMessage = "Code copied. Paste it in Safari."
        signInApproval = .codeCopied
    }

    func copyCodeAndOpenSignInPage() async {
        copyCode()
        await openSignInPage()
    }

    func openSignInPage() async {
        guard let verificationURL else { return }
        isSignInCodePresented = false
        let generation = accountOperationGeneration
        let didOpen = await openURLAction(verificationURL)
        guard generation == accountOperationGeneration,
              self.verificationURL == verificationURL else { return }
        if didOpen { hasOpenedSignInPage = true }
        statusMessage = didOpen
            ? "Safari opened. Enter the device code to continue."
            : Self.manualSignInMessage
        signInApproval = didOpen ? .waiting : .browserUnavailable
    }

    func signOut() async {
        accountOperationGeneration &+= 1
        let generation = accountOperationGeneration
        invalidateLiveActivityOperations()
        backgroundRefreshScheduler.cancel()
        liveAccountState = .signedOut
        retriesTransientAccountFailure = false
        snapshot = nil
        lastUpdatedAt = nil
        clearActiveAccountHistory()
        clearPendingSignIn()
        notificationScheduler.clear()
        publishWidgetData()
        // The tokens go first. Everything after this may wait or fail without leaving them on the device.
        var failure: String?
        do { try await service.signOut() } catch { failure = message(for: error) }
        await stopLiveActivity(announce: false)
        guard generation == accountOperationGeneration else { return }
        if let failure {
            liveAccountState = .unavailable
            retriesTransientAccountFailure = false
            applyError(failure)
        } else {
            errorMessage = nil
            retryAvailableAt = nil
            statusMessage = "Signed out."
        }
    }

    func resetApp() async {
        guard isResetting == false else { return }
        let wasOnboarded = hasCompletedOnboarding
        isResetting = true
        resetFailureMessage = nil
        widgetPublisher.clear()
        defer { isResetting = false }
        accountOperationGeneration &+= 1
        invalidateLiveActivityOperations()
        backgroundRefreshScheduler.cancel()
        notificationScheduler.clear()
        var failures: [String] = []
        do { try await service.signOut() } catch { failures.append(message(for: error)) }
        await stopLiveActivity(announce: false)

        apiMonitor.setPreview(false)
        apiMonitor.disconnect()
        if apiMonitor.deletionPending {
            failures.append("API key could not be removed from Keychain.")
        }
        apiMonitor.setUnofficialBalanceEnabled(false)
        await OpenAIBillingWebsiteData.clear()
        do { try await historyStore.clear() } catch { failures.append(message(for: error)) }

        do {
            try CodexiOSAppResetter.resetLocalData(
                defaults: defaults,
                clearTokens: {},
                clearPendingAuth: {},
                clearHistory: {},
                clearAPIKey: {}, // The injected monitor owns credential removal above.
                clearNotifications: {} // The injected scheduler cleared them above.
            )
        } catch {
            failures.append(message(for: error))
        }
        apiMonitor.keepPendingRemoval()

        previewModeEnabled = false
        quotaNotificationsEnabled = false
        notificationScheduler.clear()
        apiMonitor.setPreview(false)
        snapshot = nil
        clearActiveAccountHistory()
        lastUpdatedAt = nil
        retryAvailableAt = nil
        clearPendingSignIn()

        if failures.isEmpty {
            hasCompletedOnboarding = false
            liveAccountState = .signedOut
            retriesTransientAccountFailure = false
            errorMessage = nil
            statusMessage = "Codexex was reset."
        } else {
            // Keep the current screen alive long enough to surface the failure.
            // Cleared defaults still make the next cold launch start cleanly.
            hasCompletedOnboarding = wasOnboarded
            liveAccountState = .unavailable
            retriesTransientAccountFailure = false
            let failure = "Some local data could not be deleted. \(failures.joined(separator: " "))"
            applyError(failure)
            resetFailureMessage = failure
        }
    }

    func completeOnboarding() {
        guard hasCompletedOnboarding == false else { return }
        // Onboarding answered the widget's request to connect, so the recovery sheet must not open after it.
        if requestedWidgetLink?.isConnectionRecovery == true { requestedWidgetLink = nil }
        hasCompletedOnboarding = true
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
    }

    func enablePreviewMode() {
        backgroundRefreshScheduler.cancel()
        notificationScheduler.clear()
        accountOperationGeneration &+= 1
        let generation = accountOperationGeneration
        invalidateLiveActivityOperations()
        previewModeEnabled = true
        apiMonitor.setPreview(true)
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        completeOnboarding()
        applyPreviewSnapshot()
        statusMessage = "Preview mode is active."
        errorMessage = nil
        liveActivityMessage = nil
        clearPendingSignIn()
        liveAccountState = .signedOut
        retriesTransientAccountFailure = false
        retryAvailableAt = nil
        Task { [weak self] in
            guard let self else { return }
            guard self.accountOperationGeneration == generation, self.previewModeEnabled else { return }
            try? await self.service.cancelSignIn()
            guard self.accountOperationGeneration == generation, self.previewModeEnabled else { return }
            // Sample readings never reach a live activity; end any running one.
            await self.stopLiveActivity(announce: false)
        }
    }

    func disablePreviewMode() {
        guard previewModeEnabled else { return }
        accountOperationGeneration &+= 1
        let generation = accountOperationGeneration
        invalidateLiveActivityOperations()
        previewModeEnabled = false
        apiMonitor.setPreview(false)
        defaults.set(false, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        snapshot = nil
        clearActiveAccountHistory()
        lastUpdatedAt = nil
        errorMessage = nil
        liveActivityMessage = nil
        // Not signed out: live data is unknown until the first check completes.
        liveAccountState = .checking
        retriesTransientAccountFailure = false
        retryAvailableAt = nil
        statusMessage = "Checking saved account."
        beginLiveActivityOperation()
        Task { [weak self] in
            guard let self else { return }
            defer { self.endLiveActivityOperation() }
            await self.stopLiveActivity(announce: false)
            guard self.accountOperationGeneration == generation,
                  self.previewModeEnabled == false else { return }
            let restoredHistory = await self.historyStore.loadResult(scope: self.activeAccountScope)
            guard self.accountOperationGeneration == generation,
                  self.previewModeEnabled == false else { return }
            self.usageHistory = restoredHistory.samples
            self.usageHistoryFailure = restoredHistory.failure
            await self.refresh(automatic: true)
        }
    }

    private func applyPreviewSnapshot() {
        #if DEBUG
        let previewPlanType = ProcessInfo.processInfo.environment["CODEXEX_PREVIEW_PLAN"] ?? "PLUS"
        #else
        let previewPlanType = "PLUS"
        #endif
        let preview = CodexiOSPreviewData.snapshot(planType: previewPlanType)
        snapshot = preview
        lastUpdatedAt = preview.capturedAt
        usageHistory = CodexiOSPreviewData.history(now: preview.capturedAt, planType: previewPlanType)
        usageHistoryFailure = nil
        errorMessage = nil
        statusMessage = "Preview mode is active."
        liveAccountState = .signedOut
        retriesTransientAccountFailure = false
        retryAvailableAt = nil
    }

    /// Removes the active subscription series from display. It stays on disk under its own scope.
    private func clearActiveAccountHistory() {
        usageHistory = []
        usageHistoryFailure = nil
        activeAccountScope = nil
    }

    private func applySnapshotOutcome(_ outcome: CodexiOSSnapshotOutcome, checkStartedAt: Date) async {
        switch outcome {
        case .loaded(let snapshot):
            self.snapshot = snapshot
            lastUpdatedAt = snapshot.capturedAt
            errorMessage = nil
            retryAvailableAt = nil
            statusMessage = "Signed in."
            clearPendingSignIn()
            liveAccountState = .signedIn
            retriesTransientAccountFailure = false
            completeOnboarding()
            let notificationGeneration = accountOperationGeneration
            let scope = snapshot.accountScope
            if scope != activeAccountScope {
                // Another account: nothing of the previous series may show while this one loads.
                clearActiveAccountHistory()
                activeAccountScope = scope
            }
            let appended = await historyStore.appendResult(snapshot: snapshot)
            // A response that outlived a sign-out or account change must not repopulate the view.
            guard notificationGeneration == accountOperationGeneration,
                  activeAccountScope == scope,
                  self.snapshot == snapshot else { return }
            usageHistory = appended.samples
            usageHistoryFailure = appended.failure
            await updateQuotaNotifications(with: snapshot, generation: notificationGeneration)
            await updateLiveActivity(with: snapshot)
        case .signedOut:
            errorMessage = nil
            retryAvailableAt = nil
            statusMessage = "Sign in with ChatGPT to read your Codex quota."
            snapshot = nil
            lastUpdatedAt = nil
            clearActiveAccountHistory()
            liveAccountState = hasPendingSignIn ? .pendingSignIn : .signedOut
            retriesTransientAccountFailure = false
            notificationScheduler.clear()
            if hasPendingSignIn == false {
                invalidateLiveActivityOperations()
                await stopLiveActivity(announce: false)
            }
        case .authExpired(let message):
            errorMessage = nil
            retryAvailableAt = nil
            statusMessage = message
            snapshot = nil
            lastUpdatedAt = nil
            clearActiveAccountHistory()
            clearPendingSignIn()
            liveAccountState = .authExpired
            retriesTransientAccountFailure = false
            notificationScheduler.clear()
            invalidateLiveActivityOperations()
            await stopLiveActivity(announce: false)
        case .unavailable(let message, let hasStoredCredentials, let retry):
            errorMessage = message
            statusMessage = message
            retryAvailableAt = retry.retryAfter
            liveAccountState = hasStoredCredentials ? .unavailable : .signedOut
            // A refusal can also pass, so a saved sign-in keeps its regular checks.
            retriesTransientAccountFailure = hasStoredCredentials
            if hasStoredCredentials { completeOnboarding() }
            await markLiveActivityStale(checkStartedAt: checkStartedAt)
        case .superseded:
            return
        }
    }

    func startLiveActivity() async {
        guard isLiveActivityTransitioning == false else { return }
        if let reason = liveActivityStartUnavailableReason {
            liveActivityMessage = reason
            return
        }
        guard let snapshot else { return }
        let generation = liveActivityGeneration
        beginLiveActivityOperation()
        defer { endLiveActivityOperation() }
        do {
            let state = try await liveActivityManager.start(
                snapshot: snapshot,
                showFiveHour: showFiveHourInPresentation,
                showUsedQuota: showUsedQuotaInPresentation,
                cadence: liveActivityCadence
            )
            guard generation == liveActivityGeneration,
                  isSignedIn, previewModeEnabled == false else {
                _ = await liveActivityManager.stop()
                return
            }
            applyLiveActivityState(state)
            isLiveActivityStale = false
            liveActivityMessage = nil
            statusMessage = state.isRunning
                ? "Live Activity started. It refreshes on your device when iOS allows."
                : "Live Activities are unavailable on this device."
            scheduleBackgroundLiveActivityRefreshIfNeeded()
            if state.isRunning, previewModeEnabled == false {
                await pushRegistrationManager.enable()
            }
        } catch { liveActivityMessage = message(for: error) }
    }

    func stopLiveActivity(announce: Bool = true) async {
        let generation = liveActivityGeneration
        beginLiveActivityOperation()
        defer { endLiveActivityOperation() }
        let state = await liveActivityManager.stop()
        guard generation == liveActivityGeneration else { return }
        applyLiveActivityState(state)
        isLiveActivityStale = false
        if announce {
            statusMessage = "Live Activity stopped."
        }
        backgroundRefreshScheduler.cancel()
        removePushRegistration()
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    /// Queues the removal without waiting for the relay, which may take ten seconds to answer.
    /// It starts immediately, so a later `enable()` cannot overtake it. A background wake removes it at its end.
    private func removePushRegistration() {
        guard isHandlingBackgroundRefresh == false else { return }
        Task.immediate { [pushRegistrationManager] in await pushRegistrationManager.disable() }
    }

    func updateLiveActivityPresentation(showFiveHour: Bool) async {
        await updateLiveActivityPresentation(
            showFiveHour: showFiveHour,
            showUsedQuota: showUsedQuotaInPresentation
        )
    }

    func updateLiveActivityPresentation(showFiveHour: Bool, showUsedQuota: Bool) async {
        let reading = isSignedIn ? snapshot : nil
        guard previewModeEnabled == false, reading != nil || isLiveActivityRunning else { return }
        let generation = liveActivityGeneration
        beginLiveActivityOperation()
        defer { endLiveActivityOperation() }
        let state: CodexiOSLiveActivityRuntimeState
        if let reading, isLiveActivityStale {
            state = await liveActivityManager.markStale(
                snapshot: reading,
                showFiveHour: showFiveHour,
                showUsedQuota: showUsedQuota,
                cadence: liveActivityCadence
            )
        } else if let reading {
            state = await liveActivityManager.update(
                snapshot: reading,
                showFiveHour: showFiveHour,
                showUsedQuota: showUsedQuota,
                cadence: liveActivityCadence
            )
        } else {
            // After a failed or unfinished check the activity still shows its own reading, and it must
            // follow the discreet and direction settings too.
            state = await liveActivityManager.redraw(showUsedQuota: showUsedQuota, failedCheckStartedAt: nil)
        }
        guard generation == liveActivityGeneration else { return }
        applyLiveActivityState(state)
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    /// The discreet preference changed: widgets reload, a running activity re-renders, and future
    /// reminders use the new wording. Called after the preference is stored.
    func discreetExternalSummaryDidChange(_ enabled: Bool) async {
        CodexDiscreetPreference.set(enabled, in: defaults)
        widgetPublisher.publish(MonitoringWidgetUpdate(isPreview: previewModeEnabled, discreet: enabled))
        if isLiveActivityRunning {
            await updateLiveActivityPresentation(
                showFiveHour: showFiveHourInPresentation,
                showUsedQuota: showUsedQuotaInPresentation
            )
        }
        if let snapshot = checkedSnapshot, previewModeEnabled == false, isResetting == false, notificationScheduler.isEnabled {
            await notificationScheduler.discreetPreferenceChanged(
                discreet: enabled,
                snapshot: snapshot,
                insights: CodexUsageHistoryAnalytics.insights(snapshot: snapshot, samples: usageHistory, now: snapshot.capturedAt),
                now: snapshot.capturedAt
            )
        }
    }

    /// A widget or Live Activity tap: select the matching source, then refresh unless the source needs connecting.
    func handleWidgetLink(_ link: MonitoringWidgetLink) async {
        requestedWidgetLink = link
        guard link.isConnectionRecovery == false else { return }
        await refresh()
    }

    func clearWidgetLink() { requestedWidgetLink = nil }

    func snoozeSummary(_ summary: PopupSummaryPresentation) {
        defaults.set(CodexSummarySnooze.fingerprint(for: summary), forKey: CodexiOSSettingsKeys.summarySnoozeFingerprint)
        defaults.set(CodexSummarySnooze.expiryDate(snapshot: snapshot), forKey: CodexiOSSettingsKeys.summarySnoozeExpiresAt)
    }

    /// Quota notifications need background refreshes while the account may still
    /// be signed in; a signed-out or expired account has nothing to announce.
    private var wantsNotificationRefresh: Bool {
        guard quotaNotificationsEnabled, previewModeEnabled == false else { return false }
        switch liveAccountState {
        case .checking, .unavailable, .signedIn: return true
        case .signedOut, .authExpired, .pendingSignIn: return false
        }
    }

    var quotaNotificationStatusMessage: String? {
        if quotaNotificationAuthorizationState == .denied {
            return "Blocked by iOS. Allow notifications in Settings."
        }
        guard quotaNotificationsEnabled, isBackgroundRefreshBlocked else { return nil }
        return "iOS blocks background checks for Codexex, so pressure and weekly alerts appear only while the app is open. A planned reset reminder can still arrive."
    }

    func setQuotaNotificationsEnabled(_ enabled: Bool) async {
        guard isUpdatingQuotaNotifications == false else { return }
        isUpdatingQuotaNotifications = true
        defer { isUpdatingQuotaNotifications = false }

        guard enabled else {
            notificationScheduler.isEnabled = false
            quotaNotificationsEnabled = false
            notificationScheduler.clear()
            await synchronizeWidgetAvailability()
            return
        }

        // The only place that may show the system permission prompt.
        let state = await notificationScheduler.authorizationState(requestIfNeeded: true)
        quotaNotificationAuthorizationState = state
        guard state == .authorized else {
            notificationScheduler.isEnabled = false
            quotaNotificationsEnabled = false
            return
        }
        notificationScheduler.isEnabled = true
        quotaNotificationsEnabled = true
        if let snapshot = checkedSnapshot {
            await updateQuotaNotifications(with: snapshot, generation: accountOperationGeneration)
        }
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    /// Reads the current permission without prompting. A revoked permission
    /// turns the preference off, as on the Mac.
    func refreshQuotaNotificationAuthorization() async {
        isBackgroundRefreshBlocked = [.denied, .restricted].contains(backgroundRefreshStatus())
        let state = await notificationScheduler.authorizationState(requestIfNeeded: false)
        quotaNotificationAuthorizationState = state
        if state == .denied, quotaNotificationsEnabled {
            notificationScheduler.isEnabled = false
            quotaNotificationsEnabled = false
            notificationScheduler.clear()
            await synchronizeWidgetAvailability()
        }
    }

    func openNotificationSettings() async {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        _ = await openURLAction(url)
    }

    private func updateQuotaNotifications(with snapshot: CodexSnapshot, generation: UInt64) async {
        guard previewModeEnabled == false,
              isResetting == false,
              generation == accountOperationGeneration,
              // Forecast analysis exists only for notifications, so skip it when they are off.
              notificationScheduler.isEnabled else { return }
        let insights = CodexUsageHistoryAnalytics.insights(
            snapshot: snapshot,
            samples: usageHistory,
            now: snapshot.capturedAt
        )
        await notificationScheduler.update(snapshot: snapshot, insights: insights, now: snapshot.capturedAt)
    }

    func refreshLiveActivityInBackground(refreshAPIWidgets: Bool = true) async -> Bool {
        isHandlingBackgroundRefresh = true
        defer {
            isHandlingBackgroundRefresh = false
            scheduleBackgroundLiveActivityRefreshIfNeeded()
        }
        await recoverLiveActivity()
        await synchronizeWidgetAvailability()
        guard Task.isCancelled == false else { return false }
        guard (isLiveActivityRunning || hasInstalledWidgets || wantsNotificationRefresh), previewModeEnabled == false else {
            backgroundRefreshScheduler.cancel()
            await removeEndedPushRegistration()
            return true
        }

        // The open app's own model may have begun a sign-in, sign-out or reset while the wake prepared.
        guard isAccountChanging == false else { return true }

        await refresh(includeAPIMonitor: refreshAPIWidgets && hasInstalledWidgets, prioritizeQuota: true, automatic: true)
        // A reading without a weekly period leaves the activity stale, but the quota check itself succeeded.
        let lacksWeeklyPeriod = checkedSnapshot.map {
            CodexLiveActivityPresentation.state(snapshot: $0, showFiveHour: false) == nil
        } ?? false
        let quotaFresh = errorMessage == nil && checkedSnapshot != nil
            && (!isLiveActivityRunning || !isLiveActivityStale || lacksWeeklyPeriod)
        let balanceFresh = apiMonitor.balance != nil && apiMonitor.error == nil && apiMonitor.balanceError == nil
        let succeeded = !Task.isCancelled && (quotaFresh || (hasInstalledWidgets && balanceFresh))
        await removeEndedPushRegistration()
        return succeeded
    }

    /// Last in a background wake, because the relay may use up the time that the quota check needs.
    private func removeEndedPushRegistration() async {
        guard !Task.isCancelled, !isLiveActivityRunning || previewModeEnabled else { return }
        // The open app may have started an activity since this wake began.
        let state = await liveActivityManager.recover()
        guard !Task.isCancelled, !state.isRunning || previewModeEnabled else { return }
        await pushRegistrationManager.disable()
    }

    func isSummarySnoozed(_ summary: PopupSummaryPresentation) -> Bool {
        CodexSummarySnooze.isSnoozed(
            summary: summary,
            storedFingerprint: defaults.string(forKey: CodexiOSSettingsKeys.summarySnoozeFingerprint),
            expiresAt: defaults.object(forKey: CodexiOSSettingsKeys.summarySnoozeExpiresAt) as? Date
        )
    }

    private func applyError(_ message: String) {
        errorMessage = message
        statusMessage = message
    }

    private func markLiveActivityStale(checkStartedAt: Date) async {
        guard previewModeEnabled == false, snapshot != nil || isLiveActivityRunning else { return }
        let generation = liveActivityGeneration
        beginLiveActivityOperation()
        defer { endLiveActivityOperation() }
        let state: CodexiOSLiveActivityRuntimeState
        if let snapshot = checkedSnapshot {
            state = await liveActivityManager.markStale(
                snapshot: snapshot,
                showFiveHour: showFiveHourInPresentation,
                showUsedQuota: showUsedQuotaInPresentation,
                cadence: liveActivityCadence
            )
        } else {
            // A background wake or a cold start has no checked reading, but the activity has its own.
            state = await liveActivityManager.redraw(
                showUsedQuota: showUsedQuotaInPresentation,
                failedCheckStartedAt: checkStartedAt
            )
        }
        guard generation == liveActivityGeneration else { return }
        applyLiveActivityState(state)
        isLiveActivityStale = true
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    private func recoverLiveActivity() async {
        let generation = liveActivityGeneration
        let state = await liveActivityManager.recover()
        guard !Task.isCancelled, generation == liveActivityGeneration else { return }
        applyLiveActivityState(state)
        // An ended activity (stopped, expired or dismissed) cannot be stale.
        if !state.isRunning { isLiveActivityStale = false }
        if state.isRunning, previewModeEnabled == false {
            await pushRegistrationManager.enable()
        } else {
            removePushRegistration()
        }
    }

    private func startupIsCurrent(
        accountGeneration: UInt64,
        previewModeAtStart: Bool
    ) -> Bool {
        accountGeneration == accountOperationGeneration
            && previewModeEnabled == previewModeAtStart
    }

    private func updateLiveActivity(with snapshot: CodexSnapshot?) async {
        // Sample readings must never reach a live activity.
        guard previewModeEnabled == false, let snapshot else { return }
        let generation = liveActivityGeneration
        beginLiveActivityOperation()
        defer { endLiveActivityOperation() }
        let state = await liveActivityManager.update(
                snapshot: snapshot,
                showFiveHour: showFiveHourInPresentation,
                showUsedQuota: showUsedQuotaInPresentation,
                cadence: liveActivityCadence
        )
        guard generation == liveActivityGeneration else { return }
        applyLiveActivityState(state)
        // Without a weekly period the activity keeps its previous reading, marked as old.
        isLiveActivityStale = state.isRunning
            && CodexLiveActivityPresentation.state(snapshot: snapshot, showFiveHour: false) == nil
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    private func invalidateLiveActivityOperations() {
        liveActivityGeneration &+= 1
    }

    private func beginLiveActivityOperation() {
        liveActivityOperationCount += 1
        isLiveActivityTransitioning = true
    }

    private func endLiveActivityOperation() {
        liveActivityOperationCount = max(0, liveActivityOperationCount - 1)
        isLiveActivityTransitioning = liveActivityOperationCount > 0
    }

    private func applyLiveActivityState(_ state: CodexiOSLiveActivityRuntimeState) {
        hasCheckedLiveActivityAvailability = true
        isLiveActivityAvailable = state.isAvailable
        isLiveActivityRunning = state.isRunning
        liveActivityID = state.activityID
        if let push = pushRegistrationManager as? CodexiOSPushRegistrationManager {
            push.recordLiveActivityState(isRunning: state.isRunning)
        }
    }

    private var liveActivityCadence: TimeInterval {
        Double(
            max(
                defaults.object(forKey: CodexiOSSettingsKeys.refreshIntervalSeconds) as? Int ?? 300,
                300
            )
        )
    }

    private var showFiveHourInPresentation: Bool {
        snapshot?.showsFiveHourLimit ?? false
    }

    private var showUsedQuotaInPresentation: Bool {
        defaults.object(forKey: CodexiOSSettingsKeys.showUsedQuota) as? Bool ?? false
    }

    private func scheduleBackgroundLiveActivityRefreshIfNeeded() {
        guard isHandlingBackgroundRefresh == false,
              (isLiveActivityRunning || (hasInstalledWidgets && hasWidgetRefreshSource) || wantsNotificationRefresh),
              !previewModeEnabled, !isResetting else { return }
        backgroundRefreshScheduler.schedule(cadence: liveActivityCadence)
    }

    private func synchronizeWidgetAvailability() async {
        hasInstalledWidgets = await widgetPublisher.hasInstalledWidgets()
        guard !Task.isCancelled else { return }
        if previewModeEnabled
            || (!isLiveActivityRunning && !wantsNotificationRefresh && (!hasInstalledWidgets || !hasWidgetRefreshSource)) {
            backgroundRefreshScheduler.cancel()
        }
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    private func publishWidgetData() {
        widgetPublisher.publish(widgetUpdate())
    }

    /// Per-source change for the widgets. A source this run did not check stays `.unchanged`,
    /// so a subscription-only wake keeps the API balance and an API-only check keeps the quota.
    private func widgetUpdate() -> MonitoringWidgetUpdate {
        if isResetting { return .clearAll }
        if previewModeEnabled {
            return .init(
                quota: snapshot.map { .updated(.init(snapshot: $0, isStale: false)) } ?? .cleared,
                api: .cleared,
                isPreview: true
            )
        }

        // Still connected, but without a new allowance reading: the widget keeps the one it holds,
        // with its own check time, instead of asking the person to connect.
        let retained: MonitoringWidgetSourceChange<MonitoringWidgetQuotaReading> =
            errorMessage != nil ? .markedStale : .unchanged
        let quota: MonitoringWidgetSourceChange<MonitoringWidgetQuotaReading>
        if let snapshot = checkedSnapshot {
            let reading = MonitoringWidgetQuotaReading(snapshot: snapshot, isStale: errorMessage != nil)
            let hasAllowance = reading.weeklyPercentLeft != nil || reading.fiveHourPercentLeft != nil
            quota = hasAllowance ? .updated(reading) : retained
        } else {
            switch liveAccountState {
            case .checking, .unavailable:
                quota = retained
            case .signedOut, .authExpired, .pendingSignIn, .signedIn:
                quota = .cleared
            }
        }

        let api: MonitoringWidgetSourceChange<MonitoringWidgetAPIReading>
        if apiMonitor.deletionPending || (!apiMonitor.hasKey && apiMonitor.error == nil) {
            api = .cleared
        } else if apiMonitor.hasKey, apiMonitor.keyKind == .billingSession, !apiMonitor.unofficialBalanceEnabled {
            api = .cleared
        } else if let balance = apiMonitor.balance {
            api = .updated(.init(
                remainingUSD: balance.remainingUSD,
                observedAt: balance.fetchedAt,
                isStale: apiMonitor.error != nil || apiMonitor.balanceError != nil
            ))
        } else if apiMonitor.error != nil {
            api = .markedStale
        } else if apiMonitor.balanceError != nil {
            api = .cleared
        } else {
            api = .unchanged
        }
        return .init(quota: quota, api: api, isPreview: false)
    }

    private var hasWidgetRefreshSource: Bool {
        snapshot != nil || apiMonitor.hasKey
            || (apiMonitor.error != nil && widgetPublisher.currentSnapshot()?.apiRemainingUSD != nil)
            || hasUnconfirmedWidgetQuota
    }

    /// The widget still shows the quota of an earlier run, and this run has not confirmed or removed it.
    private var hasUnconfirmedWidgetQuota: Bool {
        guard liveAccountState == .checking || liveAccountState == .unavailable,
              let published = widgetPublisher.currentSnapshot() else { return false }
        return !published.isPreview && published.quotaUpdatedAt != nil
    }

    private func observeWidgetData() {
        withObservationTracking {
            _ = snapshot; _ = errorMessage; _ = previewModeEnabled; _ = isResetting; _ = liveAccountState
            _ = apiMonitor.balance; _ = apiMonitor.error; _ = apiMonitor.balanceError; _ = apiMonitor.hasKey
            _ = apiMonitor.deletionPending; _ = apiMonitor.keyKind; _ = apiMonitor.unofficialBalanceEnabled
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.publishWidgetData()
                self.observeWidgetData()
                await self.synchronizeWidgetAvailability()
            }
        }
    }

    private func applyPendingSignIn(_ auth: CodexiOSDeviceAuthStart, pageWasOpened: Bool, message: String) {
        hasOpenedSignInPage = pageWasOpened
        flowID = auth.flowID
        verificationURL = auth.verificationURL
        deviceCode = auth.userCode
        liveAccountState = .pendingSignIn
        retriesTransientAccountFailure = false
        retryAvailableAt = nil
        errorMessage = nil
        statusMessage = message
    }

    private func clearPendingSignIn() {
        deviceCode = nil
        verificationURL = nil
        flowID = nil
        hasOpenedSignInPage = false
        isSignInCodePresented = false
    }

    private func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }

    private static func relativeDescription(for date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private static let manualSignInMessage =
        "Could not open Safari. Copy the code, then open auth.openai.com/codex/device manually."
}
