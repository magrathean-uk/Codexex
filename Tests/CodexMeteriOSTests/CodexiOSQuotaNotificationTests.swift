import UIKit
import UserNotifications
import XCTest
import CodexMeterCore
@testable import Codexex

@MainActor
final class RecordingNotificationCenter: CodexiOSNotificationCenter {
    var state: CodexNotificationAuthorizationState
    var stateAfterPrompt: CodexNotificationAuthorizationState = .authorized
    private(set) var promptCount = 0
    private(set) var statusChecks = 0
    private(set) var added: [CodexiOSNotificationRequest] = []
    private(set) var pending: [String: CodexiOSNotificationRequest] = [:]
    private(set) var delivered: [String: CodexiOSNotificationRequest] = [:]
    private(set) var removedPending: [String] = []
    private(set) var removedDelivered: [String] = []

    init(state: CodexNotificationAuthorizationState = .authorized) {
        self.state = state
    }

    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        statusChecks += 1
        if requestIfNeeded, state == .notDetermined {
            promptCount += 1
            state = stateAfterPrompt
        }
        return state
    }

    func add(_ request: CodexiOSNotificationRequest) async -> Bool {
        added.append(request)
        // Same identifier replaces, as UNUserNotificationCenter does.
        if request.fireDate == nil {
            pending.removeValue(forKey: request.identifier)
            delivered[request.identifier] = request
        } else {
            pending[request.identifier] = request
        }
        return true
    }

    func removePending(identifiers: [String]) {
        removedPending += identifiers
        identifiers.forEach { pending.removeValue(forKey: $0) }
    }

    func removeDelivered(identifiers: [String]) {
        removedDelivered += identifiers
        identifiers.forEach { delivered.removeValue(forKey: $0) }
    }
}

@MainActor
private struct NoopWidgetPublisher: CodexiOSWidgetPublishing {
    func publish(_ value: MonitoringWidgetSnapshot) {}
    func clear() {}
    func hasInstalledWidgets() async -> Bool { false }
}

@MainActor
private final class NoopWakeRegistration: CodexiOSPushRegistering {
    func enable() async {}
    func disable() async {}
    func didRegister(deviceToken: Data) async {}
}

@MainActor
final class CodexiOSQuotaNotificationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var temporaryURLs: [URL] = []

    override func tearDown() {
        temporaryURLs.forEach { try? FileManager.default.removeItem(at: $0) }
        temporaryURLs = []
        super.tearDown()
    }

    private var pressureID: String {
        CodexiOSQuotaNotificationIdentifier.identifier(for: .fiveHourPressure)
    }

    private var resetSoonID: String {
        CodexiOSQuotaNotificationIdentifier.identifier(for: .fiveHourResetSoon)
    }

    func testSchedulesPressureNowAndResetReminderAheadAfterRefresh() async {
        let center = RecordingNotificationCenter()
        let (model, _) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )

        await model.refresh()

        XCTAssertEqual(Set(center.added.map(\.identifier)), [pressureID, resetSoonID])
        XCTAssertEqual(center.added.first { $0.identifier == pressureID }?.title, "5-hour allowance running low")
        XCTAssertNil(center.added.first { $0.identifier == pressureID }?.fireDate)
        XCTAssertEqual(center.added.first { $0.identifier == resetSoonID }?.title, "5-hour window resets soon")
    }

    func testDisabledNotificationsRunNoForecastAnalysisAndEnabledOnesDo() async {
        let disabledCenter = RecordingNotificationCenter()
        let (disabled, _) = makeModel(
            center: disabledCenter,
            enabled: false,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        let beforeDisabled = CodexUsageHistoryAnalytics.diagnostics.insightEvaluationCount
        await disabled.refresh()
        XCTAssertEqual(CodexUsageHistoryAnalytics.diagnostics.insightEvaluationCount, beforeDisabled)
        XCTAssertTrue(disabledCenter.added.isEmpty)

        let enabledCenter = RecordingNotificationCenter()
        let (enabled, _) = makeModel(
            center: enabledCenter,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        let beforeEnabled = CodexUsageHistoryAnalytics.diagnostics.insightEvaluationCount
        await enabled.refresh()
        XCTAssertGreaterThan(CodexUsageHistoryAnalytics.diagnostics.insightEvaluationCount, beforeEnabled)
    }

    func testResetReminderTriggersAtResetMinusLeadTime() async {
        let center = RecordingNotificationCenter()
        let resetOffset: TimeInterval = 2 * 60 * 60
        let (model, _) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 80, resetOffset: resetOffset)
        )

        await model.refresh()

        let request = center.pending[resetSoonID]
        XCTAssertEqual(request?.fireDate, now.addingTimeInterval(resetOffset - 15 * 60))
        // Absolute reset clock and a qualified measured figure; never time remaining.
        XCTAssertEqual(
            request?.body,
            "Resets \(CodexTimeText.clock(now.addingTimeInterval(resetOffset))). Was 80% used at last check (\(CodexTimeText.clock(now)))."
        )
        XCTAssertNil(center.pending[pressureID])
    }

    func testRefreshReplacesPendingRequestInsteadOfStacking() async {
        let center = RecordingNotificationCenter()
        let (model, service) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )

        await model.refresh()
        await model.refresh()
        await service.setSnapshot(makeSnapshot(fiveHourUsed: 93, resetOffset: 3 * 60 * 60))
        await model.refresh()

        XCTAssertEqual(center.pending.count, 1)
        XCTAssertEqual(center.pending[resetSoonID]?.fireDate, now.addingTimeInterval(3 * 60 * 60 - 15 * 60))
        XCTAssertEqual(center.added.filter { $0.identifier == resetSoonID }.count, 3)
        // Pressure for the first window is announced once; the next window is a new announcement.
        XCTAssertEqual(center.added.filter { $0.identifier == pressureID }.count, 2)
        XCTAssertEqual(center.delivered.count, 1)
    }

    func testRefreshWithoutReminderRemovesStalePendingRequest() async {
        let center = RecordingNotificationCenter()
        let (model, service) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 80, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()
        XCTAssertNotNil(center.pending[resetSoonID])

        // A banked reset: nothing used and a later reset.
        await service.setSnapshot(makeSnapshot(fiveHourUsed: 0, resetOffset: 5 * 60 * 60))
        await model.refresh()

        XCTAssertNil(center.pending[resetSoonID])
        XCTAssertEqual(center.added.map(\.identifier), [resetSoonID])
    }

    func testAReminderCancelledBeforeItWasDueIsAnnouncedInsideTheLeadTime() async {
        for permissionIsMissing in [false, true] {
            let center = RecordingNotificationCenter()
            let scheduler = makeScheduler(center: center)
            let resetOffset: TimeInterval = 2 * 60 * 60
            await scheduler.update(snapshot: makeSnapshot(fiveHourUsed: 71, resetOffset: resetOffset), insights: nil, now: now)
            XCTAssertNotNil(center.pending[resetSoonID])

            if permissionIsMissing { center.state = .denied }
            await scheduler.update(
                snapshot: makeSnapshot(fiveHourUsed: permissionIsMissing ? 71 : 69, resetOffset: resetOffset),
                insights: nil, now: now.addingTimeInterval(30 * 60))
            XCTAssertNil(center.pending[resetSoonID])

            center.state = .authorized
            let reading = makeSnapshot(fiveHourUsed: 88, resetOffset: resetOffset)
            for minutes in [110.0, 112] {
                await scheduler.update(snapshot: reading, insights: nil, now: now.addingTimeInterval(minutes * 60))
            }
            XCTAssertEqual(center.added.filter { $0.identifier == resetSoonID && $0.fireDate == nil }.count, 1)
        }
    }

    func testAReminderThatWasDueIsNotRepeated() async {
        let center = RecordingNotificationCenter()
        let scheduler = makeScheduler(center: center)
        let resetOffset: TimeInterval = 2 * 60 * 60
        await scheduler.update(snapshot: makeSnapshot(fiveHourUsed: 80, resetOffset: resetOffset), insights: nil, now: now)

        // It arrived at 105 minutes. A lower figure and a shifted reset change nothing about that.
        for (minutes, used, shift) in [(105.1, 80.0, 30.0), (107.0, 69.0, 0.0), (108.0, 85.0, 0.0)] {
            await scheduler.update(
                snapshot: makeSnapshot(fiveHourUsed: used, resetOffset: resetOffset + shift),
                insights: nil, now: now.addingTimeInterval(minutes * 60))
        }
        XCTAssertEqual(center.added.filter { $0.identifier == resetSoonID }.count, 1)
    }

    func testDeliveredNoticeLeavesWithItsWindow() async {
        let center = RecordingNotificationCenter()
        let scheduler = makeScheduler(center: center)
        await scheduler.update(snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60), insights: nil, now: now)
        await scheduler.update(
            snapshot: makeSnapshot(fiveHourUsed: 95, resetOffset: 2 * 60 * 60 + 1), insights: nil, now: now.addingTimeInterval(60))
        XCTAssertNotNil(center.delivered[pressureID])

        await scheduler.update(
            snapshot: makeSnapshot(fiveHourUsed: 5, resetOffset: 7 * 60 * 60), insights: nil, now: now.addingTimeInterval(3 * 60 * 60))
        XCTAssertNil(center.delivered[pressureID])
    }

    func testDeliveredNoticeLeavesWithItsPeriodAndIsNotRepeatedInTheSameCycle() async {
        let center = RecordingNotificationCenter()
        let scheduler = makeScheduler(center: center)
        let both = makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        func reading(primary: CodexQuotaWindow?) -> CodexSnapshot {
            CodexSnapshot(
                capturedAt: now, executablePath: both.executablePath, account: both.account,
                limits: [CodexLimit(
                    id: "codex", rawLimitName: "Codex", bucket: .codex, primary: primary, secondary: nil,
                    credits: CodexCredits(hasCredits: true, unlimited: false, balance: nil))])
        }
        await scheduler.update(snapshot: both, insights: nil, now: now)
        XCTAssertNotNil(center.delivered[pressureID])
        XCTAssertNotNil(center.pending[resetSoonID])

        // Credits alone do not say that the period is gone.
        await scheduler.update(snapshot: reading(primary: nil), insights: nil, now: now.addingTimeInterval(60))
        XCTAssertNotNil(center.delivered[pressureID])

        await scheduler.update(
            snapshot: reading(primary: both.codexLimit?.weeklyWindow), insights: nil, now: now.addingTimeInterval(120))
        XCTAssertNil(center.delivered[pressureID])
        XCTAssertNil(center.pending[resetSoonID])

        // The period returns with the same reset: the warning was given, and the reminder was not due yet.
        await scheduler.update(snapshot: both, insights: nil, now: now.addingTimeInterval(180))
        XCTAssertNil(center.delivered[pressureID])
        XCTAssertNotNil(center.pending[resetSoonID])
    }

    func testWindowInsideLeadTimeNotifiesOnceWithoutBackgroundSchedule() async {
        let center = RecordingNotificationCenter()
        let (model, _) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 76, resetOffset: 10 * 60)
        )

        await model.refresh()
        await model.refresh()

        XCTAssertEqual(center.added.map(\.identifier), [resetSoonID])
        XCTAssertNil(center.added.first?.fireDate)
    }

    func testSignOutRemovesPendingAndDeliveredRequests() async {
        let center = RecordingNotificationCenter()
        let (model, _) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()
        XCTAssertFalse(center.pending.isEmpty)
        XCTAssertFalse(center.delivered.isEmpty)

        await model.signOut()

        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(center.delivered.isEmpty)
        XCTAssertEqual(Set(center.removedPending), Set(CodexiOSQuotaNotificationIdentifier.all))
        XCTAssertEqual(Set(center.removedDelivered), Set(CodexiOSQuotaNotificationIdentifier.all))
    }

    func testResetAppRemovesRequestsAndTurnsPreferenceOff() async {
        let center = RecordingNotificationCenter()
        let (model, _, defaults) = makeModelWithDefaults(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()

        await model.resetApp()

        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(center.delivered.isEmpty)
        XCTAssertFalse(model.quotaNotificationsEnabled)
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.quotaNotificationFingerprints))
    }

    func testPreviewModeNeverSchedules() async {
        let center = RecordingNotificationCenter()
        let (model, _, defaults) = makeModelWithDefaults(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        let realSnapshot = makeSnapshot(fiveHourUsed: 95, resetOffset: 3_600)
        let preview = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: { .loaded(realSnapshot) }),
            defaults: defaults,
            historyStore: model.historyStore,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: false, activityID: nil)),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: NoopWakeRegistration(),
            widgetPublisher: NoopWidgetPublisher(),
            notificationCenter: center,
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        XCTAssertTrue(preview.previewModeEnabled)
        XCTAssertNotNil(preview.snapshot)

        await preview.refresh()
        await preview.setQuotaNotificationsEnabled(true)

        XCTAssertTrue(center.added.isEmpty)
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testEnablingPreviewModeClearsRealRequests() async {
        let center = RecordingNotificationCenter()
        let (model, _) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()

        model.enablePreviewMode()

        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(center.delivered.isEmpty)
    }

    func testPreferenceOffRequestsNothingAndNeverPrompts() async {
        let center = RecordingNotificationCenter(state: .notDetermined)
        let (model, _) = makeModel(
            center: center,
            enabled: false,
            snapshot: makeSnapshot(fiveHourUsed: 95, resetOffset: 2 * 60 * 60)
        )

        await model.start()
        await model.refresh()

        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(center.promptCount, 0)
        XCTAssertEqual(center.statusChecks, 0)
    }

    func testPermissionIsRequestedOnlyWhenUserTurnsNotificationsOn() async {
        let center = RecordingNotificationCenter(state: .notDetermined)
        let (model, _) = makeModel(
            center: center,
            enabled: false,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()
        await model.refreshQuotaNotificationAuthorization()
        XCTAssertEqual(center.promptCount, 0)
        XCTAssertEqual(model.quotaNotificationAuthorizationState, .notDetermined)

        await model.setQuotaNotificationsEnabled(true)

        XCTAssertEqual(center.promptCount, 1)
        XCTAssertTrue(model.quotaNotificationsEnabled)
        // Turning it on plans from the reading already on screen.
        XCTAssertEqual(Set(center.added.map(\.identifier)), [pressureID, resetSoonID])
    }

    func testDeniedPermissionKeepsPreferenceOffAndExplainsWhy() async {
        let center = RecordingNotificationCenter(state: .notDetermined)
        center.stateAfterPrompt = .denied
        let (model, _) = makeModel(
            center: center,
            enabled: false,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()

        await model.setQuotaNotificationsEnabled(true)

        XCTAssertFalse(model.quotaNotificationsEnabled)
        XCTAssertEqual(model.quotaNotificationAuthorizationState, .denied)
        XCTAssertEqual(model.quotaNotificationStatusMessage, "Blocked by iOS. Allow notifications in Settings.")
        XCTAssertTrue(center.added.isEmpty)
    }

    func testBlockedBackgroundRefreshIsExplainedWhileNotificationsAreOn() async {
        let (model, _) = makeModel(
            center: RecordingNotificationCenter(),
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 10, resetOffset: 3_600),
            backgroundRefreshStatus: .denied
        )

        await model.refreshQuotaNotificationAuthorization()
        XCTAssertTrue(model.isBackgroundRefreshBlocked)
        XCTAssertTrue(model.quotaNotificationStatusMessage?.hasPrefix("iOS blocks background checks") == true)

        await model.setQuotaNotificationsEnabled(false)
        XCTAssertNil(model.quotaNotificationStatusMessage)
    }

    func testOpenAppShowsOnlyItsOwnQuotaNotices() {
        for identifier in CodexiOSQuotaNotificationIdentifier.all {
            XCTAssertEqual(
                CodexiOSNotificationPresenter.presentationOptions(for: identifier), [.banner, .list, .sound]
            )
        }
        XCTAssertEqual(CodexiOSNotificationPresenter.presentationOptions(for: "another-notice"), [])
    }

    func testRevokedPermissionTurnsPreferenceOffAndClears() async {
        let center = RecordingNotificationCenter()
        let (model, _) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 80, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()
        XCTAssertFalse(center.pending.isEmpty)

        center.state = .denied
        await model.refreshQuotaNotificationAuthorization()

        XCTAssertFalse(model.quotaNotificationsEnabled)
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testOpenSettingsUsesSystemSettingsURL() async {
        let center = RecordingNotificationCenter(state: .denied)
        var opened: URL?
        let (model, _) = makeModel(
            center: center,
            enabled: false,
            snapshot: makeSnapshot(fiveHourUsed: 10, resetOffset: 3_600),
            openURLAction: { url in opened = url; return true }
        )

        await model.openNotificationSettings()

        XCTAssertEqual(opened?.absoluteString, UIApplication.openSettingsURLString)
    }

    func testBackgroundRefreshRunsForNotificationOnlyUsers() async {
        let center = RecordingNotificationCenter()
        let scheduler = StubBackgroundRefreshScheduler()
        let (model, service) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60),
            backgroundScheduler: scheduler
        )

        let success = await model.refreshLiveActivityInBackground()

        XCTAssertTrue(success)
        let fetches = await service.fetchCallCount()
        XCTAssertEqual(fetches, 1)
        XCTAssertFalse(center.added.isEmpty)
        XCTAssertFalse(scheduler.scheduledCadences.isEmpty)
    }

    func testBackgroundRefreshSkippedWhenNothingNeedsIt() async {
        let center = RecordingNotificationCenter()
        let (model, service) = makeModel(
            center: center,
            enabled: false,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )

        _ = await model.refreshLiveActivityInBackground()

        let fetches = await service.fetchCallCount()
        XCTAssertEqual(fetches, 0)
        XCTAssertTrue(center.added.isEmpty)
    }

    func testDiscreetPreferenceRewordsPendingReminderAndRemovesDeliveredDetail() async {
        let center = RecordingNotificationCenter()
        let (model, _, defaults) = makeModelWithDefaults(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()
        XCTAssertTrue(center.pending[resetSoonID]?.body.contains("92% used at last check") == true)
        XCTAssertNotNil(center.delivered[pressureID])

        await model.discreetExternalSummaryDidChange(true)

        XCTAssertTrue(CodexDiscreetPreference.isEnabled(defaults))
        XCTAssertNil(center.delivered[pressureID])
        let reminder = center.pending[resetSoonID]
        XCTAssertNotNil(reminder)
        XCTAssertFalse(reminder?.body.contains("%") ?? true)
        XCTAssertEqual(reminder?.title, "Codexex: 5-hour reset ahead")
    }

    func testDiscreetChangesDoNotRepeatAnAnnouncedReset() async {
        let center = RecordingNotificationCenter()
        let clock = SteppedTestClock(now)
        let (model, _, _) = makeModelWithDefaults(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 10 * 60),
            clock: { clock.date }
        )
        await model.refresh()
        XCTAssertNotNil(center.delivered[resetSoonID])

        // The reading grows older while the switch is used. Ten minutes in, the reset itself passes.
        for (minutes, discreet) in [(0.0, true), (1, false), (2, true), (10, false), (11, true)] {
            clock.date = now.addingTimeInterval(minutes * 60)
            await model.discreetExternalSummaryDidChange(discreet)
            XCTAssertNil(center.delivered[resetSoonID], "The notice with a figure has to go.")
        }

        XCTAssertEqual(center.added.map(\.identifier), [resetSoonID])
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testDiscreetChangeReplacesAReminderOnlyUntilItIsDue() async {
        let center = RecordingNotificationCenter()
        let scheduler = makeScheduler(center: center)
        let reading = makeSnapshot(fiveHourUsed: 80, resetOffset: 2 * 60 * 60)
        await scheduler.update(snapshot: reading, insights: nil, now: now)

        await scheduler.discreetPreferenceChanged(
            discreet: true, snapshot: reading, insights: nil, now: now.addingTimeInterval(104 * 60))
        XCTAssertEqual(center.added.count, 2)
        XCTAssertEqual(center.pending[resetSoonID]?.fireDate, now.addingTimeInterval(105 * 60))

        // It arrives at 105 minutes.
        for minutes in [105.0, 110] {
            await scheduler.discreetPreferenceChanged(
                discreet: true, snapshot: reading, insights: nil, now: now.addingTimeInterval(minutes * 60))
        }
        XCTAssertEqual(center.added.count, 2)

        // The next window is a new announcement.
        await scheduler.discreetPreferenceChanged(
            discreet: true, snapshot: makeSnapshot(fiveHourUsed: 75, resetOffset: 7 * 60 * 60),
            insights: nil, now: now.addingTimeInterval(3 * 60 * 60))
        XCTAssertEqual(center.added.count, 3)
        XCTAssertEqual(center.pending[resetSoonID]?.fireDate, now.addingTimeInterval(7 * 60 * 60 - 15 * 60))
    }

    func testDiscreetChangesKeepTheAnnouncedResetsOfTwoAccountsApart() async {
        let center = RecordingNotificationCenter()
        let scheduler = makeScheduler(center: center)
        let first = makeSnapshot(fiveHourUsed: 80, resetOffset: 10 * 60, email: "first@example.com")
        let second = makeSnapshot(fiveHourUsed: 80, resetOffset: 10 * 60, email: "second@example.com")
        await scheduler.update(snapshot: first, insights: nil, now: now)

        // The other account has the same reset time. Its own reminder is still sent, and only once.
        for (minute, discreet) in [(1.0, true), (2, false), (3, true)] {
            await scheduler.discreetPreferenceChanged(
                discreet: discreet, snapshot: second, insights: nil, now: now.addingTimeInterval(minute * 60))
        }
        XCTAssertEqual(center.added.map(\.identifier), [resetSoonID, resetSoonID])

        // A reminder of the first account that is still pending makes way for one of the second.
        let laterFirst = makeSnapshot(fiveHourUsed: 80, resetOffset: 6 * 60 * 60, email: "first@example.com")
        let laterSecond = makeSnapshot(fiveHourUsed: 80, resetOffset: 7 * 60 * 60, email: "second@example.com")
        await scheduler.update(snapshot: laterFirst, insights: nil, now: now.addingTimeInterval(60 * 60))
        await scheduler.discreetPreferenceChanged(
            discreet: true, snapshot: laterSecond, insights: nil, now: now.addingTimeInterval(61 * 60))
        XCTAssertEqual(center.added.count, 4)
        XCTAssertEqual(center.pending[resetSoonID]?.fireDate, now.addingTimeInterval(7 * 60 * 60 - 15 * 60))
    }

    func testRevokedPermissionRemovesPendingReminders() async {
        let center = RecordingNotificationCenter()
        let (model, _) = makeModel(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 80, resetOffset: 2 * 60 * 60)
        )
        await model.refresh()
        XCTAssertNotNil(center.pending[resetSoonID])

        center.state = .denied
        await model.refresh()

        XCTAssertNil(center.pending[resetSoonID])
    }

    func testTurningNotificationsOnLateDoesNotAnnounceAWindowThatHasEnded() async {
        let center = RecordingNotificationCenter()
        let clock = SteppedTestClock(now)
        let (model, _, _) = makeModelWithDefaults(
            center: center,
            enabled: false,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60),
            clock: { clock.date }
        )
        await model.refresh()

        clock.date += 4 * 60 * 60
        await model.setQuotaNotificationsEnabled(true)
        await model.discreetExternalSummaryDidChange(true)

        XCTAssertTrue(model.quotaNotificationsEnabled)
        XCTAssertTrue(center.added.isEmpty)
    }

    func testEachNoticeHasItsOwnSwitch() async throws {
        let center = RecordingNotificationCenter()
        let (model, _, defaults) = makeModelWithDefaults(
            center: center,
            enabled: true,
            snapshot: makeSnapshot(fiveHourUsed: 92, resetOffset: 2 * 60 * 60)
        )
        XCTAssertTrue(CodexQuotaNotificationKind.allCases.allSatisfy(model.isQuotaNotificationEnabled))
        model.setQuotaNotification(.fiveHourPressure, enabled: false)
        await model.refresh()
        XCTAssertFalse(model.isQuotaNotificationEnabled(.fiveHourPressure))
        XCTAssertEqual(center.added.map(\.identifier), [resetSoonID])

        model.setQuotaNotification(.fiveHourResetSoon, enabled: false)
        try await waitUntil { center.pending.isEmpty }
        XCTAssertEqual(defaults.object(forKey: CodexQuotaNotificationKind.fiveHourResetSoon.enabledKey) as? Bool, false)

        model.setQuotaNotification(.fiveHourResetSoon, enabled: true)
        try await waitUntil { center.pending[self.resetSoonID] != nil }
        XCTAssertNil(center.delivered[pressureID])
    }

    func testWeeklyForecastNoticeWaitsWhileHistoryCannotBeSaved() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "codexex-notification-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        temporaryURLs.append(folder)
        func setPermissions(_ permissions: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: permissions)], ofItemAtPath: folder.path)
        }
        defer { try? setPermissions(0o700) }
        // The store compares with the real clock, so these made-up readings are from the last days.
        let start = Date()
        func reading(hoursAgo: Double, weeklyUsed: Double) -> CodexSnapshot {
            let date = start.addingTimeInterval(-hoursAgo * 3_600)
            return CodexSnapshot(
                capturedAt: date,
                executablePath: "Codexex iOS Tests",
                account: CodexAccount(authType: "chatgpt", email: "history@example.test", planType: "PLUS"),
                limits: [CodexLimit(
                    id: "codex", rawLimitName: "Codex", bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: 95, windowDurationMinutes: 300, resetsAt: date.addingTimeInterval(4 * 3_600)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: weeklyUsed, windowDurationMinutes: 10_080, resetsAt: start.addingTimeInterval(3 * 86_400)
                    )
                )]
            )
        }
        let history = CodexUsageHistoryStore(fileURL: folder.appending(path: "usage-history.json"))
        for step in 1...8 {
            _ = await history.append(snapshot: reading(hoursAgo: Double(9 - step) * 10, weeklyUsed: Double(step) * 10))
        }
        let latest = reading(hoursAgo: 0, weeklyUsed: 88)
        func noticesAfterACheck() async -> Set<String> {
            let center = RecordingNotificationCenter()
            let defaults = UserDefaults(suiteName: "CodexiOSQuotaNotificationTests.\(UUID().uuidString)")!
            defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
            let model = CodexiOSModel(
                service: NotificationStubService(snapshot: latest),
                defaults: defaults,
                historyStore: history,
                liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: false, activityID: nil)),
                backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
                pushRegistrationManager: NoopWakeRegistration(),
                widgetPublisher: NoopWidgetPublisher(),
                notificationCenter: center,
                apiMonitor: makeIsolatedMonitor(),
                openURLAction: { _ in true },
                copyTextAction: { _ in },
                now: { start }
            )
            await model.refresh()
            return Set(center.added.map(\.identifier))
        }
        let weeklyID = CodexiOSQuotaNotificationIdentifier.identifier(for: .weeklyForecastRisk)

        try setPermissions(0o500)
        // The 5-hour warning comes from the reading itself and stays.
        let whileFailing = await noticesAfterACheck()
        XCTAssertTrue(whileFailing.contains(pressureID))
        XCTAssertFalse(whileFailing.contains(weeklyID))

        try setPermissions(0o700)
        let recovered = await noticesAfterACheck()
        XCTAssertTrue(recovered.contains(weeklyID))
    }

    // MARK: Helpers

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while condition() == false, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }

    private func makeScheduler(center: RecordingNotificationCenter) -> CodexiOSQuotaNotificationScheduler {
        let suiteName = "CodexiOSQuotaNotificationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        return CodexiOSQuotaNotificationScheduler(center: center, defaults: defaults)
    }

    private func makeModel(
        center: RecordingNotificationCenter,
        enabled: Bool,
        snapshot: CodexSnapshot,
        backgroundScheduler: StubBackgroundRefreshScheduler = StubBackgroundRefreshScheduler(),
        backgroundRefreshStatus: UIBackgroundRefreshStatus = .available,
        openURLAction: @escaping CodexiOSOpenURLAction = { _ in true }
    ) -> (CodexiOSModel, NotificationStubService) {
        let result = makeModelWithDefaults(
            center: center,
            enabled: enabled,
            snapshot: snapshot,
            backgroundScheduler: backgroundScheduler,
            backgroundRefreshStatus: backgroundRefreshStatus,
            openURLAction: openURLAction
        )
        return (result.0, result.1)
    }

    private func makeModelWithDefaults(
        center: RecordingNotificationCenter,
        enabled: Bool,
        snapshot: CodexSnapshot,
        backgroundScheduler: StubBackgroundRefreshScheduler = StubBackgroundRefreshScheduler(),
        backgroundRefreshStatus: UIBackgroundRefreshStatus = .available,
        openURLAction: @escaping CodexiOSOpenURLAction = { _ in true },
        clock: (@MainActor () -> Date)? = nil
    ) -> (CodexiOSModel, NotificationStubService, UserDefaults) {
        let capturedAt = now
        let suiteName = "CodexiOSQuotaNotificationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        if enabled {
            defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        }
        let historyURL = FileManager.default.temporaryDirectory
            .appending(path: "codexex-notification-history-\(UUID().uuidString).json")
        temporaryURLs.append(historyURL)
        let service = NotificationStubService(snapshot: snapshot)
        let model = CodexiOSModel(
            service: service,
            defaults: defaults,
            historyStore: CodexUsageHistoryStore(fileURL: historyURL),
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: false, activityID: nil)),
            backgroundRefreshScheduler: backgroundScheduler,
            pushRegistrationManager: NoopWakeRegistration(),
            widgetPublisher: NoopWidgetPublisher(),
            notificationCenter: center,
            backgroundRefreshStatus: { backgroundRefreshStatus },
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: openURLAction,
            copyTextAction: { _ in },
            clearWebsiteData: {},
            now: clock ?? { capturedAt }
        )
        return (model, service, defaults)
    }

    private func makeIsolatedMonitor() -> OpenAIMonitorModel {
        OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
            XCTFail("Notification tests must not perform provider API requests.")
            throw OpenAIAPIError.unavailable
        }), load: { nil }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in })
    }

    private func makeSnapshot(fiveHourUsed: Double, resetOffset: TimeInterval, email: String? = nil) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: now,
            executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatgpt", email: email, planType: "PLUS"),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: fiveHourUsed,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(resetOffset)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: 30,
                        windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(4 * 24 * 60 * 60)
                    )
                )
            ]
        )
    }
}

private actor NotificationStubService: CodexiOSServiceProtocol {
    private var snapshot: CodexSnapshot
    private var fetches = 0

    init(snapshot: CodexSnapshot) {
        self.snapshot = snapshot
    }

    func setSnapshot(_ snapshot: CodexSnapshot) { self.snapshot = snapshot }
    func fetchCallCount() -> Int { fetches }

    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome {
        fetches += 1
        return .loaded(snapshot)
    }

    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart? { nil }

    func beginSignIn() async throws -> CodexiOSDeviceAuthStart {
        CodexiOSDeviceAuthStart(
            flowID: "flow",
            verificationURL: URL(string: "https://auth.openai.com/codex/device")!,
            userCode: "CODE-0000"
        )
    }

    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult { .pending("Waiting.") }
    func cancelSignIn() async throws {}
    func signOut() async throws {}
}
