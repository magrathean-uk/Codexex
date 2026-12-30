import XCTest
import CodexMeterCore
@testable import CodexMeterApp

/// How the Mac model gets back to a true state after a failure. Synthetic accounts only.
@MainActor
final class CodexMenuBarModelRecoveryTests: XCTestCase {
    /// B signs in while A's mark is remembered and B's first check fails.
    func testHistoryOfTheRememberedAccountIsNotShownUnderANewSignIn() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ModelRecovery.\(suite)"))
        defer { defaults.removePersistentDomain(forName: "ModelRecovery.\(suite)") }
        let settings = CodexAppSettingsStore(defaults: defaults)
        settings.setAutoRefreshEnabled(false)
        func model(_ service: RecoveryService) -> CodexMenuBarModel {
            makeIsolatedModel(service: service, provider: IdleLocalUsageProvider(), suite: suite,
                              settingsStore: settings, deviceAuthPollingConfiguration: Self.fast)
        }
        let first = model(RecoveryService([.reading("a@example.invalid", 40)]))
        await first.start()
        XCTAssertEqual(first.usageHistory.count, 1)

        // Launch while the helper does not answer, then sign in with account B; its first check is offline.
        let second = model(RecoveryService([.noHelper, .offline]))
        await second.start()
        XCTAssertFalse(second.isSignedIn)
        second.startChatGPTSignIn(opensBrowser: false)
        try await waitUntil { second.isSignedIn && second.isRefreshing == false && second.lastError != nil }
        XCTAssertTrue(second.usageHistory.isEmpty, "A's readings are shown while B is signed in")

        // And at the next launch without a connection.
        let third = model(RecoveryService([.offline]))
        await third.start()
        XCTAssertTrue(third.isSignedIn)
        XCTAssertTrue(third.usageHistory.isEmpty, "A's readings are shown at B's next offline launch")
    }

    /// The task that leaving sample data queues has not run yet when the person goes back.
    func testReturningToSampleDataAtOnceShowsNoSavedReadings() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ModelRecovery.\(suite)"))
        defer { defaults.removePersistentDomain(forName: "ModelRecovery.\(suite)") }
        let settings = CodexAppSettingsStore(defaults: defaults)
        settings.setAutoRefreshEnabled(false)
        let model = makeIsolatedModel(
            service: RecoveryService([.reading("a@example.invalid", 40), .reading("b@example.invalid", 5), .offline]),
            provider: makeQueuedProvider(), suite: suite, settingsStore: settings)
        await model.start()
        await model.refreshNow(manual: true)
        XCTAssertEqual(model.usageHistory.map { $0.fiveHour?.usedPercent }, [5])

        model.enablePreviewMode()
        model.disablePreviewMode()
        model.enablePreviewMode()
        let sample = model.usageHistory
        XCTAssertFalse(sample.isEmpty)
        // Long enough for a wrong load to read the file and reach the display.
        for _ in 0..<40 where model.usageHistory == sample {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(model.usageHistory, sample, "saved readings are shown as sample data")
        XCTAssertTrue(model.previewModeEnabled)

        // An ordinary exit shows the readings of the last account again, also without a connection.
        model.disablePreviewMode()
        try await waitUntil { model.lastError != nil && model.isRefreshing == false }
        XCTAssertEqual(model.usageHistory.map { $0.fiveHour?.usedPercent }, [5])
    }

    /// A check by hand that fails leaves the timer on the long interval.
    func testAnUnreachableServiceIsTriedAgainEarlyAfterACheckByHand() async throws {
        let clock = RecordingClock()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ModelRecovery.\(suite)"))
        defer { defaults.removePersistentDomain(forName: "ModelRecovery.\(suite)") }
        let settings = CodexAppSettingsStore(defaults: defaults)
        settings.setRefreshIntervalSeconds(3_600)
        let service = RecoveryService([.reading("a@example.invalid", 40), .offline, .offline])
        let model = makeIsolatedModel(service: service, provider: IdleLocalUsageProvider(), suite: suite,
                                      settingsStore: settings, clock: clock.clock)
        await model.start()
        try await waitUntil { clock.sleeps.contains(3_600) }
        await model.refreshNow(manual: true)
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(clock.sleeps.contains(52), "waits asked for: \(clock.sleeps)")
    }

    /// Stop Reading, then a reset that fails after the settings are gone.
    func testAFailedResetDoesNotStartLocalActivityAgain() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ModelRecovery.\(suite)"))
        defer { defaults.removePersistentDomain(forName: "ModelRecovery.\(suite)") }
        let settings = CodexAppSettingsStore(defaults: defaults)
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(service: RecoveryService([.offline]), provider: provider, suite: suite,
                                      settingsStore: settings)
        model.stopReadingLocalSessions()
        model.setLaunchAtLoginEnabled(true) { _ in CodexLaunchAtLoginChangeResult(isEnabled: true, errorMessage: nil) }
        model.beginAppReset()
        _ = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        CodexAppResetter.resetAndQuit(
            disableLaunchAtLogin: { .init(isEnabled: false, errorMessage: nil) },
            resetData: { settings.removeAll(); return CodexAppResetResult(errors: ["Application data could not be deleted."]) },
            resume: { model.cancelAppReset() }, terminate: {})
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        let scans = await provider.startedCount
        XCTAssertEqual(scans, 0, "the default folder is read although reading was stopped")
        XCTAssertTrue(model.isLocalUsageStopped)
        XCTAssertFalse(model.launchAtLoginEnabled, "the login item is gone, but its switch is still on")
    }

    /// The sign-in forms show an error before the message, so an old one would hide what to do.
    func testAFailedCopyReplacesTheErrorOfAnEarlierCheck() async throws {
        let model = makeIsolatedModel(
            service: RecoveryService([.noHelper]), provider: makeQueuedProvider(),
            deviceAuthPollingConfiguration: .init(intervalSeconds: 60, timeoutSeconds: 120, requestTimeoutSeconds: 1),
            openURL: { _ in false })
        model.startChatGPTSignIn()
        try await waitUntil { model.authDeviceCode != nil && model.isSigningIn == false }
        XCTAssertNotNil(model.lastError)

        XCTAssertFalse(model.copyAuthCode(write: { _ in false }))
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.authStatusMessage, CodexSignInApprovalOutcome.copyFailedMessage)
        XCTAssertNotNil(model.authDeviceCode)
    }
    /// A reset that fails after the settings are gone asks for the login item again.
    func testAFailedResetReadsTheLoginItemOnlyThroughTheModel() async throws {
        for status in [
            CodexLoginItemStatus(isEnabled: true, requiresApproval: false),
            CodexLoginItemStatus(isEnabled: false, requiresApproval: false),
            CodexLoginItemStatus(isEnabled: false, requiresApproval: true),
        ] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "ModelRecovery.\(suite)"))
            defer { defaults.removePersistentDomain(forName: "ModelRecovery.\(suite)") }
            let settings = CodexAppSettingsStore(defaults: defaults)
            var questions = 0
            let model = makeIsolatedModel(
                service: RecoveryService([.offline]), provider: makeQueuedProvider(), suite: suite,
                settingsStore: settings, loginItemStatus: { questions += 1; return status })
            // The switch was on and still waited for approval when the reset began.
            model.setLaunchAtLoginEnabled(true) { _ in
                CodexLaunchAtLoginChangeResult(isEnabled: false, errorMessage: nil, requiresApproval: true)
            }
            XCTAssertEqual(questions, 0)

            model.beginAppReset()
            _ = await model.clearHelperStateForAppReset(clearWebsiteData: {})
            settings.removeAll()
            model.cancelAppReset()

            XCTAssertEqual(questions, 1)
            XCTAssertEqual(model.launchAtLoginEnabled, status.isEnabled)
            XCTAssertEqual(model.launchAtLoginNeedsApproval, status.requiresApproval)
            XCTAssertEqual(defaults.object(forKey: "codexex.launchAtLoginEnabled") as? Bool, status.isEnabled)
        }
    }

    /// The browser did not open, nobody polls, and the code has long run out.
    func testADeadCodeDoesNotStopAutomaticChecks() async throws {
        let service = RecoveryService([.reading("a@example.invalid", 40)])
        let model = makeIsolatedModel(
            service: service, provider: IdleLocalUsageProvider(),
            deviceAuthPollingConfiguration: .init(intervalSeconds: 1, timeoutSeconds: 0.05, requestTimeoutSeconds: 1),
            openURL: { _ in false })
        model.enablePreviewMode()
        model.startChatGPTSignIn()
        try await waitUntil { model.authDeviceCode != nil && model.lastError != nil }
        try await Task.sleep(for: .milliseconds(200))
        await model.refreshNow()
        XCTAssertNotNil(model.snapshot, "No automatic check until the person cancels the dead code.")
    }

    /// macOS answers late, before or after it shows the notice, and the person has done something meanwhile.
    func testANoticeThatIsAcceptedTooLateIsTakenBack() async throws {
        enum Step: CaseIterable { case signOut, reset, preview, allOff, kindOff, discreet }
        for holdsAnswer in [false, true] {
            for step in Step.allCases {
                let name = "\(step), \(holdsAnswer ? "shown" : "not yet shown")"
                let (model, settings, defaults, delivery) = try makeAlertingModel(
                    [Self.reading("a@example.invalid", 92)], delivery: LateNoticeDelivery(holdsAnswer: holdsAnswer))
                let check = Task { await model.refreshNow(manual: true) }
                try await waitUntil { delivery.isHolding }

                switch step {
                case .signOut:
                    model.signOut()
                    try await waitUntil { model.isSigningOut == false }
                case .reset:
                    model.beginAppReset()
                    _ = await model.clearHelperStateForAppReset(clearWebsiteData: {})
                    settings.removeAll()
                    model.finishAppReset()
                case .preview: model.enablePreviewMode()
                case .allOff: model.setQuotaNotificationsEnabled(false)
                case .kindOff: model.setQuotaNotification(.fiveHourPressure, enabled: false)
                case .discreet: CodexDiscreetPreference.set(true, in: defaults)
                }
                delivery.release()
                await check.value
                try await waitUntil { delivery.isIdle }
                try await Task.sleep(for: .milliseconds(20))

                XCTAssertTrue(delivery.shown.isEmpty, name)
                XCTAssertTrue(settings.quotaNotificationReceipts.deliveredFingerprints.isEmpty, name)
                guard step == .discreet else { continue }
                // Nothing was announced, so the next check says it in the new wording.
                await model.refreshNow(manual: true)
                XCTAssertEqual(delivery.shown.count, 1, name)
                XCTAssertFalse(delivery.shown.values.contains { $0.body.contains("92%") }, name)
            }
        }
    }

    /// Both accounts reset at the same moment, so their notices have one name.
    func testALateNoticeOfThePreviousAccountLeavesTheNextOneAlone() async throws {
        for holdsAnswer in [false, true] {
            let second = Self.reading("b@example.invalid", 95)
            let (model, settings, _, delivery) = try makeAlertingModel(
                [Self.reading("a@example.invalid", 92), second], delivery: LateNoticeDelivery(holdsAnswer: holdsAnswer))
            let firstCheck = Task { await model.refreshNow(manual: true) }
            try await waitUntil { delivery.isHolding }
            model.signOut()
            try await waitUntil { model.isSigningOut == false }
            let secondCheck = Task { await model.refreshNow(manual: true) }
            try await waitUntil { model.snapshot?.account.email == "b@example.invalid" }
            try await Task.sleep(for: .milliseconds(20))
            delivery.release()
            await firstCheck.value
            await secondCheck.value

            XCTAssertEqual(delivery.shown.count, 1)
            XCTAssertTrue(delivery.shown.values.allSatisfy { $0.body.contains("95%") })
            XCTAssertEqual(settings.quotaNotificationReceipts.accountScope, second.accountScope?.rawValue)
            XCTAssertEqual(Array(settings.quotaNotificationReceipts.deliveredFingerprints.keys), [.fiveHourPressure])

            let sent = delivery.requestCount
            await model.refreshNow(manual: true)
            XCTAssertEqual(delivery.requestCount, sent, "Each window is announced once.")
        }
    }

    func testANoticeThatMacOSRefusedIsSentAgain() async throws {
        let (model, settings, _, delivery) = try makeAlertingModel(
            [Self.reading("a@example.invalid", 92)], delivery: LateNoticeDelivery(holdsAnswer: nil))
        delivery.refuses = true
        await model.refreshNow(manual: true)
        XCTAssertTrue(settings.quotaNotificationReceipts.deliveredFingerprints.isEmpty)
        delivery.refuses = false
        await model.refreshNow(manual: true)
        XCTAssertEqual(delivery.shown.count, 1)
    }

    private func makeAlertingModel(
        _ readings: [CodexSnapshot], delivery: LateNoticeDelivery
    ) throws -> (CodexMenuBarModel, CodexAppSettingsStore, UserDefaults, LateNoticeDelivery) {
        let suite = "ModelRecovery.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let settings = CodexAppSettingsStore(defaults: defaults)
        settings.setQuotaNotificationsEnabled(true)
        let model = makeIsolatedModel(
            service: ReadingsInOrder(readings), provider: makeQueuedProvider(), settingsStore: settings,
            notificationDelivery: delivery,
            // The time of the readings. By the real clock their windows end on 15 January 2027.
            clock: CodexMenuBarClock(now: { SyntheticSnapshots.now }, sleep: CodexMenuBarClock.live.sleep))
        return (model, settings, defaults, delivery)
    }

    private static func reading(_ email: String, _ used: Double) -> CodexSnapshot {
        let base = SyntheticSnapshots.snapshot(fiveHourUsed: used)
        return CodexSnapshot(
            capturedAt: base.capturedAt, executablePath: base.executablePath,
            account: CodexAccount(authType: "chatGPT", email: email, planType: "PLUS"), limits: base.limits)
    }

    private static let fast = CodexDeviceAuthPollingConfiguration(
        intervalSeconds: 0.01, timeoutSeconds: 5, requestTimeoutSeconds: 1)

    private func waitUntil(_ condition: @escaping @MainActor () async -> Bool) async throws {
        let end = Date().addingTimeInterval(2)
        while Date() < end {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out")
    }
}

/// Holds the first notice, either before macOS shows it or before the app hears back.
@MainActor private final class LateNoticeDelivery: CodexQuotaNotificationDelivering {
    private(set) var shown: [String: CodexQuotaNotification] = [:]
    private(set) var requestCount = 0
    var refuses = false
    private var holdsAnswer: Bool?
    private var held: CheckedContinuation<Void, Never>?
    private var running = 0
    var isHolding: Bool { held != nil }
    var isIdle: Bool { running == 0 }

    /// Nil holds nothing.
    init(holdsAnswer: Bool?) { self.holdsAnswer = holdsAnswer }

    func release() { held?.resume(); held = nil }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        running += 1
        defer { running -= 1 }
        requestCount += notifications.count
        let hold = holdsAnswer
        holdsAnswer = nil
        if hold == false { await withCheckedContinuation { held = $0 } }
        if refuses == false { for notification in notifications { shown[notification.id] = notification } }
        if hold == true { await withCheckedContinuation { held = $0 } }
        return notifications.map { .init(notification: $0, delivered: refuses == false) }
    }

    nonisolated func remove(_ notification: CodexQuotaNotification) {
        MainActor.assumeIsolated { shown[notification.id] = nil }
    }
    nonisolated func removeAllDelivered() { MainActor.assumeIsolated { shown = [:] } }
}

private actor ReadingsInOrder: CodexServiceClient {
    private var readings: [CodexSnapshot]
    init(_ readings: [CodexSnapshot]) { self.readings = readings }
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        .init(authMode: .chatGPT, snapshot: readings.count > 1 ? readings.removeFirst() : readings[0], errorMessage: nil)
    }
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw SyntheticFailure() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw SyntheticFailure() }
    func signOut() async throws {}
}

private actor RecoveryService: CodexServiceClient {
    enum Answer { case reading(String, Double), offline, noHelper }
    private var answers: [Answer]
    init(_ answers: [Answer]) { self.answers = answers }
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
        switch answer {
        case .noHelper: throw SyntheticFailure()
        case .offline:
            return .init(authMode: .chatGPT, snapshot: nil, errorMessage: "No internet connection.", errorCode: .offline)
        case .reading(let email, let used):
            let now = Date()
            return .init(authMode: .chatGPT, snapshot: CodexSnapshot(
                capturedAt: now, executablePath: "/synthetic/codex",
                account: CodexAccount(authType: "chatGPT", email: email, planType: "PLUS"),
                limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex,
                    primary: CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 300, resetsAt: now.addingTimeInterval(7_200)),
                    secondary: nil)]), errorMessage: nil)
        }
    }
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        .init(flowID: "flow", verificationURL: URL(string: "https://auth.openai.com/codex/device")!, userCode: "CODE-1")
    }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { .init(status: .signedIn) }
    func cancelChatGPTSignIn(flowID: String) async throws {}
    func signOut() async throws {}
}

private final class RecordingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [TimeInterval] = []
    var sleeps: [TimeInterval] { lock.withLock { asked.map { $0.rounded() } } }
    private let start = Date()
    var clock: CodexMenuBarClock {
        CodexMenuBarClock(now: { [start] in start }, sleep: { [self] seconds in
            lock.withLock { asked.append(seconds) }
            try await Task.sleep(for: .seconds(60))
        })
    }
}
