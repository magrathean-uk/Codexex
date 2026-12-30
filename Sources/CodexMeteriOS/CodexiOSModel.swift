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
    /// Tells at any later moment whether the last loaded reading still belongs to the saved sign-in.
    func savedReadingCheck() async -> @Sendable () -> Bool
}

extension CodexiOSServiceProtocol {
    func savedReadingCheck() async -> @Sendable () -> Bool { { true } }

    /// A service that names no saved account never has stored readings attributed to it.
    func savedAccount() async -> CodexAccount? { nil }
}

extension CodexiOSService {
    func savedReadingCheck() async -> @Sendable () -> Bool { lastReadingCheck() }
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
    /// Removes what the OpenAI billing page stored. Tests pass a stand-in, so they leave the saved website data alone.
    private let clearWebsiteData: @MainActor () async -> Void
    let historyStore: CodexUsageHistoryStore
    let liveActivityManager: any CodexiOSLiveActivityManaging
    private let backgroundRefreshScheduler: any CodexiOSBackgroundRefreshScheduling
    private let pushRegistrationManager: any CodexiOSPushRegistering
    private let widgetPublisher: any CodexiOSWidgetPublishing
    private let notificationScheduler: CodexiOSQuotaNotificationScheduler
    private let backgroundRefreshStatus: @MainActor () -> UIBackgroundRefreshStatus
    private let now: @MainActor () -> Date
    private var installedWidgetKinds: Set<String> = []

    let apiMonitor: OpenAIMonitorModel

    var hasCompletedOnboarding: Bool
    var previewModeEnabled: Bool
    var snapshot: CodexSnapshot?
    var usageHistory: [CodexUsageHistorySample] = []
    /// Why history could not be read or saved, if it could not. The quota display is unaffected.
    var usageHistoryFailure: String?
    /// Stored readings that belong to no account, because a version without accounts wrote them.
    private(set) var unassignedHistoryCount = 0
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
    private var disabledQuotaNotificationKinds: Set<CodexQuotaNotificationKind>
    private var quotaNotificationChoiceTask: Task<Void, Never>?
    /// Tells the latest change of the reminder switch from one that a reset has ended.
    private var quotaNotificationChange = 0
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
    /// The account state in which storage did not say whether a sign-in code is waiting. The next check asks
    /// again, and a sign-in, sign-out, reset or preview ends it, because each starts another account state.
    private var unreadSignInGeneration: UInt64?
    /// The reading rebuilt from history at launch, if one was shown.
    private var restoredReading: CodexSnapshot?
    private var retriesTransientAccountFailure = false
    private var isHandlingBackgroundRefresh = false
    /// False once the sign-in that `snapshot` belongs to was removed or replaced, also by another model of this process.
    private var readingIsCurrent: @Sendable () -> Bool = { true }
    /// The account state that the running check was started for.
    private var refreshGeneration: UInt64 = 0
    /// A check was asked for while one of an earlier account state was still running.
    private var repeatsRefresh = false
    /// How many checks brought a reading. The time on screen cannot tell that: sample data and a reading
    /// restored at launch change it without a check, and two checks can return the same time.
    private(set) var confirmedReadingCount = 0
    /// When the last subscription check ended, also when it failed.
    private var quotaTriedAt: Date?
    /// Temporary failures in a row. A refusal does not count, because an early repeat would not help.
    private var failedQuotaChecks = 0
    /// The waiting time that OpenAI asked for, so that a background wake and the open app both keep to it.
    nonisolated static let retryDeadlineKey = "ios.quotaRetryNotBefore"
    private static let longestRetryWait: TimeInterval = 24 * 60 * 60
    /// Whose allowance the widget and the Live Activity hold, as the opaque local mark. It stays in the app's
    /// own defaults, because the reading in the App Group names no account.
    nonisolated static let widgetQuotaOwnerKey = "ios.widgetQuotaOwner"
    nonisolated static let liveActivityOwnerKey = "ios.liveActivityOwner"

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
        },
        clearWebsiteData: @escaping @MainActor () async -> Void = { await OpenAIBillingWebsiteData.clear() },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.service = service
        self.defaults = defaults
        self.openURLAction = openURLAction
        self.copyTextAction = copyTextAction
        self.clearWebsiteData = clearWebsiteData
        self.now = now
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
        disabledQuotaNotificationKinds = Self.disabledQuotaNotificationKinds(in: defaults)
        self.apiMonitor = apiMonitor ?? OpenAIMonitorModel()
        let storedPreviewModeEnabled = defaults.bool(forKey: CodexiOSSettingsKeys.previewModeEnabled)
        hasCompletedOnboarding = defaults.bool(forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        previewModeEnabled = storedPreviewModeEnabled
        liveAccountState = storedPreviewModeEnabled ? .signedOut : .checking
        self.apiMonitor.setPreview(storedPreviewModeEnabled)
        if storedPreviewModeEnabled {
            applyPreviewSnapshot()
        } else {
            adoptStoredRetryDeadline()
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
        return canCheckQuotaAutomatically || hasAPIKey
    }

    /// A key that was locked when the app started is there, but was not read yet. One that went missing may be back.
    private var hasAPIKey: Bool { apiMonitor.hasKey || apiMonitor.keyIsLocked || apiMonitor.credentialWentMissing }

    private var canCheckQuotaAutomatically: Bool {
        isSignedIn || isAccountCheckMissing
            || (liveAccountState == .unavailable && retriesTransientAccountFailure)
    }

    /// The launch check has ended, but no check has said yet whether the saved account can be used.
    private var isAccountCheckMissing: Bool { isCheckingSavedAccount && hasFinishedStart }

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
        return retryAvailableAt > now()
    }

    /// True when any source that can be refreshed was last tried at least `interval` ago (or never).
    /// After a temporary failure a source is due sooner.
    func isRefreshDue(interval: TimeInterval, now: Date? = nil) -> Bool {
        let due = dueSources(interval: interval, now: now ?? self.now())
        return due.quota || due.api
    }

    private func dueSources(interval: TimeInterval, now: Date) -> (quota: Bool, api: Bool) {
        (isQuotaCheckDue(interval: interval, now: now), isAPICheckDue(interval: interval, now: now))
    }

    private func isQuotaCheckDue(interval: TimeInterval, now: Date) -> Bool {
        guard canCheckQuotaAutomatically else { return false }
        if let retryAvailableAt, retryAvailableAt > now { return false }
        if isAccountCheckMissing { return true }
        return Self.isDue(
            after: failedQuotaChecks == 0 ? interval : min(interval, Self.retryDelay(failures: failedQuotaChecks)),
            lastTry: quotaTriedAt ?? lastUpdatedAt, now: now
        )
    }

    private func isAPICheckDue(interval: TimeInterval, now: Date) -> Bool {
        guard hasAPIKey else { return false }
        // A rate limit names no waiting time here, so it keeps the chosen interval.
        // The monitor counts, because the connection view also starts checks and some calls start none.
        // After a try that sent nothing, such as a key that could not be read, the chosen interval applies.
        let canPass = apiMonitor.error == OpenAIAPIError.unavailable.localizedDescription
        let failures = canPass ? apiMonitor.unreachableChecks : 0
        return Self.isDue(
            after: failures == 0 ? interval : min(interval, Self.retryDelay(failures: failures)),
            lastTry: apiMonitor.lastTriedAt, now: now
        )
    }

    private static func isDue(after delay: TimeInterval, lastTry: Date?, now: Date) -> Bool {
        guard let lastTry else { return true }
        let age = now.timeIntervalSince(lastTry)
        // A check from the future means that the clock was set back since.
        return age >= delay || age < -CodexQuotaFreshness.futureTolerance
    }

    /// One, two and four minutes, then five.
    private static func retryDelay(failures: Int) -> TimeInterval {
        min(60 * pow(2, Double(min(failures, 4) - 1)), 300)
    }

    /// The checks that nobody asked for: on returning to the app and while it stays open. Each source
    /// follows its own last try, so a failing one does not make the other ask again.
    func refreshDueSources() async {
        adoptStoredRetryDeadline()
        let date = now()
        guard isResetting == false, canAutoRefresh else { return }
        let due = dueSources(interval: liveActivityCadence, now: date)
        if due.quota {
            await refresh(includeAPIMonitor: due.api, prioritizeQuota: false, automatic: true)
        } else if due.api {
            checkAPI(automatic: true)
        }
    }

    /// Returns whether this call started a request, and not one that was running already.
    @discardableResult
    private func checkAPI(automatic: Bool) -> Bool {
        return apiMonitor.refresh(automatic: automatic)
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
        await endLiveActivityOfAnotherAccount()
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
        switch await recoverPendingSignIn(accountGeneration: accountGeneration) {
        case .resumed: await checkSignIn()
        case .absent: await refresh(automatic: true)
        case .ended: return
        }
    }

    private enum PendingSignInRecovery {
        /// The code is back on screen.
        case resumed
        /// No code is waiting, so the quota check decides.
        case absent
        /// The outcome is already on screen, or the account state has changed meanwhile.
        case ended
    }

    private func recoverPendingSignIn(accountGeneration: UInt64) async -> PendingSignInRecovery {
        do {
            let pending = try await service.recoverPendingSignIn()
            guard startupIsCurrent(accountGeneration: accountGeneration, previewModeAtStart: false) else { return .ended }
            unreadSignInGeneration = nil
            guard let pending else { return .absent }
            // This code can have been used in the browser before the app closed.
            applyPendingSignIn(pending, pageWasOpened: true, message: "Resuming ChatGPT sign-in.")
            return .resumed
        } catch {
            guard startupIsCurrent(accountGeneration: accountGeneration, previewModeAtStart: false) else { return .ended }
            retriesTransientAccountFailure = false
            if error as? CodexiOSError == .signInExpired {
                unreadSignInGeneration = nil
                clearPendingSignIn()
                liveAccountState = .signedOut
                errorMessage = nil
                signInApproval = .expired
                statusMessage = CodexiOSError.signInExpired.localizedDescription
            } else {
                unreadSignInGeneration = accountGeneration
                liveAccountState = .unavailable
                // Storage can fail only for a moment, so the automatic checks look for the code again.
                retriesTransientAccountFailure = true
                recordQuotaTry(failedTemporarily: true)
                applyError(message(for: error))
            }
            return .ended
        }
    }

    /// Shows the newest stored reading of the saved account, with its own check time, while that
    /// account is being checked. Another account's history is never used.
    private func restoreLastReading(accountGeneration: UInt64) async {
        let account = await service.savedAccount()
        let scope = account.flatMap { CodexAccountScope(account: $0) }
        // Without an account the store returns no reading, but it still removes the expired ones.
        // The report of a damaged file is handed out once, so the launch leaves it for the first check.
        let history = await historyStore.launchResult(scope: scope)
        // A check, sign-out or preview that finished meanwhile has already decided what to show.
        guard startupIsCurrent(accountGeneration: accountGeneration, previewModeAtStart: false),
              snapshot == nil,
              activeAccountScope == nil,
              liveAccountState == .checking || liveAccountState == .unavailable else { return }
        unassignedHistoryCount = history.unassignedCount
        guard let account, let scope else { return }
        activeAccountScope = scope
        usageHistory = history.samples
        usageHistoryFailure = history.failure
        guard let reading = Self.lastReading(in: history.samples, account: account) else { return }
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

    /// False for sample data, for a restored reading and after a sign-out or a failed check.
    var showsConfirmedReading: Bool {
        previewModeEnabled == false && checkedSnapshot != nil && readingIsCurrent() && errorMessage == nil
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
        guard isRefreshing == false else {
            // The account state has changed since the running check began, so its result will be dropped.
            if refreshGeneration != accountOperationGeneration, previewModeEnabled == false { repeatsRefresh = true }
            return
        }
        guard previewModeEnabled == false else {
            applyPreviewSnapshot()
            return
        }
        let resumedSignIn = await checkSources(
            includeAPIMonitor: includeAPIMonitor, prioritizeQuota: prioritizeQuota, automatic: automatic
        )
        // Only now, because a completed sign-in starts a check of its own. A background wake leaves the code alone.
        if resumedSignIn, prioritizeQuota == false { await checkSignIn() }
    }

    /// Returns true when it found the sign-in code that could not be read at launch.
    private func checkSources(includeAPIMonitor: Bool, prioritizeQuota: Bool, automatic: Bool) async -> Bool {
        let generation = accountOperationGeneration
        refreshGeneration = generation
        isRefreshing = true
        defer {
            isRefreshing = false
            publishWidgetData()
            scheduleBackgroundLiveActivityRefreshIfNeeded()
            if repeatsRefresh {
                repeatsRefresh = false
                // Its own task, because the one that ends here may have been cancelled.
                Task {
                    guard !isAccountChanging, !previewModeEnabled else { return }
                    await refresh(automatic: true)
                }
            }
        }
        // Each source loads on its own: the API check runs in its own task, so a slow or failed
        // API never delays the subscription reading (and the inverse). In the foreground both start
        // together; a short background budget reads the subscription first, then the API.
        if includeAPIMonitor && !prioritizeQuota { checkAPI(automatic: automatic) }
        let recovery = await retryPendingSignInRecovery(generation: generation)
        if recovery == .absent { await checkSubscription(generation: generation) }
        guard !Task.isCancelled, generation == accountOperationGeneration, !previewModeEnabled else { return false }
        if includeAPIMonitor && prioritizeQuota {
            // The person may have started the running request, so the end of a wake's time must not stop it.
            let startedRequest = checkAPI(automatic: automatic)
            await apiMonitor.waitForPendingRequest(ownsRequest: startedRequest)
        }
        return recovery == .resumed
    }

    /// Without this, the quota check would find no sign-in and report signed out while a code is still waiting.
    private func retryPendingSignInRecovery(generation: UInt64) async -> PendingSignInRecovery {
        guard unreadSignInGeneration == generation else { return .absent }
        // A saved sign-in needs no code, so its quota check does not wait for one to become readable.
        let account = await service.savedAccount()
        guard startupIsCurrent(accountGeneration: generation, previewModeAtStart: false) else { return .ended }
        guard account == nil else {
            unreadSignInGeneration = nil
            return .absent
        }
        return await recoverPendingSignIn(accountGeneration: generation)
    }

    /// Asks once more when another check renewed or removed the sign-in meanwhile, but never a third time.
    private func checkSubscription(generation: UInt64) async {
        for _ in 0 ..< 2 {
            guard await refreshSubscription(generation: generation) else { continue }
            // The app started while this check ran and left the answer to it, but the check was ended by its deadline.
            if Task.isCancelled, isAccountCheckMissing, generation == accountOperationGeneration {
                failAccountCheck("Could not check the saved account. Try again.")
            }
            return
        }
        guard liveAccountState == .checking else { return }
        failAccountCheck("Could not check the saved account. Try again.")
    }

    /// Returns false when the answer says nothing about the sign-in that is saved now.
    private func refreshSubscription(generation: UInt64) async -> Bool {
        adoptStoredRetryDeadline()
        if let retryAvailableAt, retryAvailableAt > now() {
            if liveAccountState == .checking {
                failAccountCheck("OpenAI asked Codexex to wait before the next check.")
            }
            statusMessage = "Try again \(relativeDescription(for: retryAvailableAt))."
            scheduleRetryCooldownRecovery()
            return true
        }
        defer { scheduleRetryCooldownRecovery() }
        let checkStartedAt = Date()
        do {
            let outcome = try await service.fetchSnapshot()
            let isCurrent = await service.savedReadingCheck()
            guard Task.isCancelled == false,
                  generation == accountOperationGeneration,
                  previewModeEnabled == false else { return true }
            switch outcome {
            case .superseded:
                return false
            case .loaded:
                guard isCurrent() else { return false }
                readingIsCurrent = isCurrent
                recordQuotaTry(failedTemporarily: false)
            case .unavailable(_, _, let retry):
                recordQuotaTry(failedTemporarily: retry.isTransient)
            case .signedOut, .authExpired:
                recordQuotaTry(failedTemporarily: false)
            }
            await applySnapshotOutcome(outcome, checkStartedAt: checkStartedAt)
        } catch {
            guard Task.isCancelled == false,
                  generation == accountOperationGeneration,
                  previewModeEnabled == false else { return true }
            recordQuotaTry(failedTemporarily: true)
            if liveAccountState == .checking {
                failAccountCheck(message(for: error))
            } else {
                applyError(message(for: error))
            }
            await markLiveActivityStale(checkStartedAt: checkStartedAt)
        }
        return true
    }

    private func recordQuotaTry(failedTemporarily: Bool) {
        quotaTriedAt = now()
        failedQuotaChecks = failedTemporarily ? failedQuotaChecks + 1 : 0
    }

    /// No check could tell whether the saved account can be used. The screen then offers another try.
    private func failAccountCheck(_ message: String) {
        liveAccountState = .unavailable
        retriesTransientAccountFailure = true
        // The age of a stored reading must not put the next try off.
        failedQuotaChecks = max(failedQuotaChecks, 1)
        applyError(message)
    }

    private func setRetryDeadline(_ date: Date?) {
        retryAvailableAt = date.map { min($0, now().addingTimeInterval(Self.longestRetryWait)) }
        if let retryAvailableAt {
            defaults.set([now(), retryAvailableAt], forKey: Self.retryDeadlineKey)
        } else {
            defaults.removeObject(forKey: Self.retryDeadlineKey)
        }
    }

    /// Another model of this app, or an earlier launch, may have been told to wait.
    private func adoptStoredRetryDeadline() {
        // The moment it was stored, then its end. A moment in the future means that the clock was set back since.
        let stored = defaults.array(forKey: Self.retryDeadlineKey) as? [Date] ?? []
        let isPlausible = stored.count == 2
            && stored[0].timeIntervalSince(now()) <= CodexQuotaFreshness.futureTolerance
        let deadline = isPlausible ? stored[1] : nil
        if retryAvailableAt != deadline { retryAvailableAt = deadline }
    }

    private func scheduleRetryCooldownRecovery() {
        retryCooldownTask?.cancel()
        retryCooldownTask = nil
        guard let deadline = retryAvailableAt, deadline > now() else { return }
        let wait = deadline.timeIntervalSince(now())
        retryCooldownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait + 0.05))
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
        setRetryDeadline(nil)
        // The tries of the previous account say nothing about the next one.
        quotaTriedAt = nil
        failedQuotaChecks = 0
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
        setRetryDeadline(nil)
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
        adoptStoredRetryDeadline()
        scheduleRetryCooldownRecovery()
        if autoCheckSignInOnReturn, hasPendingSignIn {
            await checkSignInAfterReturn()
        } else if refreshWhenActive {
            await refreshDueSources()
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
        if generation == accountOperationGeneration {
            // Until the sign-in was gone, a background check could still publish its reading.
            notificationScheduler.clear()
            publishWidgetData()
        }
        await stopLiveActivity(announce: false)
        guard generation == accountOperationGeneration else { return }
        if let failure {
            liveAccountState = .unavailable
            retriesTransientAccountFailure = false
            applyError(failure)
        } else {
            errorMessage = nil
            setRetryDeadline(nil)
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
        // iOS may still be asking for permission; its answer belongs to the choice that this reset removes.
        quotaNotificationChange += 1
        isUpdatingQuotaNotifications = false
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
        await clearWebsiteData()
        do {
            try await historyStore.clear()
            unassignedHistoryCount = 0
        } catch {
            failures.append(message(for: error))
        }

        CodexiOSAppResetter.resetLocalData(defaults: defaults)
        apiMonitor.keepPendingRemoval()
        pushRegistrationManager.clearLocalRecords()

        previewModeEnabled = false
        quotaNotificationsEnabled = false
        disabledQuotaNotificationKinds = Self.disabledQuotaNotificationKinds(in: defaults)
        // Until the sign-in was gone, a background check could still publish its reading.
        notificationScheduler.clear()
        publishWidgetData()
        apiMonitor.setPreview(false)
        snapshot = nil
        clearActiveAccountHistory()
        lastUpdatedAt = nil
        setRetryDeadline(nil)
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
            await self.restoreLastReading(accountGeneration: generation)
            guard self.accountOperationGeneration == generation,
                  self.previewModeEnabled == false else { return }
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
        usageHistory = CodexiOSPreviewData.history(for: preview)
        usageHistoryFailure = nil
        unassignedHistoryCount = 0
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
            confirmedReadingCount += 1
            lastUpdatedAt = snapshot.capturedAt
            errorMessage = nil
            setRetryDeadline(nil)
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
            unassignedHistoryCount = appended.unassignedCount
            await updateQuotaNotifications(with: snapshot, generation: notificationGeneration)
            guard readingIsCurrent() else { return }
            await updateLiveActivity(with: snapshot)
        case .signedOut:
            errorMessage = nil
            setRetryDeadline(nil)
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
            setRetryDeadline(nil)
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
            setRetryDeadline(retry.retryAfter)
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
            if state.isRunning { recordOwner(snapshot.accountScope, forKey: Self.liveActivityOwnerKey) }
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
        // A cancelled stop leaves the activity, and a newer call can have recorded its own owner.
        if state.isRunning == false { defaults.removeObject(forKey: Self.liveActivityOwnerKey) }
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

    func updateLiveActivityPresentation(showFiveHour: Bool, showUsedQuota: Bool) async {
        let reading = isSignedIn && readingIsCurrent() ? snapshot : nil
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
        // Also without a checked reading: an earlier run can have left notices that name figures.
        if enabled, previewModeEnabled == false, isResetting == false {
            notificationScheduler.removeNoticesWithFigures(now: now())
        }
        if let snapshot = checkedSnapshot, readingIsCurrent(), previewModeEnabled == false, isResetting == false,
           notificationScheduler.isEnabled {
            await notificationScheduler.discreetPreferenceChanged(
                discreet: enabled,
                snapshot: snapshot,
                insights: notificationInsights(for: snapshot),
                now: now(),
                isCurrent: readingIsCurrent
            )
        }
    }

    /// The person chose another refresh interval, which also changes when a widget calls its reading old.
    func refreshIntervalDidChange() {
        publishWidgetData()
    }

    /// A widget or Live Activity tap: select the matching source, then refresh unless the source needs connecting.
    func handleWidgetLink(_ link: MonitoringWidgetLink) async {
        requestedWidgetLink = link
        guard link.isConnectionRecovery == false else { return }
        await refresh()
    }

    func clearWidgetLink() { requestedWidgetLink = nil }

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
        guard isUpdatingQuotaNotifications == false, isResetting == false else { return }
        quotaNotificationChange += 1
        let change = quotaNotificationChange
        isUpdatingQuotaNotifications = true
        defer { if change == quotaNotificationChange { isUpdatingQuotaNotifications = false } }

        guard enabled else {
            notificationScheduler.isEnabled = false
            quotaNotificationsEnabled = false
            notificationScheduler.clear()
            await synchronizeWidgetAvailability()
            return
        }

        // The only place that may show the system permission prompt.
        let state = await notificationScheduler.authorizationState(requestIfNeeded: true)
        guard change == quotaNotificationChange else { return }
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

    func isQuotaNotificationEnabled(_ kind: CodexQuotaNotificationKind) -> Bool {
        disabledQuotaNotificationKinds.contains(kind) == false
    }

    func setQuotaNotification(_ kind: CodexQuotaNotificationKind, enabled: Bool) {
        defaults.set(enabled, forKey: kind.enabledKey)
        disabledQuotaNotificationKinds = Self.disabledQuotaNotificationKinds(in: defaults)
        // An earlier run may have planned it, and this one may have no checked reading yet.
        if kind == .fiveHourResetSoon, enabled == false { notificationScheduler.cancelResetReminder(now: now()) }
        // One after the other, so that the plan of the last choice is the one that stays.
        let previous = quotaNotificationChoiceTask
        quotaNotificationChoiceTask = Task { [weak self] in
            await previous?.value
            guard let self, let snapshot = self.checkedSnapshot else { return }
            await self.updateQuotaNotifications(with: snapshot, generation: self.accountOperationGeneration)
        }
    }

    private static func disabledQuotaNotificationKinds(in defaults: UserDefaults) -> Set<CodexQuotaNotificationKind> {
        Set(CodexQuotaNotificationKind.allCases.filter { defaults.object(forKey: $0.enabledKey) as? Bool == false })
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

    /// The forecast belongs to the time of the reading. Whether a notice is still due is decided by the clock.
    private func updateQuotaNotifications(with snapshot: CodexSnapshot, generation: UInt64) async {
        guard previewModeEnabled == false,
              isResetting == false,
              readingIsCurrent(),
              generation == accountOperationGeneration,
              // Forecast analysis exists only for notifications, so skip it when they are off.
              notificationScheduler.isEnabled else { return }
        await notificationScheduler.update(
            snapshot: snapshot, insights: notificationInsights(for: snapshot), now: now(), isCurrent: readingIsCurrent
        )
    }

    private func notificationInsights(for snapshot: CodexSnapshot) -> CodexUsageInsights? {
        CodexUsageHistoryAnalytics.insights(
            snapshot: snapshot, samples: usageHistory, historyFailure: usageHistoryFailure, now: snapshot.capturedAt
        )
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
        guard needsBackgroundRefresh, previewModeEnabled == false else {
            backgroundRefreshScheduler.cancel()
            await removeEndedPushRegistration()
            return true
        }

        // The open app's own model may have begun a sign-in, sign-out or reset while the wake prepared.
        guard isAccountChanging == false else { return true }

        // The API widget shows only the dollars remaining, so nothing else is worth a request here.
        let checksAPI = refreshAPIWidgets && installedWidgetKinds.contains(MonitoringWidgetStore.apiKind)
            && apiMonitor.canCheckBalance
        await refresh(includeAPIMonitor: checksAPI, prioritizeQuota: true, automatic: true)
        // A reading without a weekly period leaves the activity stale, but the quota check itself succeeded.
        let lacksWeeklyPeriod = checkedSnapshot.map {
            CodexLiveActivityPresentation.state(snapshot: $0, showFiveHour: false) == nil
        } ?? false
        let quotaFresh = errorMessage == nil && checkedSnapshot != nil
            && (!isLiveActivityRunning || !isLiveActivityStale || lacksWeeklyPeriod)
        let balanceFresh = apiMonitor.balance != nil && apiMonitor.error == nil && apiMonitor.balanceError == nil
        let succeeded = !Task.isCancelled && (quotaFresh || (checksAPI && balanceFresh))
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

    private func applyError(_ message: String) {
        errorMessage = message
        statusMessage = message
    }

    private func markLiveActivityStale(checkStartedAt: Date) async {
        guard previewModeEnabled == false, snapshot != nil || isLiveActivityRunning else { return }
        // The sign-in of this model's reading is gone, so its failed check says nothing about the activity.
        guard readingIsCurrent() else { return }
        if await endLiveActivityOfAnotherAccount() { return }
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
        let showsAllowance = CodexLiveActivityPresentation.state(snapshot: snapshot, showFiveHour: false) != nil
        if showsAllowance == false, belongsToOther(than: snapshot.accountScope, key: Self.liveActivityOwnerKey) {
            // The activity could only keep its last reading, and that is another account's.
            await stopLiveActivity(announce: false)
            return
        }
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
        if state.isRunning, showsAllowance { recordOwner(snapshot.accountScope, forKey: Self.liveActivityOwnerKey) }
        // Without a weekly period the activity keeps its previous reading, marked as old.
        isLiveActivityStale = state.isRunning && showsAllowance == false
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    /// Ends an activity that shows another account than the saved one, as after a launch or a wake that
    /// follows a change of account. Returns false when it may stay.
    @discardableResult
    private func endLiveActivityOfAnotherAccount() async -> Bool {
        guard defaults.string(forKey: Self.liveActivityOwnerKey) != nil else { return false }
        let saved = await service.savedAccount().flatMap { CodexAccountScope(account: $0) }
        guard let scope = saved ?? activeAccountScope, belongsToOther(than: scope, key: Self.liveActivityOwnerKey) else { return false }
        await stopLiveActivity(announce: false)
        return true
    }

    /// True when the held allowance was recorded for another account, or for one that has no mark. An
    /// allowance without a record is from a version that kept none, and a sign-out would have removed it.
    private func belongsToOther(than scope: CodexAccountScope?, key: String) -> Bool {
        guard let owner = defaults.string(forKey: key) else { return false }
        return scope?.rawValue != owner
    }

    /// Kept as an empty text for an account without a mark, so no other account is taken for it.
    private func recordOwner(_ scope: CodexAccountScope?, forKey key: String) {
        defaults.set(scope?.rawValue ?? "", forKey: key)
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
              needsBackgroundRefresh, !previewModeEnabled, !isResetting else { return }
        backgroundRefreshScheduler.schedule(cadence: liveActivityCadence)
    }

    private func synchronizeWidgetAvailability() async {
        installedWidgetKinds = await widgetPublisher.installedWidgetKinds()
        guard !Task.isCancelled else { return }
        if previewModeEnabled || !needsBackgroundRefresh {
            backgroundRefreshScheduler.cancel()
        }
        scheduleBackgroundLiveActivityRefreshIfNeeded()
    }

    private func publishWidgetData() {
        let update = widgetUpdate()
        switch update.quota {
        case .updated where update.isPreview:
            defaults.removeObject(forKey: Self.widgetQuotaOwnerKey)
        case .updated:
            if belongsToOther(than: snapshot?.accountScope, key: Self.widgetQuotaOwnerKey) {
                // The merge keeps the newer of two readings, which is right only within one account.
                widgetPublisher.publish(MonitoringWidgetUpdate(quota: .cleared))
            }
            recordOwner(snapshot?.accountScope, forKey: Self.widgetQuotaOwnerKey)
        case .cleared:
            defaults.removeObject(forKey: Self.widgetQuotaOwnerKey)
        case .unchanged, .markedStale:
            break
        }
        widgetPublisher.publish(update)
    }

    /// Per-source change for the widgets. A source this run did not check stays `.unchanged`,
    /// so a subscription-only wake keeps the API balance and an API-only check keeps the quota.
    private func widgetUpdate() -> MonitoringWidgetUpdate {
        if isResetting { return .clearAll }
        let ageLimit = MonitoringWidgetSnapshot.ageLimit(refreshInterval: liveActivityCadence)
        if previewModeEnabled {
            return .init(
                quota: snapshot.map { .updated(.init(snapshot: $0, isStale: false)) } ?? .cleared,
                api: .cleared,
                isPreview: true,
                ageLimit: ageLimit
            )
        }

        // Still connected, but without a new allowance reading: the widget keeps the one it holds,
        // with its own check time, instead of asking the person to connect. Another account's reading goes.
        let knownScope = checkedSnapshot?.accountScope ?? activeAccountScope
        let holdsOtherAccount = (checkedSnapshot != nil || knownScope != nil)
            && belongsToOther(than: knownScope, key: Self.widgetQuotaOwnerKey)
        let retained: MonitoringWidgetSourceChange<MonitoringWidgetQuotaReading> =
            holdsOtherAccount ? .cleared : errorMessage != nil ? .markedStale : .unchanged
        let quota: MonitoringWidgetSourceChange<MonitoringWidgetQuotaReading>
        if checkedSnapshot != nil, readingIsCurrent() == false {
            // Another model signed out or changed the account and has published that already.
            quota = .unchanged
        } else if let snapshot = checkedSnapshot {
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
        if apiMonitor.keyIsLocked {
            api = .unchanged
        } else if apiMonitor.deletionPending || (!apiMonitor.hasKey && apiMonitor.error == nil) {
            api = .cleared
        } else if apiMonitor.hasKey, apiMonitor.keyKind == .billingSession, !apiMonitor.unofficialBalanceEnabled {
            api = .cleared
        } else if apiMonitor.balance?.hasNoPrepaidCredits == true {
            // The widget holds only an amount, and $0.00 would say that credit was used up.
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
            api = apiMonitor.canCheckBalance ? .markedStale : .cleared
        } else {
            api = .unchanged
        }
        return .init(quota: quota, api: api, isPreview: false, ageLimit: ageLimit)
    }

    private var needsBackgroundRefresh: Bool {
        isLiveActivityRunning || wantsNotificationRefresh || hasWidgetRefreshSource
    }

    /// An installed widget counts only while a check can still bring a reading of the kind that it shows.
    private var hasWidgetRefreshSource: Bool {
        (installedWidgetKinds.contains(MonitoringWidgetStore.quotaKind) && canRefreshQuotaWidget)
            || (installedWidgetKinds.contains(MonitoringWidgetStore.apiKind) && canRefreshBalanceWidget)
    }

    private var canRefreshQuotaWidget: Bool {
        switch liveAccountState {
        // Until a check has ended, a saved sign-in may be there, and iOS may end the app before it does.
        case .checking, .signedIn: true
        // A failed check of a saved sign-in is tried again, also when no reading was ever loaded.
        case .unavailable: retriesTransientAccountFailure || snapshot != nil || hasUnconfirmedWidgetQuota
        case .signedOut, .authExpired, .pendingSignIn: false
        }
    }

    private var canRefreshBalanceWidget: Bool {
        // A key that could not be read is tried again while the widget still holds its balance.
        apiMonitor.canCheckBalance || (!apiMonitor.hasKey && apiMonitor.error != nil
            && widgetPublisher.currentSnapshot()?.apiRemainingUSD != nil)
    }

    /// The widget still shows the quota of an earlier run, and this run has not confirmed or removed it.
    private var hasUnconfirmedWidgetQuota: Bool {
        guard let published = widgetPublisher.currentSnapshot() else { return false }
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
        setRetryDeadline(nil)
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

    private func relativeDescription(for date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now())
    }

    private static let manualSignInMessage =
        "Could not open Safari. Copy the code, then open auth.openai.com/codex/device manually."
}
