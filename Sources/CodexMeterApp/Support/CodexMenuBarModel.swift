#if os(macOS)
import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI
import UserNotifications
import CodexMeterCore

/// Delivery that can hand the 5-hour reset reminder to the system ahead of time, so it does not
/// depend on a check landing in the last minutes before the reset.
@MainActor
protocol CodexQuotaResetReminderScheduling {
    /// Adds the reminder in place of any pending one. Returns whether the system accepted it.
    func scheduleResetReminder(_ reminder: CodexQuotaScheduledNotification) async -> Bool
    func cancelResetReminder()
}

extension CodexUserNotificationDelivery: CodexQuotaResetReminderScheduling {
    /// One stable identifier, so a later check replaces the pending reminder instead of adding another.
    private static let resetReminderIdentifier = "com.magrathean.CodexexApp.quota.fiveHourResetSoon"

    @MainActor
    func scheduleResetReminder(_ reminder: CodexQuotaScheduledNotification) async -> Bool {
        // Never asks: an unanswered prompt would hold the refresh that waits for this request.
        guard await authorizationState(requestIfNeeded: false) == .authorized else { return false }
        let content = UNMutableNotificationContent()
        content.title = reminder.notification.title
        content.body = reminder.notification.body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, reminder.fireDate.timeIntervalSinceNow),
            repeats: false
        )
        do {
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: Self.resetReminderIdentifier, content: content, trigger: trigger)
            )
            return true
        } catch {
            return false
        }
    }

    @MainActor
    func cancelResetReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [Self.resetReminderIdentifier]
        )
    }
}

@MainActor
@Observable
final class CodexMenuBarModel {
    private static let maxLocalUsageScansPerRefresh = 8
    /// The check for the approval does not start by itself after this failure, so the text says how to start it.
    private static let browserUnavailableMessage =
        CodexSignInApprovalOutcome.browserUnavailable.message + " After you approve, choose Check status."

    private final class Lifecycle {
        var refreshLoopTask: Task<Void, Never>?
        var deviceAuthPollTask: Task<Void, Never>?
        var localUsageTask: Task<Void, Never>?
        var staleDeadlineTask: Task<Void, Never>?

        deinit {
            refreshLoopTask?.cancel()
            deviceAuthPollTask?.cancel()
            localUsageTask?.cancel()
            staleDeadlineTask?.cancel()
        }
    }

    private(set) var dashboard = CodexDashboardState()
    private(set) var authSession = CodexAuthSession()
    private(set) var autoRefreshEnabled: Bool
    private(set) var refreshIntervalSeconds: Int
    private(set) var launchAtLoginEnabled: Bool
    private(set) var launchAtLoginStatusMessage: String?
    private(set) var launchAtLoginNeedsApproval = false
    private(set) var showHistoryEnabled: Bool
    private(set) var showHistoryChartEnabled: Bool
    private(set) var showInsightsEnabled: Bool
    private(set) var defaultHistoryMode: PopupHistoryMode
    private(set) var showPaceConfidence: Bool
    private(set) var hideIdleSecondaryLimits: Bool
    private(set) var quotaNotificationsEnabled: Bool
    private(set) var quotaNotificationAuthorizationState: CodexNotificationAuthorizationState = .unknown
    private(set) var codexSessionsPath: String?
    private(set) var showWeeklyInMenubar: Bool
    private(set) var menuBarDisplayMode: CodexMenuBarDisplayMode
    private(set) var resetDisplayStyle: CodexResetDisplayStyle
    private(set) var appearanceMode: CodexAppearanceMode
    private(set) var diagnosticsStatusMessage: String?
    private(set) var diagnosticsCopyFailed = false
    private(set) var hasCompletedOnboarding: Bool
    private(set) var previewModeEnabled: Bool
    private(set) var reduceMotionEnabled = false
    private(set) var staleDeadlineReached = false
    private var summarySnoozeFingerprint: String?
    private var summarySnoozeExpiresAt: Date?

    let apiMonitor: OpenAIMonitorModel

    private let service: any CodexServiceClient
    private let localUsageProvider: any CodexLocalUsageProviding
    private let settingsStore: CodexAppSettingsStore
    private let historyRepository: CodexHistoryRepository
    private let notificationDelivery: any CodexQuotaNotificationDelivering
    private let deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration
    private let openURL: @MainActor (URL) -> Bool
    private let clock: CodexMenuBarClock
    private let refreshCoordinator = CodexRefreshCoordinator()
    private let lifecycle = Lifecycle()
    private var didStart = false
    private var isResetInProgress = false
    private var refreshBackoff = CodexRefreshBackoff()
    private var localUsageGeneration = 0
    private var notificationPermissionGeneration = 0
    /// The generation that waits for an answer to the macOS permission prompt.
    private var openPermissionRequest: Int?
    private var lastAPIRefreshAt: Date?
    private var resetReminderUpdate: Task<Void, Never>?

    init(
        service: any CodexServiceClient = CodexXPCClient(),
        localUsageProvider: any CodexLocalUsageProviding = CodexLocalUsageProvider(),
        settingsStore: CodexAppSettingsStore = CodexAppSettingsStore(),
        historyRepository: CodexHistoryRepository = CodexHistoryRepository(),
        notificationDelivery: any CodexQuotaNotificationDelivering = CodexUserNotificationDelivery(),
        deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration = .production,
        clock: CodexMenuBarClock = .live,
        apiMonitor: OpenAIMonitorModel? = nil,
        openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.service = service
        self.localUsageProvider = localUsageProvider
        self.settingsStore = settingsStore
        self.historyRepository = historyRepository
        self.notificationDelivery = notificationDelivery
        self.deviceAuthPollingConfiguration = deviceAuthPollingConfiguration
        self.clock = clock
        self.apiMonitor = apiMonitor ?? OpenAIMonitorModel()
        self.openURL = openURL
        let settings = settingsStore.snapshot()
        autoRefreshEnabled = settings.autoRefreshEnabled
        refreshIntervalSeconds = settings.refreshIntervalSeconds
        launchAtLoginEnabled = settings.launchAtLoginEnabled
        showHistoryEnabled = settings.showHistoryEnabled
        showHistoryChartEnabled = settings.showHistoryChartEnabled
        showInsightsEnabled = settings.showInsightsEnabled
        defaultHistoryMode = settings.defaultHistoryMode
        showPaceConfidence = settings.showPaceConfidence
        hideIdleSecondaryLimits = settings.hideIdleSecondaryLimits
        quotaNotificationsEnabled = settings.quotaNotificationsEnabled
        showWeeklyInMenubar = settings.showWeeklyInMenubar
        menuBarDisplayMode = settings.menuBarDisplayMode
        resetDisplayStyle = settings.resetDisplayStyle
        appearanceMode = settings.appearanceMode
        hasCompletedOnboarding = settings.hasCompletedOnboarding
        previewModeEnabled = settings.previewModeEnabled
        codexSessionsPath = settings.codexSessionsPath
        summarySnoozeFingerprint = settings.summarySnoozeFingerprint
        summarySnoozeExpiresAt = settings.summarySnoozeExpiresAt
        self.apiMonitor.setPreview(previewModeEnabled)
    }

    var snapshot: CodexSnapshot? { dashboard.snapshot }
    var showFiveHourInMenubar: Bool { snapshot?.showsFiveHourLimit ?? false }
    var isRefreshing: Bool { dashboard.isRefreshing }
    var lastError: String? { authSession.lastError ?? dashboard.lastError }
    var lastUpdatedAt: Date? { dashboard.lastUpdatedAt }
    var authStatusMessage: String { authSession.statusMessage }
    var authDeviceCode: String? { authSession.userCode }
    var authVerificationURL: URL? { authSession.verificationURL }
    var authFlowID: String? { authSession.flowID }
    var isSigningIn: Bool { authSession.isSigningIn }
    var isSigningOut: Bool { authSession.isSigningOut }
    var isCancellingPendingSignIn: Bool { authSession.isCancelling }
    var isAuthBusy: Bool { authSession.isBusy }
    var isSignedIn: Bool { authSession.isSignedIn }
    var hasResolvedAuthState: Bool { authSession.hasResolvedState }
    /// Why the saved sign-in ended by itself, until the next sign-in or sign-out.
    var expiredSignInMessage: String? { authSession.expiredSignInMessage }
    var usageHistory: [CodexUsageHistorySample] { dashboard.usageHistory }
    var usageHistoryFailure: String? { dashboard.usageHistoryFailure }
    var usageInsights: CodexUsageInsights? { dashboard.usageInsights }
    /// The folder selection a local scan belongs to; nil selection is the default folder.
    var localUsageSourceKey: String { codexSessionsPath ?? "default" }
    /// Only a summary read from the folder that is selected now. Sample data has no folder.
    var localUsageSummary: CodexLocalUsageSummary? {
        guard dashboard.localUsageSourceKey == nil || dashboard.localUsageSourceKey == localUsageSourceKey else {
            return nil
        }
        return dashboard.localUsageSummary
    }
    var localUsageLoadState: CodexLocalUsageLoadState { dashboard.localUsageLoadState }
    var quotaNotificationStatusMessage: String? {
        switch quotaNotificationAuthorizationState {
        case .denied:
            return "Blocked by macOS. Allow notifications in System Settings."
        case .notDetermined where quotaNotificationsEnabled:
            return "Waiting for macOS notification permission."
        case .unknown where quotaNotificationsEnabled:
            return "Checking macOS notification permission."
        case .authorized, .notDetermined, .unknown:
            return nil
        }
    }
    var localIntelligenceSummary: CodexLocalIntelligenceSummary? {
        CodexLocalIntelligence.summary(
            insights: usageInsights,
            localUsage: localUsageSummary
        )
    }
    var shouldDimStatusItem: Bool { lastError != nil || isDataStale }
    /// Observation age and reset expiry only; a refresh failure is reported separately by `lastError`.
    var quotaFreshness: CodexQuotaFreshness {
        CodexQuotaFreshness(
            observedAt: lastUpdatedAt,
            ageLimit: max(Double(refreshIntervalSeconds * 2 + 60), 15 * 60)
        )
    }
    private var quotaResetDates: [Date?] {
        let periods = snapshot?.codexLimit?.resolvedPeriods
        return [periods?.fiveHour?.resetsAt, periods?.weekly?.resetsAt]
    }
    var isDataStale: Bool {
        guard previewModeEnabled == false, lastUpdatedAt != nil else { return false }
        return staleDeadlineReached || quotaFreshness.isStale(at: clock.now(), resetDates: quotaResetDates)
    }
    var popupSummary: PopupSummaryPresentation? {
        let fallback = PopupPresentation.summary(
            snapshot: snapshot,
            insights: usageInsights,
            previewModeEnabled: previewModeEnabled,
            hasRefreshIssue: dashboard.lastError != nil,
            showFiveHour: showFiveHourInMenubar
        )
        return CodexLocalIntelligence.popupSummary(
            insights: usageInsights,
            localUsage: localUsageSummary,
            fallback: fallback
        )
    }
    var isCurrentSummarySnoozed: Bool {
        guard let popupSummary else { return false }
        return isSummarySnoozed(popupSummary)
    }

    func start() async {
        guard didStart == false else { return }
        didStart = true
        CodexLog.ui.log(
            "model start onboarding=\(self.hasCompletedOnboarding, privacy: .public) preview=\(self.previewModeEnabled, privacy: .public)"
        )
        // Alerts that are on without an answer from macOS ask once here, never inside a refresh.
        refreshNotificationAuthorization(requestIfNeeded: quotaNotificationsEnabled)

        if previewModeEnabled {
            authSession.apply(.previewEnabled)
            dashboard.applyPreview(now: Date())
        } else {
            let history = await historyRepository.load(snapshot: nil)
            dashboard.setHistory(history)
            await refreshNow(manual: true)
        }

        restartRefreshLoop()
    }

    func refreshNow(manual: Bool = false) async {
        guard isResetInProgress == false else { return }
        guard isSigningOut == false, isCancellingPendingSignIn == false else { return }
        if manual == false && refreshBackoff.allowsAutomaticRefresh(now: clock.now()) == false {
            return
        }
        guard dashboard.isRefreshing == false else { return }
        if previewModeEnabled {
            CodexLog.refresh.log("refresh preview mode")
            authSession.apply(.previewEnabled)
            dashboard.applyPreview(now: Date())
            return
        }

        refreshAPIConnection(manual: manual)
        let generation = refreshCoordinator.token()
        CodexLog.refresh.log("refresh start generation=\(generation, privacy: .public)")
        animateStateChange(.easeInOut(duration: 0.16)) {
            dashboard.isRefreshing = true
        }
        defer { dashboard.isRefreshing = false }

        startLocalUsageRefresh()

        do {
            let response = try await service.fetchSnapshotResponse()
            guard refreshCoordinator.isCurrent(generation) else { return }

            if let result = response.snapshot {
                CodexLog.refresh.log("refresh success snapshot")
                let updatedHistory = await historyRepository.append(snapshot: result)
                guard refreshCoordinator.isCurrent(generation) else { return }
                animateStateChange(.easeInOut(duration: 0.18)) {
                    dashboard.applySnapshot(result, historyState: updatedHistory)
                    authSession.apply(.signedIn)
                }
                completeOnboarding()
                scheduleStaleDeadline()
                refreshBackoff.recordSuccess()
                removeNoticesOfPreviousAccount(for: result)
                await updateResetReminder(snapshot: result, now: result.capturedAt, generation: generation)
                guard refreshCoordinator.isCurrent(generation) else { return }
                await deliverQuotaNotificationsIfNeeded(snapshot: result)
            } else {
                CodexLog.refresh.log(
                    "refresh no snapshot authMode=\(String(describing: response.authMode), privacy: .public)"
                )
                animateStateChange(.easeInOut(duration: 0.18)) {
                    applySnapshotResponse(response)
                }
                if let message = response.errorMessage {
                    let failureClass = CodexRefreshBackoff.classify(errorMessage: message)
                    refreshBackoff.recordFailure(failureClass, now: clock.now())
                } else {
                    refreshBackoff.recordSuccess()
                }
            }
        } catch {
            CodexLog.refresh.error("refresh failed message=\(error.localizedDescription, privacy: .public)")
            guard refreshCoordinator.isCurrent(generation) else { return }
            let failureClass = CodexRefreshBackoff.classify(errorMessage: error.localizedDescription)
            refreshBackoff.recordFailure(failureClass, now: clock.now())
            animateStateChange(.easeInOut(duration: 0.18)) {
                dashboard.setError(error.localizedDescription)
            }
        }
    }

    /// The popup passes false: opening the page closes the popup, and with it the code that the page asks for.
    func startChatGPTSignIn(opensBrowser: Bool = true) {
        guard canStartChatGPTSignIn else { return }
        if let cooldownMessage = authSession.cooldownMessage {
            CodexLog.auth.log("startChatGPTSignIn blocked cooldown")
            authSession.apply(.beginBlocked(message: cooldownMessage))
            dashboard.setError(nil)
            return
        }

        CodexLog.auth.log("startChatGPTSignIn")
        disablePreviewMode(refreshAfterDisable: false)
        // Setup is not complete yet: it completes on a confirmed connection or a deliberate sample choice.

        invalidateRefreshResults(cancelHelper: true)
        let generation = refreshCoordinator.token()
        authSession.apply(.beginRequested)
        dashboard.setError(nil)

        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                let auth = try await service.beginChatGPTSignIn()
                guard self.refreshCoordinator.isCurrent(generation) else { return }

                let context = CodexDeviceCodeContext(
                    flowID: auth.flowID,
                    verificationURL: auth.verificationURL,
                    userCode: auth.userCode,
                    createdAt: Date()
                )
                self.dashboard.setError(nil)
                self.authSession.apply(.beginSucceeded(context))
                CodexLog.auth.log("device code ready flow=\(auth.flowID, privacy: .private(mask: .hash))")
                if opensBrowser, self.openURL(auth.verificationURL) == false {
                    self.authSession.apply(.pollingFailed(Self.browserUnavailableMessage))
                    return
                }
                self.startDeviceAuthPolling(flowID: auth.flowID, generation: generation, pollImmediately: false)
            } catch {
                guard self.refreshCoordinator.isCurrent(generation) else { return }

                let outcome = CodexAuthFlow.beginFailure(error)
                self.dashboard.setError(nil)
                self.authSession.apply(
                    .beginFailed(message: outcome.message, retryNotBefore: outcome.retryNotBefore)
                )
                CodexLog.auth.error(
                    "begin sign-in failed message=\(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    func clearAuthCode() {
        cancelPendingChatGPTSignIn()
    }

    func cancelPendingChatGPTSignIn() {
        guard let flowID = authFlowID else {
            invalidateRefreshResults(cancelHelper: true)
            authSession.apply(.clearDeviceCode)
            dashboard.setError(nil)
            return
        }
        guard isCancellingPendingSignIn == false, isSigningOut == false else { return }

        invalidateRefreshResults(cancelHelper: true)
        let generation = refreshCoordinator.token()
        authSession.apply(.cancelRequested)
        dashboard.setError(nil)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await withHelperTimeout(.seconds(deviceAuthPollingConfiguration.requestTimeoutSeconds)) {
                    try await self.service.cancelChatGPTSignIn(flowID: flowID)
                } onTimeout: { [service] in
                    service.cancelPendingOperations()
                }
                guard self.refreshCoordinator.isCurrent(generation), self.authFlowID == flowID else { return }
                self.authSession.apply(.clearDeviceCode)
                self.dashboard.setError(nil)
                CodexLog.auth.log("pending device auth cancelled flow=\(flowID, privacy: .private(mask: .hash))")
            } catch {
                guard self.refreshCoordinator.isCurrent(generation), self.authFlowID == flowID else { return }
                let message = CodexSensitiveRedactor.redacted(error.localizedDescription)
                self.authSession.apply(.cancelFailed("Could not cancel sign-in. \(message)"))
                CodexLog.auth.error("cancel sign-in failed message=\(message, privacy: .private)")
            }
        }
    }

    func completePendingChatGPTSignIn() {
        checkPendingChatGPTSignIn()
    }

    func checkPendingChatGPTSignIn() {
        // A running check keeps its result: the helper reports a completed sign-in only once.
        guard let authFlowID, isCancellingPendingSignIn == false, isSigningIn == false else { return }
        CodexLog.auth.log("poll pending sign-in flow=\(authFlowID, privacy: .private(mask: .hash))")
        let generation = refreshCoordinator.token()
        startDeviceAuthPolling(flowID: authFlowID, generation: generation, pollImmediately: true)
    }

    func openAuthVerificationPage() {
        guard let authVerificationURL, isCancellingPendingSignIn == false else { return }
        CodexLog.auth.log("opening browser for device auth")
        guard openURL(authVerificationURL) else {
            authSession.apply(.pollingFailed(Self.browserUnavailableMessage))
            return
        }
        checkPendingChatGPTSignIn()
    }

    func copyAuthCode(
        write: (String) -> Bool = { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
    ) {
        guard let code = authDeviceCode, isCancellingPendingSignIn == false else { return }
        _ = write(code)
        // The button shows that the code was copied; a running check keeps its state.
        guard isSigningIn == false else { return }
        authSession.apply(.pollingPending(CodexSignInApprovalOutcome.codeCopied.message))
    }

    func setLaunchAtLoginEnabled(
        _ enabled: Bool,
        change: (Bool) -> CodexLaunchAtLoginChangeResult = { CodexLaunchAtLoginManager.setEnabled($0) }
    ) {
        let result = change(enabled)
        launchAtLoginEnabled = result.isEnabled
        launchAtLoginNeedsApproval = result.requiresApproval

        if result.requiresApproval {
            launchAtLoginStatusMessage = "Allow Codexex under Login Items in System Settings."
        } else if let errorMessage = result.errorMessage, result.isEnabled != enabled {
            launchAtLoginStatusMessage = "Could not update launch at login. \(errorMessage)"
        } else {
            launchAtLoginStatusMessage = nil
        }
    }

    /// The login item can be allowed or removed in System Settings.
    func refreshLaunchAtLoginStatus(
        isEnabled: Bool = CodexLaunchAtLoginManager.syncStoredState(),
        requiresApproval: Bool = SMAppService.mainApp.status == .requiresApproval
    ) {
        launchAtLoginEnabled = isEnabled
        // An update failure stays visible; an approval instruction ends when no approval is pending.
        if isEnabled || (launchAtLoginNeedsApproval && requiresApproval == false) {
            launchAtLoginNeedsApproval = false
            launchAtLoginStatusMessage = nil
        }
    }

    func setAutoRefreshEnabled(_ enabled: Bool) {
        autoRefreshEnabled = enabled
        settingsStore.setAutoRefreshEnabled(enabled)
        restartRefreshLoop()
    }

    func setRefreshIntervalSeconds(_ seconds: Int) {
        let clampedSeconds = max(seconds, 300)
        refreshIntervalSeconds = clampedSeconds
        settingsStore.setRefreshIntervalSeconds(clampedSeconds)
        restartRefreshLoop()
        scheduleStaleDeadline()
    }

    func setShowHistoryEnabled(_ enabled: Bool) {
        showHistoryEnabled = enabled
        settingsStore.setShowHistoryEnabled(enabled)
    }

    func setShowInsightsEnabled(_ enabled: Bool) {
        showInsightsEnabled = enabled
        settingsStore.setShowInsightsEnabled(enabled)
    }

    func setShowHistoryChartEnabled(_ enabled: Bool) {
        showHistoryChartEnabled = enabled
        settingsStore.setShowHistoryChartEnabled(enabled)
    }

    func setDefaultHistoryMode(_ mode: PopupHistoryMode) {
        defaultHistoryMode = mode
        settingsStore.setDefaultHistoryMode(mode)
    }

    func setShowPaceConfidence(_ enabled: Bool) {
        showPaceConfidence = enabled
        settingsStore.setShowPaceConfidence(enabled)
    }

    func setHideIdleSecondaryLimits(_ enabled: Bool) {
        hideIdleSecondaryLimits = enabled
        settingsStore.setHideIdleSecondaryLimits(enabled)
    }

    func setQuotaNotificationsEnabled(_ enabled: Bool) {
        notificationPermissionGeneration += 1
        let generation = notificationPermissionGeneration
        guard enabled else {
            quotaNotificationsEnabled = false
            settingsStore.setQuotaNotificationsEnabled(false)
            cancelResetReminder()
            return
        }

        openPermissionRequest = generation
        quotaNotificationAuthorizationState = .notDetermined
        quotaNotificationsEnabled = false
        settingsStore.setQuotaNotificationsEnabled(false)
        Task { @MainActor [weak self, notificationDelivery] in
            let state = await notificationDelivery.authorizationState(requestIfNeeded: true)
            guard let self, self.notificationPermissionGeneration == generation else { return }
            self.openPermissionRequest = nil
            self.quotaNotificationAuthorizationState = state
            let granted = state == .authorized
            self.quotaNotificationsEnabled = granted
            self.settingsStore.setQuotaNotificationsEnabled(granted)
            if granted, let snapshot = self.snapshot {
                await self.updateResetReminder(
                    snapshot: snapshot,
                    now: self.clock.now(),
                    generation: self.refreshCoordinator.token()
                )
            } else if granted == false {
                self.cancelResetReminder()
            }
        }
    }

    func setCodexSessionsPath(_ path: String?) {
        codexSessionsPath = path
        settingsStore.setCodexSessionsPath(path)
        if path == nil {
            settingsStore.setCodexSessionsBookmark(nil)
        }
        selectLocalUsageSource()
    }

    /// A changed folder drops the previous results and starts a scan for the new one; a scan still
    /// running for the old folder is superseded and cannot write its result.
    private func selectLocalUsageSource() {
        guard previewModeEnabled == false, isResetInProgress == false else { return }
        startLocalUsageRefresh()
    }

    func chooseCodexSessionsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Use Folder"
        panel.message = "Choose ~/.codex or ~/.codex/sessions."
        panel.directoryURL = codexSessionsPath.map(URL.init(fileURLWithPath:))
            ?? CodexLocalUsageDirectoryReader.defaultSessionsURL().deletingLastPathComponent()

        guard panel.runModal() == .OK,
              let url = panel.url else {
            return
        }
        let sessionsURL = CodexAppSettings.normalizedCodexSessionsURL(url)
        codexSessionsPath = sessionsURL.path
        settingsStore.setCodexSessionsFolder(url: url)
        selectLocalUsageSource()
    }

    func setShowWeeklyInMenubar(_ enabled: Bool) {
        showWeeklyInMenubar = enabled
        settingsStore.setShowWeeklyInMenubar(enabled)
    }

    func setMenuBarDisplayMode(_ mode: CodexMenuBarDisplayMode) {
        menuBarDisplayMode = mode
        settingsStore.setMenuBarDisplayMode(mode)
    }

    func setResetDisplayStyle(_ style: CodexResetDisplayStyle) {
        resetDisplayStyle = style
        settingsStore.setResetDisplayStyle(style)
    }

    func setAppearanceMode(_ mode: CodexAppearanceMode) {
        appearanceMode = mode
        settingsStore.setAppearanceMode(mode)
    }

    /// Copies the report and says inline whether it worked, so no second action is needed.
    func copyDiagnosticsReport(
        now: Date = Date(),
        write: (String) -> Bool = { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
    ) {
        let copied = write(diagnosticsReport(now: now))
        diagnosticsCopyFailed = copied == false
        diagnosticsStatusMessage = copied
            ? "Copied to the clipboard."
            : "Could not copy to the clipboard. Try again."
    }

    func setReduceMotionEnabled(_ enabled: Bool) {
        reduceMotionEnabled = enabled
    }

    func isSummarySnoozed(_ summary: PopupSummaryPresentation) -> Bool {
        CodexSummarySnooze.isSnoozed(
            summary: summary,
            storedFingerprint: summarySnoozeFingerprint,
            expiresAt: summarySnoozeExpiresAt
        )
    }

    func snoozeCurrentSummary() {
        guard let popupSummary else { return }
        snoozeSummary(popupSummary)
    }

    func snoozeSummary(_ summary: PopupSummaryPresentation) {
        let expiry = CodexSummarySnooze.expiryDate(snapshot: snapshot) ?? Date().addingTimeInterval(60 * 60)
        let fingerprint = CodexSummarySnooze.fingerprint(for: summary)
        summarySnoozeFingerprint = fingerprint
        summarySnoozeExpiresAt = expiry
        settingsStore.setSummarySnoozeFingerprint(fingerprint)
        settingsStore.setSummarySnoozeExpiresAt(expiry)
    }

    func openManageSubscription() {
        NSWorkspace.shared.open(CodexAppLinks.manageSubscriptionURL)
    }

    func completeOnboarding() {
        CodexLog.ui.log("complete onboarding")
        hasCompletedOnboarding = true
        settingsStore.setHasCompletedOnboarding(true)
    }

    func enablePreviewMode() {
        CodexLog.ui.log("enable preview mode")
        completeOnboarding()
        invalidateRefreshResults(cancelHelper: true)
        // A scan that is still running must not write real projects under the sample label.
        lifecycle.localUsageTask?.cancel()
        lifecycle.localUsageTask = nil
        localUsageGeneration += 1
        cancelResetReminder()
        settingsStore.setPreviewModeEnabled(true)
        previewModeEnabled = true
        apiMonitor.setPreview(true)
        authSession.apply(.previewEnabled)
        dashboard.applyPreview(now: Date())
        restartRefreshLoop()
        scheduleStaleDeadline()
    }

    func disablePreviewMode(refreshAfterDisable: Bool = true) {
        guard previewModeEnabled else { return }
        CodexLog.ui.log("disable preview mode")
        invalidateRefreshResults(cancelHelper: true)
        settingsStore.setPreviewModeEnabled(false)
        previewModeEnabled = false
        apiMonitor.setPreview(false)
        authSession.apply(.previewDisabled)
        dashboard.clearSnapshot(keepHistory: false, keepLocalUsage: false)
        restartRefreshLoop()
        scheduleStaleDeadline()

        guard refreshAfterDisable else { return }
        Task { @MainActor [weak self] in
            await self?.refreshNow(manual: true)
        }
    }

    func signOut() {
        guard isSigningOut == false else { return }
        CodexLog.auth.log("signOut")
        if previewModeEnabled {
            disablePreviewMode()
            return
        }
        invalidateRefreshResults(cancelHelper: true)
        dashboard.setError(nil)
        authSession.apply(.signOutRequested)
        let generation = refreshCoordinator.token()

        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                try await service.signOut()
                guard self.refreshCoordinator.isCurrent(generation), self.isSigningOut else { return }
                CodexLog.auth.log("signOut complete")
                // The active subscription series leaves the display; it stays on disk under its own scope.
                dashboard.clearSnapshot(keepHistory: false)
                cancelResetReminder()
                authSession.apply(.signedOut("Signed out."))
                notificationDelivery.removeAllDelivered()
                scheduleStaleDeadline()
            } catch {
                guard self.refreshCoordinator.isCurrent(generation), self.isSigningOut else { return }
                CodexLog.auth.error("signOut failed message=\(error.localizedDescription, privacy: .public)")
                dashboard.setError(error.localizedDescription)
                authSession.apply(.signedIn)
            }
        }
    }

    /// Stops every outstanding display update before a confirmed reset deletes data.
    func beginAppReset() {
        isResetInProgress = true
        lifecycle.refreshLoopTask?.cancel()
        lifecycle.refreshLoopTask = nil
        lifecycle.localUsageTask?.cancel()
        lifecycle.localUsageTask = nil
        lifecycle.staleDeadlineTask?.cancel()
        lifecycle.staleDeadlineTask = nil
        localUsageGeneration += 1
        notificationPermissionGeneration += 1
        invalidateRefreshResults(cancelHelper: true)
    }

    /// A reset that did not finish leaves the app as it was, running and updating.
    func cancelAppReset() {
        guard isResetInProgress else { return }
        isResetInProgress = false
        // The reset stopped these, and their answers no longer count. Each can be started again.
        if isSigningOut {
            authSession.apply(.signedIn)
        } else if isAuthBusy, authDeviceCode != nil {
            authSession.apply(.pollingPending(CodexSignInApprovalOutcome.waiting.message))
        } else if isSigningIn {
            authSession.apply(.clearDeviceCode)
        }
        restartRefreshLoop()
        scheduleStaleDeadline()
    }

    /// A successful reset clears the presentation in memory only (the stored data is already
    /// gone) and keeps updates stopped until the app ends.
    func finishAppReset() {
        isResetInProgress = true
        beginAppReset()
        dashboard = CodexDashboardState()
        authSession = CodexAuthSession()
        previewModeEnabled = false
        hasCompletedOnboarding = false
        diagnosticsStatusMessage = nil
        staleDeadlineReached = false
    }

    var isAppResetInProgress: Bool { isResetInProgress }

    func clearHelperStateForAppReset(
        clearWebsiteData: @MainActor () async -> Void = { await OpenAIBillingWebsiteData.clear() }
    ) async -> String? {
        apiMonitor.setUnofficialBalanceEnabled(false)
        await clearWebsiteData()
        CodexLog.auth.log("reset helper sign-out start")
        invalidateRefreshResults(cancelHelper: true)
        do {
            try await service.signOut()
            // Before the settings are erased: they record whether a reminder is pending.
            cancelResetReminder()
            CodexLog.auth.log("reset helper sign-out complete")
            notificationDelivery.removeAllDelivered()
            return nil
        } catch {
            CodexLog.auth.error(
                "reset helper sign-out failed message=\(error.localizedDescription, privacy: .public)"
            )
            return "Could not clear helper sign-in: \(error.localizedDescription)"
        }
    }

    private func applySnapshotResponse(_ response: CodexServiceSnapshotResponse) {
        let hasPendingDeviceCode = authSession.currentDeviceCode != nil
        let preservesPendingDeviceCode = CodexAuthFlow.shouldPreservePendingDeviceCode(
            response: response,
            hasPendingDeviceCode: hasPendingDeviceCode
        )

        if response.authMode == nil {
            if preservesPendingDeviceCode {
                dashboard.setError(nil)
                return
            }
            dashboard.clearSnapshot(keepHistory: false)
            dashboard.setError(nil)
            cancelResetReminder()
            authSession.apply(CodexAuthFlow.signedOutEvent(for: response))
            scheduleStaleDeadline()
            return
        }

        dashboard.setError(response.errorMessage ?? "Quota is temporarily unavailable.")

        switch response.authMode {
        case .chatGPT:
            authSession.apply(.signedIn)
        case nil:
            break
        }
    }

    private func startLocalUsageRefresh() {
        localUsageGeneration += 1
        let generation = localUsageGeneration
        let source = localUsageSourceKey
        lifecycle.localUsageTask?.cancel()
        dashboard.beginLocalUsageLoad(source: source)
        lifecycle.localUsageTask = Task { @MainActor [weak self, localUsageProvider, clock] in
            var scanCount = 0
            while Task.isCancelled == false, scanCount < Self.maxLocalUsageScansPerRefresh {
                scanCount += 1
                let result = await localUsageProvider.fetchLocalUsageSummary()
                guard Task.isCancelled == false else { return }
                let shouldContinue: Bool
                if let self, self.localUsageGeneration == generation, self.localUsageSourceKey == source {
                    self.dashboard.applyLocalUsageResult(result, source: source)
                    if case .available(let summary) = result {
                        shouldContinue = summary.coverage.isSelectedSetIndexed == false
                            && summary.coverage.bytesRead > 0
                            && scanCount < Self.maxLocalUsageScansPerRefresh
                    } else {
                        shouldContinue = false
                    }
                    if shouldContinue == false {
                        self.lifecycle.localUsageTask = nil
                    }
                } else {
                    return
                }
                guard shouldContinue else { return }
                do {
                    try await clock.sleep(5)
                } catch {
                    return
                }
            }
        }
    }

    private func restartRefreshLoop() {
        lifecycle.refreshLoopTask?.cancel()
        lifecycle.refreshLoopTask = nil
        guard didStart, autoRefreshEnabled, previewModeEnabled == false else { return }

        lifecycle.refreshLoopTask = Task { @MainActor [weak self, clock] in
            while Task.isCancelled == false {
                guard let delay = self?.automaticRefreshDelay else { return }
                do {
                    try await clock.sleep(delay)
                } catch {
                    return
                }
                guard let self else { return }
                guard Task.isCancelled == false, self.isResetInProgress == false else { return }
                self.refreshAPIConnection(manual: false)
                guard self.refreshBackoff.allowsAutomaticRefresh(now: self.clock.now()) else {
                    continue
                }
                await self.refreshNow()
            }
        }
    }

    /// An early retry of the quota service does not read the API connection more often as well.
    private func refreshAPIConnection(manual: Bool) {
        let now = clock.now()
        if manual == false, let lastAPIRefreshAt {
            let age = now.timeIntervalSince(lastAPIRefreshAt)
            // A negative age means that the clock was set back, which must not block checks.
            guard age < 0 || age >= TimeInterval(refreshIntervalSeconds) - 60 else { return }
        }
        lastAPIRefreshAt = now
        apiMonitor.refresh(automatic: manual == false)
    }

    private var automaticRefreshDelay: TimeInterval {
        refreshBackoff.automaticRefreshDelay(interval: TimeInterval(refreshIntervalSeconds), now: clock.now())
    }

    private func scheduleStaleDeadline() {
        lifecycle.staleDeadlineTask?.cancel()
        lifecycle.staleDeadlineTask = nil
        staleDeadlineReached = false
        guard previewModeEnabled == false, let lastUpdatedAt else { return }

        guard let deadline = quotaFreshness.nextDeadline(after: clock.now(), resetDates: quotaResetDates) else {
            staleDeadlineReached = isDataStale
            return
        }
        let delay = deadline.timeIntervalSince(clock.now())
        guard delay > 0 else {
            staleDeadlineReached = true
            return
        }

        lifecycle.staleDeadlineTask = Task { @MainActor [weak self, clock] in
            var next: Date? = deadline
            while let deadline = next {
                do {
                    try await clock.sleep(max(0, deadline.timeIntervalSince(clock.now())))
                } catch {
                    return
                }
                guard let self else { return }
                guard Task.isCancelled == false,
                      self.lastUpdatedAt == lastUpdatedAt,
                      self.previewModeEnabled == false else {
                    return
                }
                self.staleDeadlineReached = true
                // A reset ends the window that the forecast describes, so each later one is judged as well.
                self.dashboard.refreshInsights(now: clock.now())
                next = self.quotaFreshness.nextDeadline(
                    after: max(deadline, clock.now()), resetDates: self.quotaResetDates)
            }
            self?.lifecycle.staleDeadlineTask = nil
        }
    }

    /// A reading without an account scope confirms no account switch, so the stored receipts and their account stay.
    private func quotaNotificationReceipts(for snapshot: CodexSnapshot) -> CodexQuotaNotificationReceipts {
        let stored = settingsStore.quotaNotificationReceipts
        guard let scope = snapshot.accountScope else { return stored }
        return stored.scoped(to: scope)
    }

    /// Notices and the pending reminder describe one account, so they leave with it. This comes before
    /// anything is planned, because planning records its receipts for the account of the new reading.
    private func removeNoticesOfPreviousAccount(for snapshot: CodexSnapshot) {
        guard let scope = snapshot.accountScope,
              settingsStore.quotaNotificationReceipts.belongsToOtherAccount(than: scope) else { return }
        cancelResetReminder()
        notificationDelivery.removeAllDelivered()
        // The receipts leave with their notices, also when nothing is delivered later. Otherwise each later
        // reading repeats the removal, and a reading without a scope is recorded for the previous account.
        settingsStore.setQuotaNotificationReceipts(quotaNotificationReceipts(for: snapshot))
    }

    /// Keeps the one pending reset reminder in step with the latest reading. The system holds it, so
    /// it arrives even when no check runs before the reset.
    ///
    /// Every reminder shares one system identifier, so updates run one at a time: a call left over
    /// from an earlier session finishes, and cleans up after itself, before a newer one schedules.
    private func updateResetReminder(snapshot: CodexSnapshot, now: Date, generation: Int) async {
        guard allowsResetReminder(generation: generation) else { return }
        let previous = resetReminderUpdate
        let update = Task { @MainActor [weak self] in
            await previous?.value
            await self?.applyResetReminder(snapshot: snapshot, now: now, generation: generation)
        }
        resetReminderUpdate = update
        await update.value
    }

    private func allowsResetReminder(generation: Int) -> Bool {
        refreshCoordinator.isCurrent(generation) && quotaNotificationsEnabled && previewModeEnabled == false
    }

    private func applyResetReminder(snapshot: CodexSnapshot, now: Date, generation: Int) async {
        guard allowsResetReminder(generation: generation),
              let scheduler = notificationDelivery as? any CodexQuotaResetReminderScheduling else {
            return
        }
        // A reading that names no account says nothing about a reminder planned for a known one.
        guard snapshot.accountScope != nil || settingsStore.quotaNotificationReceipts.accountScope == nil else { return }

        // Worded without figures: usage can move, or the discreet preference can be turned on,
        // between scheduling and delivery.
        let preferences = CodexQuotaNotificationPreferences(isEnabled: true, discreet: true)
        guard let reminder = CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: snapshot,
            preferences: preferences,
            now: now
        ) else {
            if CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
                snapshot: snapshot,
                preferences: preferences,
                receipts: settingsStore.quotaNotificationReceipts,
                now: now
            ) == false {
                cancelResetReminder()
            }
            return
        }

        let pendingIsCurrent = CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: snapshot,
            preferences: preferences,
            receipts: settingsStore.quotaNotificationReceipts,
            now: now
        )
        // Recorded before the request, so a reminder the system accepted as the app quit can still be
        // cancelled after a relaunch.
        recordResetReminder(reminder, snapshot: snapshot)
        let accepted = await scheduler.scheduleResetReminder(reminder)

        // Signed out, switched to sample data or turned off while the system handled the request. That
        // may already have removed the receipt, so the request is removed without consulting it.
        guard allowsResetReminder(generation: generation) else {
            removeResetReminder(from: scheduler)
            return
        }
        if accepted {
            // Turning reminders off and on again during the request removes the first receipt.
            recordResetReminder(reminder, snapshot: snapshot)
        } else if pendingIsCurrent == false {
            // Nothing replaced the earlier request, and it is for a reset that has since moved.
            removeResetReminder(from: scheduler)
        }
    }

    /// The receipt also keeps a check inside the last minutes from announcing the same reset again.
    private func recordResetReminder(_ reminder: CodexQuotaScheduledNotification, snapshot: CodexSnapshot) {
        let receipts = quotaNotificationReceipts(for: snapshot)
        settingsStore.setQuotaNotificationReceipts(receipts.recording(reminder.notification))
    }

    /// Removes the pending reset reminder and forgets it, so a later check can plan it again.
    /// The receipt is written before a reminder is requested; without it there is nothing to remove.
    private func cancelResetReminder() {
        guard settingsStore.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] != nil,
              let scheduler = notificationDelivery as? any CodexQuotaResetReminderScheduling else {
            return
        }
        removeResetReminder(from: scheduler)
    }

    private func removeResetReminder(from scheduler: any CodexQuotaResetReminderScheduling) {
        scheduler.cancelResetReminder()
        settingsStore.setQuotaNotificationReceipts(
            settingsStore.quotaNotificationReceipts.removing(.fiveHourResetSoon)
        )
    }

    private func deliverQuotaNotificationsIfNeeded(snapshot: CodexSnapshot) async {
        guard quotaNotificationsEnabled,
              previewModeEnabled == false else {
            return
        }

        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: dashboard.usageInsights,
            preferences: CodexQuotaNotificationPreferences(
                isEnabled: true, discreet: settingsStore.discreetSummariesEnabled),
            receipts: quotaNotificationReceipts(for: snapshot),
            now: snapshot.capturedAt
        )
        guard plan.notifications.isEmpty == false else { return }

        let results = await notificationDelivery.deliver(plan.notifications)
        var receipts = quotaNotificationReceipts(for: snapshot)
        for result in results where result.delivered {
            receipts = receipts.recording(result.notification)
        }
        settingsStore.setQuotaNotificationReceipts(receipts)
    }

    func refreshNotificationAuthorization(requestIfNeeded: Bool = false) {
        // The answer to an open prompt is newer than anything read now.
        guard openPermissionRequest != notificationPermissionGeneration else { return }
        notificationPermissionGeneration += 1
        let generation = notificationPermissionGeneration
        if requestIfNeeded {
            openPermissionRequest = generation
            quotaNotificationAuthorizationState = .notDetermined
        }
        Task { @MainActor [weak self, notificationDelivery] in
            let state = await notificationDelivery.authorizationState(requestIfNeeded: requestIfNeeded)
            guard let self, self.notificationPermissionGeneration == generation else { return }
            self.openPermissionRequest = nil
            self.quotaNotificationAuthorizationState = state
            if state == .denied, self.quotaNotificationsEnabled {
                self.quotaNotificationsEnabled = false
                self.settingsStore.setQuotaNotificationsEnabled(false)
                self.cancelResetReminder()
            }
        }
    }

    private func invalidateRefreshResults(cancelHelper: Bool) {
        lifecycle.deviceAuthPollTask?.cancel()
        lifecycle.deviceAuthPollTask = nil
        refreshCoordinator.invalidate {
            if cancelHelper {
                service.cancelPendingOperations()
            }
        }
    }

    private func startDeviceAuthPolling(flowID: String, generation: Int, pollImmediately: Bool) {
        lifecycle.deviceAuthPollTask?.cancel()
        lifecycle.deviceAuthPollTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let expiresAt = Date().addingTimeInterval(deviceAuthPollingConfiguration.timeoutSeconds)
            var shouldPollImmediately = pollImmediately

            while Task.isCancelled == false {
                if shouldPollImmediately {
                    shouldPollImmediately = false
                } else {
                    do {
                        try await Task.sleep(for: .seconds(deviceAuthPollingConfiguration.intervalSeconds))
                    } catch {
                        break
                    }
                }

                guard Task.isCancelled == false else { break }
                guard Date() < expiresAt else {
                    guard self.authFlowID == flowID, self.refreshCoordinator.isCurrent(generation) else { return }
                    self.authSession.apply(.pollingPending(CodexSignInApprovalOutcome.timedOut.message))
                    CodexLog.auth.log("device auth polling timed out")
                    return
                }

                let outcome = await self.pollPendingChatGPTSignInOnce(flowID: flowID, generation: generation)
                switch outcome {
                case .signedIn:
                    return
                case .pending:
                    continue
                case .stale:
                    return
                }
            }
        }
    }

    private enum DeviceAuthPollOutcome {
        case signedIn
        case pending
        case stale
    }

    private func pollPendingChatGPTSignInOnce(flowID: String, generation: Int) async -> DeviceAuthPollOutcome {
        guard authFlowID == flowID, refreshCoordinator.isCurrent(generation) else { return .stale }

        authSession.apply(.pollingRequested)
        dashboard.setError(nil)

        do {
            try await withHelperTimeout(.seconds(deviceAuthPollingConfiguration.requestTimeoutSeconds)) {
                let result = try await self.service.completeChatGPTSignIn(flowID: flowID)
                switch result.status {
                case .signedIn:
                    return
                case .pending:
                    throw PendingSignInStillWaiting()
                }
            } onTimeout: { [service] in
                service.cancelPendingOperations()
            }
            guard authFlowID == flowID, refreshCoordinator.isCurrent(generation) else { return .stale }

            lifecycle.deviceAuthPollTask = nil
            authSession.apply(.signedIn)
            dashboard.setError(nil)
            completeOnboarding()
            CodexLog.auth.log("sign-in complete; refreshing snapshot")
            await refreshNow(manual: true)
            return .signedIn
        } catch is PendingSignInStillWaiting {
            guard authFlowID == flowID, refreshCoordinator.isCurrent(generation) else { return .stale }
            authSession.apply(.pollingPending(CodexSignInApprovalOutcome.stillPending.message))
            CodexLog.auth.log("device auth approval still pending")
            return .pending
        } catch is HelperOperationTimedOut {
            guard authFlowID == flowID, refreshCoordinator.isCurrent(generation) else { return .stale }
            authSession.apply(.pollingPending("Sign-in check timed out. Retrying with the same code."))
            CodexLog.auth.log("device auth poll timed out")
            return .pending
        } catch {
            guard authFlowID == flowID, refreshCoordinator.isCurrent(generation) else { return .stale }
            let message = error.localizedDescription
            if CodexAuthFlow.isTerminalPollingFailure(message) {
                authSession.apply(.pollingInterrupted(message))
            } else {
                authSession.apply(.pollingFailed(message))
            }
            CodexLog.auth.error(
                "poll sign-in failed message=\(error.localizedDescription, privacy: .public)"
            )
            return CodexAuthFlow.isTerminalPollingFailure(message) ? .stale : .pending
        }
    }

    private func animateStateChange(
        _: Animation,
        updates: () -> Void
    ) {
        updates()
    }
}

private struct PendingSignInStillWaiting: Error {}
private struct HelperOperationTimedOut: Error {}

struct CodexMenuBarClock: Sendable {
    let now: @Sendable () -> Date
    let sleep: @Sendable (TimeInterval) async throws -> Void

    static let live = CodexMenuBarClock(
        now: Date.init,
        sleep: { seconds in
            try await Task.sleep(for: .seconds(max(0, seconds)))
        }
    )
}

struct CodexDeviceAuthPollingConfiguration: Sendable, Equatable {
    let intervalSeconds: Double
    let timeoutSeconds: Double
    let requestTimeoutSeconds: Double

    static let production = CodexDeviceAuthPollingConfiguration(
        intervalSeconds: 3,
        timeoutSeconds: 10 * 60,
        requestTimeoutSeconds: 15
    )
}

private func withHelperTimeout<T: Sendable>(
    _ timeout: Duration,
    operation: @escaping @MainActor () async throws -> T,
    onTimeout: @escaping @MainActor () -> Void
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw HelperOperationTimedOut()
        }

        do {
            let value = try await group.next()!
            group.cancelAll()
            return value
        } catch is HelperOperationTimedOut {
            group.cancelAll()
            await onTimeout()
            throw HelperOperationTimedOut()
        } catch {
            group.cancelAll()
            throw error
        }
    }
}
#endif
