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
    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome
    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart?
    func beginSignIn() async throws -> CodexiOSDeviceAuthStart
    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult
    func cancelSignIn() async throws
    func signOut() async throws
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
    var statusMessage = "Checking saved account."
    var errorMessage: String?
    var deviceCode: String?
    var verificationURL: URL?
    var flowID: String?
    var lastUpdatedAt: Date?
    var retryAvailableAt: Date?
    private(set) var hasCheckedLiveActivityAvailability = false
    private(set) var isLiveActivityAvailable = false
    private(set) var isLiveActivityRunning = false
    private(set) var isLiveActivityTransitioning = false
    private(set) var isLiveActivityStale = false
    private(set) var liveActivityID: String?
    private(set) var liveAccountState: CodexiOSLiveAccountState
    private(set) var quotaNotificationsEnabled: Bool
    private(set) var quotaNotificationAuthorizationState: CodexNotificationAuthorizationState = .unknown
    private(set) var isUpdatingQuotaNotifications = false

    private var liveActivityGeneration = 0
    private var liveActivityOperationCount = 0
    private var accountOperationGeneration: UInt64 = 0
    private var startTask: Task<Void, Never>?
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
        isSignedIn || (liveAccountState == .unavailable && retriesTransientAccountFailure)
    }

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
        let accountGeneration = accountOperationGeneration
        let previewModeAtStart = previewModeEnabled
        await recoverLiveActivity()
        await synchronizeWidgetAvailability()
        guard startupIsCurrent(
            accountGeneration: accountGeneration,
            previewModeAtStart: previewModeAtStart
        ) else { return }
        // The owning account is unknown until the first snapshot, so nothing is restored yet;
        // `applySnapshotOutcome` loads that account's own series.
        let restoredHistory = await historyStore.loadResult(scope: activeAccountScope)
        guard startupIsCurrent(
            accountGeneration: accountGeneration,
            previewModeAtStart: previewModeAtStart
        ) else { return }
        usageHistory = restoredHistory.samples
        usageHistoryFailure = restoredHistory.failure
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
                applyPendingSignIn(pending, message: "Resuming ChatGPT sign-in.")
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
        await refresh()
    }

    func refresh() async {
        await refresh(includeAPIMonitor: true, prioritizeQuota: false)
    }

    private func refresh(includeAPIMonitor: Bool, prioritizeQuota: Bool) async {
        guard isRefreshing == false else { return }
        guard previewModeEnabled == false else {
            applyPreviewSnapshot()
            await updateLiveActivity(with: snapshot)
            return
        }
        let generation = accountOperationGeneration
        isRefreshing = true
        defer {
            isRefreshing = false
            publishWidgetData()
            scheduleBackgroundLiveActivityRefreshIfNeeded()
        }
        if includeAPIMonitor && !prioritizeQuota {
            apiMonitor.refresh()
            await apiMonitor.waitForPendingRequest()
        }
        guard !Task.isCancelled, generation == accountOperationGeneration, !previewModeEnabled else { return }
        await refreshSubscription(generation: generation)
        guard !Task.isCancelled, generation == accountOperationGeneration, !previewModeEnabled else { return }
        if includeAPIMonitor && prioritizeQuota {
            apiMonitor.refresh()
            await apiMonitor.waitForPendingRequest()
        }
    }

    private func refreshSubscription(generation: UInt64) async {
        if let retryAvailableAt, retryAvailableAt > Date() {
            statusMessage = "Try again \(Self.relativeDescription(for: retryAvailableAt))."
            return
        }
        do {
            let outcome = try await service.fetchSnapshot()
            guard Task.isCancelled == false,
                  generation == accountOperationGeneration,
                  previewModeEnabled == false else { return }
            await applySnapshotOutcome(outcome)
        } catch {
            guard Task.isCancelled == false,
                  generation == accountOperationGeneration,
                  previewModeEnabled == false else { return }
            if liveAccountState == .checking {
                liveAccountState = .unavailable
                retriesTransientAccountFailure = true
            }
            applyError(message(for: error))
            await markLiveActivityStale()
        }
    }

    func beginSignIn() async {
        guard isSigningIn == false else { return }
        accountOperationGeneration &+= 1
        let generation = accountOperationGeneration
        retriesTransientAccountFailure = false
        isSigningIn = true
        errorMessage = nil
        retryAvailableAt = nil
        statusMessage = "Starting ChatGPT sign-in."
        defer { isSigningIn = false }

        do {
            let auth = try await service.beginSignIn()
            guard generation == accountOperationGeneration else { return }
            applyPendingSignIn(auth, message: "Opening Safari.")
            let didOpen = await openURLAction(auth.verificationURL)
            guard generation == accountOperationGeneration else { return }
            statusMessage = didOpen
                ? "Safari opened. Enter the device code to continue."
                : Self.manualSignInMessage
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
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }

        do {
            switch try await service.pollSignIn(flowID: flowID) {
            case .pending(let message):
                guard generation == accountOperationGeneration else { return }
                liveAccountState = .pendingSignIn
                retriesTransientAccountFailure = false
                statusMessage = message
            case .signedIn:
                guard generation == accountOperationGeneration else { return }
                liveAccountState = .signedIn
                retriesTransientAccountFailure = false
                statusMessage = "Signed in."
                clearPendingSignIn()
                completeOnboarding()
                await refresh()
            }
        } catch {
            guard generation == accountOperationGeneration else { return }
            if error as? CodexiOSError == .signInExpired {
                clearPendingSignIn()
                liveAccountState = .signedOut
                retriesTransientAccountFailure = false
                errorMessage = nil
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

    func cancelSignIn() async {
        accountOperationGeneration &+= 1
        clearPendingSignIn()
        liveAccountState = .signedOut
        retriesTransientAccountFailure = false
        errorMessage = nil
        retryAvailableAt = nil
        statusMessage = "Sign-in cancelled."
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
        await refreshQuotaNotificationAuthorization()
        guard previewModeEnabled == false else { return }
        if autoCheckSignInOnReturn, hasPendingSignIn {
            await checkSignInAfterReturn()
        } else if refreshWhenActive, canAutoRefresh {
            let refreshIntervalSeconds = max(
                defaults.object(forKey: CodexiOSSettingsKeys.refreshIntervalSeconds) as? Int ?? 300,
                300
            )
            if let lastUpdatedAt,
               Date().timeIntervalSince(lastUpdatedAt) < Double(refreshIntervalSeconds) {
                return
            }
            await refresh()
        }
    }

    func copyCode() {
        guard let deviceCode else { return }
        copyTextAction(deviceCode)
        statusMessage = "Code copied. Paste it in Safari."
    }

    func openSignInPage() async {
        guard let verificationURL else { return }
        let generation = accountOperationGeneration
        let didOpen = await openURLAction(verificationURL)
        guard generation == accountOperationGeneration,
              self.verificationURL == verificationURL else { return }
        statusMessage = didOpen
            ? "Safari opened. Enter the device code to continue."
            : Self.manualSignInMessage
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
        await stopLiveActivity(announce: false)
        do {
            try await service.signOut()
            guard generation == accountOperationGeneration else { return }
            errorMessage = nil
            retryAvailableAt = nil
            statusMessage = "Signed out."
        } catch {
            guard generation == accountOperationGeneration else { return }
            liveAccountState = .unavailable
            retriesTransientAccountFailure = false
            applyError(message(for: error))
        }
    }

    func resetApp() async {
        guard isResetting == false else { return }
        let wasOnboarded = hasCompletedOnboarding
        isResetting = true
        widgetPublisher.clear()
        defer { isResetting = false }
        accountOperationGeneration &+= 1
        invalidateLiveActivityOperations()
        backgroundRefreshScheduler.cancel()
        notificationScheduler.clear()
        await stopLiveActivity(announce: false)

        var failures: [String] = []
        apiMonitor.setPreview(false)
        apiMonitor.disconnect()
        if apiMonitor.deletionPending {
            failures.append("API key could not be removed from Keychain.")
        }
        apiMonitor.setUnofficialBalanceEnabled(false)
        await OpenAIBillingWebsiteData.clear()
        do { try await service.signOut() } catch { failures.append(message(for: error)) }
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
            applyError("Some local data could not be deleted. \(failures.joined(separator: " "))")
        }
    }

    func completeOnboarding() {
        guard hasCompletedOnboarding == false else { return }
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
        clearPendingSignIn()
        liveAccountState = .signedOut
        retriesTransientAccountFailure = false
        retryAvailableAt = nil
        Task { [weak self] in
            guard let self else { return }
            guard self.accountOperationGeneration == generation, self.previewModeEnabled else { return }
            try? await self.service.cancelSignIn()
            guard self.accountOperationGeneration == generation, self.previewModeEnabled else { return }
            await self.updateLiveActivity(with: self.snapshot)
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
        liveAccountState = .signedOut
        retriesTransientAccountFailure = false
        retryAvailableAt = nil
        statusMessage = "Preview mode off."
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
            await self.refresh()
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
        usageHistory = CodexiOSPreviewData.history(now: preview.capturedAt)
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

    private func applySnapshotOutcome(_ outcome: CodexiOSSnapshotOutcome) async {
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
            retriesTransientAccountFailure = hasStoredCredentials && retry.isTransient
            if hasStoredCredentials { completeOnboarding() }
            await markLiveActivityStale()
        case .superseded:
            return
        }
    }

    func startLiveActivity() async {
        guard isLiveActivityTransitioning == false else { return }
        guard (isSignedIn || previewModeEnabled), let snapshot else { applyError("Sign in and refresh quota before starting Live Activity."); return }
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
                  isSignedIn || previewModeEnabled else {
                _ = await liveActivityManager.stop()
                return
            }
            applyLiveActivityState(state)
            isLiveActivityStale = false
            errorMessage = nil
            statusMessage = state.isRunning
                ? "Live Activity started. It refreshes on your device when iOS allows."
                : "Live Activities are unavailable on this device."
            scheduleBackgroundLiveActivityRefreshIfNeeded()
            if state.isRunning, previewModeEnabled == false {
                await pushRegistrationManager.enable()
            }
        } catch { applyError(message(for: error)) }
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
        await pushRegistrationManager.disable()
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    func updateLiveActivityPresentation(showFiveHour: Bool) async {
        await updateLiveActivityPresentation(
            showFiveHour: showFiveHour,
            showUsedQuota: showUsedQuotaInPresentation
        )
    }

    func updateLiveActivityPresentation(showFiveHour: Bool, showUsedQuota: Bool) async {
        guard (isSignedIn || previewModeEnabled), let snapshot else { return }
        let generation = liveActivityGeneration
        beginLiveActivityOperation()
        defer { endLiveActivityOperation() }
        let state: CodexiOSLiveActivityRuntimeState
        if isLiveActivityStale {
            state = await liveActivityManager.markStale(
                snapshot: snapshot,
                showFiveHour: showFiveHour,
                showUsedQuota: showUsedQuota,
                cadence: liveActivityCadence
            )
        } else {
            state = await liveActivityManager.update(
                snapshot: snapshot,
                showFiveHour: showFiveHour,
                showUsedQuota: showUsedQuota,
                cadence: liveActivityCadence
            )
        }
        guard generation == liveActivityGeneration else { return }
        applyLiveActivityState(state)
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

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
        quotaNotificationAuthorizationState == .denied
            ? "Blocked by iOS. Allow notifications in Settings."
            : nil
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
        if let snapshot {
            await updateQuotaNotifications(with: snapshot, generation: accountOperationGeneration)
        }
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    /// Reads the current permission without prompting. A revoked permission
    /// turns the preference off, as on the Mac.
    func refreshQuotaNotificationAuthorization() async {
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
            return true
        }

        await refresh(includeAPIMonitor: refreshAPIWidgets && hasInstalledWidgets, prioritizeQuota: true)
        let quotaFresh = errorMessage == nil && snapshot != nil && (!isLiveActivityRunning || !isLiveActivityStale)
        let balanceFresh = apiMonitor.balance != nil && apiMonitor.error == nil && apiMonitor.balanceError == nil
        return !Task.isCancelled && (quotaFresh || (hasInstalledWidgets && balanceFresh))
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

    private func markLiveActivityStale() async {
        guard let snapshot else { return }
        let generation = liveActivityGeneration
        beginLiveActivityOperation()
        defer { endLiveActivityOperation() }
        let state = await liveActivityManager.markStale(
                snapshot: snapshot,
                showFiveHour: showFiveHourInPresentation,
                showUsedQuota: showUsedQuotaInPresentation,
                cadence: liveActivityCadence
        )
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
        if state.isRunning, previewModeEnabled == false {
            await pushRegistrationManager.enable()
        } else {
            await pushRegistrationManager.disable()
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
        guard let snapshot else { return }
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
        isLiveActivityStale = false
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
        guard !isResetting else { widgetPublisher.clear(); return }
        let current = widgetPublisher.currentSnapshot()
        let canRetainQuota = snapshot == nil && !previewModeEnabled
            && (liveAccountState == .checking || (liveAccountState == .unavailable && retriesTransientAccountFailure))
        let previousQuota = canRetainQuota && current?.isPreview == false && current?.isValid == true ? current : nil
        let lastBalance = apiMonitor.balance == nil && apiMonitor.error != nil
            ? current : nil
        widgetPublisher.publish(.init(snapshot: snapshot, quotaStale: errorMessage != nil,
            apiRemainingUSD: apiMonitor.balance?.remainingUSD ?? lastBalance?.apiRemainingUSD,
            apiUpdatedAt: apiMonitor.balance?.fetchedAt ?? lastBalance?.apiUpdatedAt,
            apiStale: apiMonitor.error != nil || apiMonitor.balanceError != nil,
            isPreview: previewModeEnabled, previousQuota: previousQuota))
    }

    private var hasWidgetRefreshSource: Bool {
        snapshot != nil || apiMonitor.hasKey
            || (apiMonitor.error != nil && widgetPublisher.currentSnapshot()?.apiRemainingUSD != nil)
    }

    private func observeWidgetData() {
        withObservationTracking {
            _ = snapshot; _ = errorMessage; _ = previewModeEnabled; _ = isResetting; _ = liveAccountState
            _ = apiMonitor.balance; _ = apiMonitor.error; _ = apiMonitor.balanceError; _ = apiMonitor.hasKey
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.publishWidgetData()
                self.observeWidgetData()
                await self.synchronizeWidgetAvailability()
            }
        }
    }

    private func applyPendingSignIn(_ auth: CodexiOSDeviceAuthStart, message: String) {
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
