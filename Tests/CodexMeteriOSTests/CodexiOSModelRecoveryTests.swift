import XCTest
import CodexMeterCore
@testable import Codexex

/// How the iPhone model gets back to a true state after a failure. Synthetic accounts only.
@MainActor
final class CodexiOSModelRecoveryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    private let resetIdentifier = CodexiOSQuotaNotificationIdentifier.identifier(for: .fiveHourResetSoon)

    /// The switch is turned off at an offline launch; the reminder of the earlier run is still pending.
    func testTurningTheResetReminderOffReachesOneThatAnEarlierRunPlanned() async throws {
        let (model, center, _) = try await offlineLaunchWithAPendingReminder()
        model.setQuotaNotification(.fiveHourResetSoon, enabled: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(center.pending[resetIdentifier], "The reminder still fires although its switch is off.")
    }

    /// The same gap for the discreet preference; the pending text names a figure.
    func testDiscreetReachesAReminderThatAnEarlierRunPlanned() async throws {
        let (model, center, _) = try await offlineLaunchWithAPendingReminder()
        XCTAssertTrue(center.pending[resetIdentifier]?.body.contains("80%") == true)
        await model.discreetExternalSummaryDidChange(true)
        XCTAssertFalse(center.pending[resetIdentifier]?.body.contains("80%") == true, "The figure still reaches the Lock Screen.")
    }

    /// The switch is turned off while a check is handing over its notices.
    func testTurningTheResetReminderOffDuringACheckIsKept() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        let center = HeldNotificationCenter()
        let model = makeModel(ScriptedService([.loaded(reading(used: 92))]), defaults, center: center)
        let check = Task { await model.refresh() }
        await waitUntil(state: { "refreshing: \(model.isRefreshing), account: \(model.liveAccountState)" }) { center.isHolding }
        model.setQuotaNotification(.fiveHourResetSoon, enabled: false)
        try await Task.sleep(for: .milliseconds(100))
        center.release()
        await check.value
        XCTAssertFalse(center.pending.contains(resetIdentifier))
    }

    /// OpenAI answers 429 without a Retry-After.
    func testARateLimitWithoutAWaitingTimeIsNotAskedAgainEarly() async throws {
        CodexiOSURLProtocolStub.handler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: [:])!, Data())
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CodexiOSURLProtocolStub.self]
        let backend = InMemorySecureDataStore()
        try CodexiOSTokenStore(backend: backend).save(CodexiOSTokens(
            idToken: "header.payload.signature", accessToken: "synthetic", refreshToken: "synthetic",
            createdAt: start, expiresAt: start.addingTimeInterval(3_600)))
        let service = CodexiOSService(
            session: URLSession(configuration: configuration), keychain: CodexiOSTokenStore(backend: backend),
            pendingStore: CodexiOSPendingAuthStore(backend: backend),
            credentialCoordinator: CodexiOSCredentialCoordinator(),
            expiryMarker: CodexiOSSignInExpiryMarker(suiteName: "ModelRecovery.\(UUID().uuidString)"))
        let clock = SteppedTestClock(start)
        let model = makeModel(service, makeDefaults(), clock: clock)
        await model.refresh()
        XCTAssertEqual(model.errorMessage, "OpenAI is rate-limiting requests. Try again soon.")
        clock.date += 61
        XCTAssertFalse(model.isRefreshDue(interval: 300), "Asks again after one minute instead of the chosen five.")
        clock.date += 240
        XCTAssertTrue(model.isRefreshDue(interval: 300))
    }

    /// A waiting time stored while the clock was two hours ahead.
    func testAWaitingTimeFromAClockThatWasAheadEnds() async throws {
        let clock = SteppedTestClock(start.addingTimeInterval(7_200))
        let defaults = makeDefaults()
        let limited = CodexiOSSnapshotOutcome.unavailable(
            message: "Rate limited.", hasStoredCredentials: true,
            retry: .init(retryAfter: clock.date.addingTimeInterval(60), isTransient: true))
        let service = ScriptedService([limited, .loaded(reading(used: 20))])
        let model = makeModel(service, defaults, clock: clock)
        await model.refresh()
        clock.date = start
        let relaunched = makeModel(service, defaults, clock: clock)
        XCTAssertFalse(relaunched.isRetryCoolingDown, "Refresh stays disabled for two hours, also after a new start.")
        await model.refreshDueSources()
        XCTAssertTrue(model.isSignedIn)
    }

    /// Launched while the server's waiting time runs, with the one-hour interval and a recent stored reading.
    func testTheCheckFollowsWhenAWaitingTimeAtLaunchEnds() async throws {
        let clock = SteppedTestClock(start)
        let defaults = makeDefaults()
        defaults.set(3_600, forKey: CodexiOSSettingsKeys.refreshIntervalSeconds)
        let history = makeHistory()
        let stored = reading(used: 20, at: start.addingTimeInterval(-120))
        _ = await history.append(snapshot: stored)
        let limited = CodexiOSSnapshotOutcome.unavailable(
            message: "Rate limited.", hasStoredCredentials: true,
            retry: .init(retryAfter: start.addingTimeInterval(300), isTransient: true))
        await makeModel(ScriptedService([limited]), defaults, clock: clock).refresh()

        let service = ScriptedService([.loaded(reading(used: 21))], account: stored.account)
        let model = makeModel(service, defaults, history: history, clock: clock)
        await model.start()
        XCTAssertEqual(model.liveAccountState, .unavailable)
        clock.date += 301
        await model.refreshDueSources()
        let checks = await service.checks
        XCTAssertEqual(checks, 1, "The wait is over, but no check follows for most of an hour.")
    }

    /// A cancelled wake held the check while the app started, and automatic checks are off.
    func testACancelledWakeDoesNotLeaveTheStartedAppOnTheLoadingScreen() async throws {
        let service = HangingService()
        let model = makeModel(service, makeDefaults())
        let wake = Task { await model.refreshLiveActivityInBackground(refreshAPIWidgets: false) }
        guard await waitUntil(
            state: { "refreshing: \(model.isRefreshing), account: \(model.liveAccountState)" }, { await service.checks > 0 }
        ) else { return wake.cancel() }
        await model.start()
        XCTAssertTrue(model.hasFinishedStart)
        wake.cancel()
        _ = await wake.value
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotEqual(model.liveAccountState, .checking, "Every control for the account is hidden in this state.")
    }

    /// The API key was locked when the app started.
    func testAKeyThatWasLockedAtLaunchIsReadOnceTheDeviceIsUnlocked() async throws {
        let isLocked = LockedCounter()
        let requests = LockedCounter()
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
            requests.increment(); throw OpenAIAPIError.unavailable
        }), load: {
            if isLocked.value == 0 { throw OpenAIAPICredentialStore.CredentialError.locked }
            return .init(key: "sk-test-fixture", kind: .regular)
        }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        let clock = SteppedTestClock(start)
        let model = makeModel(ScriptedService([.loaded(reading(used: 20)), .loaded(reading(used: 21))]), makeDefaults(), api: api, clock: clock)
        await model.start()
        XCTAssertEqual(requests.value, 0)
        isLocked.increment() // unlocked
        clock.date += 400
        await model.refreshDueSources()
        await api.waitForPendingRequest()
        XCTAssertEqual(requests.value, 1, "The saved key is never read again without a check by hand.")
    }

    // MARK: Helpers

    private func offlineLaunchWithAPendingReminder() async throws -> (CodexiOSModel, RecordingNotificationCenter, UserDefaults) {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        let center = RecordingNotificationCenter()
        let history = makeHistory()
        let checked = reading(used: 80)
        await makeModel(ScriptedService([.loaded(checked)]), defaults, center: center, history: history).refresh()
        XCTAssertNotNil(center.pending[resetIdentifier])
        let model = makeModel(ScriptedService([], account: checked.account), defaults, center: center, history: history)
        await model.start()
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertNotNil(center.pending[resetIdentifier])
        return (model, center, defaults)
    }

    private func makeModel(
        _ service: any CodexiOSServiceProtocol, _ defaults: UserDefaults,
        center: any CodexiOSNotificationCenter = RecordingNotificationCenter(), history: CodexUsageHistoryStore? = nil,
        api: OpenAIMonitorModel? = nil, clock: SteppedTestClock? = nil
    ) -> CodexiOSModel {
        CodexiOSModel.forTests(
            service: service, defaults: defaults, historyStore: history ?? makeHistory(),
            liveActivityManager: IdleActivity(), backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: IdlePush(), widgetPublisher: IdleWidgets(), notificationCenter: center,
            apiMonitor: api ?? OpenAIMonitorModel(
                load: { nil }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in }),
            openURLAction: { _ in true }, copyTextAction: { _ in }, now: { clock?.date ?? Date() })
    }
    private func makeHistory() -> CodexUsageHistoryStore {
        CodexUsageHistoryStore(fileURL: URL.temporaryDirectory.appendingPathComponent("recovery-\(UUID().uuidString).json"))
    }
    private func makeDefaults() -> UserDefaults { UserDefaults(suiteName: "ModelRecovery.\(UUID().uuidString)")! }
    private func reading(used: Double, at date: Date? = nil) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: date ?? start, executablePath: "Codexex iOS",
            account: CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: "plus"),
            limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex,
                primary: CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 300, resetsAt: start.addingTimeInterval(7_200)),
                secondary: CodexQuotaWindow(usedPercent: 10, windowDurationMinutes: 10_080, resetsAt: start.addingTimeInterval(345_600)))])
    }
}

private actor ScriptedService: CodexiOSServiceProtocol {
    private var outcomes: [CodexiOSSnapshotOutcome]
    private let account: CodexAccount?
    private(set) var checks = 0
    init(_ outcomes: [CodexiOSSnapshotOutcome], account: CodexAccount? = nil) { self.outcomes = outcomes; self.account = account }
    func savedAccount() async -> CodexAccount? { account }
    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome {
        checks += 1
        return outcomes.isEmpty
            ? .unavailable(message: "No internet connection.", hasStoredCredentials: true, retry: .immediate) : outcomes.removeFirst()
    }
    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart? { nil }
    func beginSignIn() async throws -> CodexiOSDeviceAuthStart { throw CodexiOSError.notSignedIn }
    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult { .pending("Waiting.") }
    func cancelSignIn() async throws {}
    func signOut() async throws {}
}

private actor HangingService: CodexiOSServiceProtocol {
    private(set) var checks = 0
    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome {
        checks += 1
        try await Task.sleep(for: .seconds(30))
        return .superseded
    }
    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart? { nil }
    func beginSignIn() async throws -> CodexiOSDeviceAuthStart { throw CodexiOSError.notSignedIn }
    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult { .pending("Waiting.") }
    func cancelSignIn() async throws {}
    func signOut() async throws {}
}

/// Holds the first notice until the test lets it through.
@MainActor private final class HeldNotificationCenter: CodexiOSNotificationCenter {
    private(set) var pending: Set<String> = []
    private var held: CheckedContinuation<Void, Never>?
    private var hasHeld = false
    var isHolding: Bool { held != nil }
    /// A notice that comes only after this is not held.
    func release() { hasHeld = true; held?.resume(); held = nil }
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState { .authorized }
    func add(_ request: CodexiOSNotificationRequest) async -> Bool {
        if hasHeld == false, request.fireDate == nil {
            hasHeld = true
            await withCheckedContinuation { held = $0 }
        }
        if request.fireDate != nil { pending.insert(request.identifier) }
        return true
    }
    func removePending(identifiers: [String]) { pending.subtract(identifiers) }
    func removeDelivered(identifiers: [String]) {}
}

private struct IdleActivity: CodexiOSLiveActivityManaging {
    private let state = CodexiOSLiveActivityRuntimeState(isAvailable: true, activityID: nil)
    func recover() async -> CodexiOSLiveActivityRuntimeState { state }
    func start(snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval) async throws -> CodexiOSLiveActivityRuntimeState { state }
    func update(snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval) async -> CodexiOSLiveActivityRuntimeState { state }
    func markStale(snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval) async -> CodexiOSLiveActivityRuntimeState { state }
    func redraw(showUsedQuota: Bool, failedCheckStartedAt: Date?) async -> CodexiOSLiveActivityRuntimeState { state }
    func stop() async -> CodexiOSLiveActivityRuntimeState { state }
}
@MainActor private final class IdleWidgets: CodexiOSWidgetPublishing {
    func publish(_ value: MonitoringWidgetSnapshot) {}
    func clear() {}
    func hasInstalledWidgets() async -> Bool { true }
}
@MainActor private final class IdlePush: CodexiOSPushRegistering {
    func enable() async {}
    func disable() async {}
    func didRegister(deviceToken: Data) async {}
}
