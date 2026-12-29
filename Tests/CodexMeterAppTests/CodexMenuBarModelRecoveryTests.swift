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
            makeIsolatedModel(service: service, provider: QueuedLocalUsageProvider(), suite: suite,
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
            provider: QueuedLocalUsageProvider(), suite: suite, settingsStore: settings)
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
        let model = makeIsolatedModel(service: service, provider: QueuedLocalUsageProvider(), suite: suite,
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
        let provider = QueuedLocalUsageProvider()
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

    /// The browser did not open, nobody polls, and the code has long run out.
    func testADeadCodeDoesNotStopAutomaticChecks() async throws {
        let service = RecoveryService([.reading("a@example.invalid", 40)])
        let model = makeIsolatedModel(
            service: service, provider: QueuedLocalUsageProvider(),
            deviceAuthPollingConfiguration: .init(intervalSeconds: 1, timeoutSeconds: 0.05, requestTimeoutSeconds: 1),
            openURL: { _ in false })
        model.enablePreviewMode()
        model.startChatGPTSignIn()
        try await waitUntil { model.authDeviceCode != nil && model.lastError != nil }
        try await Task.sleep(for: .milliseconds(200))
        await model.refreshNow()
        XCTAssertNotNil(model.snapshot, "No automatic check until the person cancels the dead code.")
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
