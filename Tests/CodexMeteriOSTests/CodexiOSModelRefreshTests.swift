import XCTest
import CodexMeterCore
@testable import Codexex

/// When the model asks a source, when it leaves one alone, and whose reading it passes on.
@MainActor
final class CodexiOSModelRefreshTests: XCTestCase {
    private var root = URL.temporaryDirectory
    private let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))

    override func setUp() async throws {
        root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: One account after another

    func testAnotherAccountTakesOverHistoryRemindersWidgetAndLiveActivity() async throws {
        let first = reading(email: "first@example.invalid", at: start.addingTimeInterval(-60), used: 92)
        let second = reading(email: "second@example.invalid", at: start, used: 20)
        let service = ScriptedService([.loaded(first), .loaded(second)])
        let widgets = WidgetStoreStandIn()
        let activity = RecordingLiveActivity()
        let center = RecordingNotificationCenter()
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        let history = makeHistory()
        let model = makeModel(
            service: service, defaults: defaults, history: history,
            widgets: widgets, activity: activity, center: center
        )

        await model.refresh()
        XCTAssertEqual(model.usageHistory.compactMap { $0.weekly?.usedPercent }, [92])
        XCTAssertEqual(widgets.last?.weeklyPercentLeft, 8)
        XCTAssertEqual(center.pending.count, 1)
        XCTAssertFalse(center.delivered.isEmpty)

        await model.refresh()
        XCTAssertEqual(model.activeAccountScope, second.accountScope)
        XCTAssertEqual(model.usageHistory.compactMap { $0.weekly?.usedPercent }, [20])
        XCTAssertEqual(widgets.last?.weeklyPercentLeft, 80)
        XCTAssertEqual(widgets.last?.quotaUpdatedAt, second.capturedAt)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(center.delivered.isEmpty)
        let shown = await activity.shown
        XCTAssertEqual(shown.map(\.accountScope), [first.accountScope, second.accountScope])
        let kept = await history.load(scope: first.accountScope)
        XCTAssertEqual(kept.count, 1, "The first account's readings stay on disk under their own mark.")
    }

    func testABackgroundCheckPublishesNothingAfterTheSignInIsGone() async {
        let signIn = SignInFlag()
        let service = ScriptedService([.loaded(reading(at: start, used: 92))], signIn: signIn)
        let widgets = WidgetStoreStandIn()
        let center = RecordingNotificationCenter()
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        let model = makeModel(service: service, defaults: defaults, widgets: widgets, center: center)
        await model.refresh()
        XCTAssertEqual(widgets.last?.weeklyPercentLeft, 8)

        // The open app's own model signs out.
        signIn.isCurrent = false
        widgets.clear()
        center.removePending(identifiers: CodexiOSQuotaNotificationIdentifier.all)
        model.refreshIntervalDidChange()
        await model.setQuotaNotificationsEnabled(true)

        XCTAssertNil(widgets.last?.weeklyPercentLeft)
        XCTAssertTrue(center.pending.isEmpty)
    }

    // MARK: Stored readings

    func testLeavingSampleDataOfflineShowsTheStoredReadingsOfTheSavedAccount() async throws {
        let stored = reading(at: start.addingTimeInterval(-3_600), used: 34)
        let history = makeHistory()
        _ = await history.append(snapshot: stored)
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        let service = ScriptedService([.offline], savedAccount: stored.account)
        let model = makeModel(service: service, defaults: defaults, history: history)
        await model.start()

        model.disablePreviewMode()
        try await waitUntil { model.liveAccountState == .unavailable }

        XCTAssertEqual(model.activeAccountScope, stored.accountScope)
        XCTAssertEqual(model.usageHistory.compactMap { $0.weekly?.usedPercent }, [34])
        XCTAssertEqual(model.lastUpdatedAt, stored.capturedAt)
    }

    func testLaunchWithoutAnAccountRemovesExpiredReadingsAndCountsUnassignedOnes() async throws {
        let file = root.appendingPathComponent("usage-history.json")
        let window = CodexUsageHistoryWindow(usedPercent: 40, windowDurationMinutes: 10_080, resetsAt: nil)
        let samples = [-100, -1].map { days in
            CodexUsageHistorySample(capturedAt: start.addingTimeInterval(Double(days) * 86_400), fiveHour: nil, weekly: window)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(samples).write(to: file)
        let model = makeModel(service: ScriptedService([.signedOut]), history: CodexUsageHistoryStore(fileURL: file))

        await model.start()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let left = try decoder.decode([CodexUsageHistorySample].self, from: Data(contentsOf: file))
        XCTAssertEqual(left.map(\.capturedAt), [samples[1].capturedAt])
        XCTAssertEqual(model.unassignedHistoryCount, 1)
        XCTAssertTrue(model.usageHistory.isEmpty)

        await model.resetApp()
        XCTAssertEqual(model.unassignedHistoryCount, 0)
    }

    // MARK: Waiting and trying again

    func testAWaitingTimeIsKeptByEveryModelUntilANewSignIn() async {
        let defaults = makeDefaults()
        let deadline = start.addingTimeInterval(600)
        let limited = CodexiOSSnapshotOutcome.unavailable(
            message: "Rate limited.", hasStoredCredentials: true,
            retry: .init(retryAfter: deadline, isTransient: true)
        )
        let openAppService = ScriptedService([.loaded(reading(at: start, used: 20))])
        let openApp = makeModel(service: openAppService, defaults: defaults)
        await openApp.refresh()
        let wake = makeModel(service: ScriptedService([limited]), defaults: defaults)
        await wake.refresh()

        await openApp.refresh()
        var checks = await openAppService.checks
        XCTAssertEqual(checks, 1, "The open app keeps to the time that the wake was told to wait.")
        XCTAssertTrue(openApp.isRetryCoolingDown)

        let launchService = ScriptedService([])
        let launched = makeModel(service: launchService, defaults: defaults)
        XCTAssertTrue(launched.isRetryCoolingDown)
        await launched.start()
        checks = await launchService.checks
        XCTAssertEqual(checks, 0)
        XCTAssertEqual(launched.liveAccountState, .unavailable, "Not left on the loading screen.")

        await launched.beginSignIn()
        XCTAssertFalse(makeModel(service: ScriptedService([]), defaults: defaults).isRetryCoolingDown)
    }

    func testEachSourceIsDueByItsOwnLastTry() async {
        let clock = SteppedTestClock(start)
        let interval: TimeInterval = 3_600
        let requests = LockedCounter()
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
            requests.increment()
            throw OpenAIAPIError.unauthorized
        }), load: { .init(key: "sk-test-refused", kind: .regular) }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in }, clock: { MainActor.assumeIsolated { clock.date } })
        let service = ScriptedService([.loaded(reading(at: start, used: 20)), .offline, .offline, .loaded(reading(at: start, used: 21))])
        let defaults = makeDefaults()
        defaults.set(Int(interval), forKey: CodexiOSSettingsKeys.refreshIntervalSeconds)
        let model = makeModel(service: service, defaults: defaults, api: api, clock: clock)
        await model.refresh()
        await api.waitForPendingRequest()
        XCTAssertNotNil(api.error)

        // A refused key does not make either source due at each return.
        clock.date += 120
        await model.refreshDueSources()
        var checks = await service.checks
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(requests.value, 1)

        // A check that failed for want of a connection is repeated after one minute, then after two.
        await model.refresh()
        for (wait, expected) in [(59.0, 2), (1, 3), (119, 3), (1, 4), (3_599, 4), (1, 5)] {
            clock.date += wait
            await model.refreshDueSources()
            checks = await service.checks
            XCTAssertEqual(checks, expected)
        }
    }

    func testOnlyAPIChecksThatRanMakeTheNextOneWaitLonger() async throws {
        let clock = SteppedTestClock(start)
        let requests = LockedCounter()
        let answer = APIAnswer()
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { request in
            requests.increment()
            guard let status = await answer.next() else { throw URLError(.notConnectedToInternet) }
            return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }), load: { .init(key: "sk-test-unreachable", kind: .regular) }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in }, clock: { MainActor.assumeIsolated { clock.date } })
        // The subscription check is told to wait for a day, so its own schedule stays out of the way.
        let service = ScriptedService([.unavailable(
            message: "Wait.", hasStoredCredentials: true,
            retry: .init(retryAfter: start.addingTimeInterval(86_400), isTransient: true)
        )])
        let model = makeModel(service: service, api: api, clock: clock)
        /// The seconds after the last try at which the API is asked again by itself.
        func wait(upTo limit: TimeInterval = 300) -> TimeInterval? {
            let last = api.lastTriedAt ?? start
            return stride(from: 0, through: limit, by: 1).first {
                model.isRefreshDue(interval: 300, now: last.addingTimeInterval($0))
            }
        }

        await model.refresh()
        await api.waitForPendingRequest()
        XCTAssertEqual(requests.value, 1)
        XCTAssertEqual(wait(), 60)

        // Taps inside the 60-second guard send nothing, so they change nothing.
        for _ in 0..<3 {
            clock.date += 10
            await model.refresh()
        }
        XCTAssertEqual(requests.value, 1)
        XCTAssertNotNil(api.refreshNotice)
        XCTAssertEqual(wait(), 60)

        // Neither does a tap while a check runs. Its own failure counts once.
        clock.date = start.addingTimeInterval(60)
        await answer.hold()
        await model.refreshDueSources()
        try await waitUntil { requests.value == 2 }
        await model.refresh()
        await answer.release()
        await api.waitForPendingRequest()
        XCTAssertEqual(requests.value, 2)
        XCTAssertEqual(wait(), 120)

        // A check from the connection view counts like any other.
        clock.date += 120
        api.refresh(automatic: true)
        await api.waitForPendingRequest()
        XCTAssertEqual(wait(), 240)

        // A cancelled check has no result: the source is due at once, and the row stays as long as it was.
        clock.date += 240
        await answer.hold()
        let wake = Task {
            api.refresh(automatic: true)
            await api.waitForPendingRequest()
        }
        try await waitUntil { requests.value == 4 }
        wake.cancel()
        await answer.release()
        await wake.value
        XCTAssertNil(api.lastTriedAt)
        XCTAssertTrue(model.isRefreshDue(interval: 300, now: clock.date))
        clock.date += 60
        await model.refreshDueSources()
        await api.waitForPendingRequest()
        XCTAssertEqual(wait(), 300)

        // A refusal keeps the chosen interval, and an answer starts a new row.
        for (status, expected) in [(429, 300.0), (nil, 60), (200, 300), (503, 60)] as [(Int?, TimeInterval)] {
            await answer.set(status)
            clock.date += 300
            await model.refreshDueSources()
            await api.waitForPendingRequest()
            XCTAssertEqual(wait(), expected, "status \(status ?? 0)")
        }
        let checks = await service.checks
        XCTAssertEqual(checks, 1, "The subscription keeps its own waiting time.")
    }

    func testAKeyThatCannotBeReadKeepsTheChosenIntervalAfterAnUnreachableCheck() async {
        let clock = SteppedTestClock(start)
        let keychain = KeyRead()
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in throw URLError(.notConnectedToInternet) }),
            load: { try keychain.read() }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in }, clock: { MainActor.assumeIsolated { clock.date } })
        let service = ScriptedService([.unavailable(
            message: "Wait.", hasStoredCredentials: true,
            retry: .init(retryAfter: start.addingTimeInterval(86_400), isTransient: true)
        )])
        let model = makeModel(service: service, api: api, clock: clock)
        await model.refresh()
        await api.waitForPendingRequest()
        XCTAssertEqual(api.unreachableChecks, 1)

        clock.date += 60
        keychain.fails = true
        await model.refreshDueSources()
        XCTAssertEqual(api.lastTriedAt, clock.date)
        XCTAssertFalse(model.isRefreshDue(interval: 300, now: clock.date.addingTimeInterval(299)))
        XCTAssertTrue(model.isRefreshDue(interval: 300, now: clock.date.addingTimeInterval(300)))
    }

    func testLeavingSampleDataDuringACheckAsksAgainOnceThatCheckHasEnded() async throws {
        let gate = SnapshotFetchGate()
        let answer = reading(at: start, used: 20)
        let service = StubCodexiOSService(outcomeHandler: { await gate.wait() })
        let model = makeModel(service: service)
        let running = Task { await model.refresh() }
        try await waitUntil { model.isRefreshing }
        while await service.fetchCallCount() == 0 { try await Task.sleep(for: .milliseconds(5)) }

        model.enablePreviewMode()
        model.disablePreviewMode()
        try await waitUntil { model.isLiveActivityTransitioning == false }
        XCTAssertTrue(model.isCheckingSavedAccount)
        await gate.release(snapshot: answer)
        await running.value
        await gate.release(snapshot: answer)

        try await waitUntil { model.isSignedIn }
        XCTAssertEqual(model.snapshot, answer)
    }

    func testASupersededLaunchCheckIsRepeatedOnceAndThenOffersAnotherTry() async {
        let answered = makeModel(service: ScriptedService([.superseded, .loaded(reading(at: start, used: 20))]))
        await answered.start()
        XCTAssertTrue(answered.isSignedIn)

        let service = ScriptedService([.superseded, .superseded, .superseded])
        let model = makeModel(service: service)
        await model.start()
        let checks = await service.checks
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertTrue(model.canAutoRefresh)
    }

    // MARK: Expiry and reset

    func testASignInThatExpiredInABackgroundWakeIsNamedLaterUntilAReset() async throws {
        let suite = "CodexiOSModelRefreshTests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let backend = InMemorySecureDataStore()
        try CodexiOSTokenStore(backend: backend).save(CodexiOSTokens(
            idToken: "header.payload.signature", accessToken: "synthetic", refreshToken: "",
            createdAt: start, expiresAt: start
        ))
        // Without a refresh token the service ends the sign-in before it sends anything.
        func makeService() -> CodexiOSService {
            CodexiOSService(
                keychain: CodexiOSTokenStore(backend: backend),
                pendingStore: CodexiOSPendingAuthStore(backend: backend),
                credentialCoordinator: CodexiOSCredentialCoordinator(),
                expiryMarker: CodexiOSSignInExpiryMarker(suiteName: suite)
            )
        }
        _ = await makeModel(service: makeService()).refreshLiveActivityInBackground()

        let opened = makeModel(service: makeService())
        await opened.refresh()
        XCTAssertEqual(opened.liveAccountState, .authExpired)
        XCTAssertEqual(opened.statusMessage, "Sign-in expired. Sign in again.")

        let push = PushStandIn()
        let reset = makeModel(service: makeService(), push: push)
        await reset.resetApp()
        XCTAssertEqual(push.clearCount, 1)
        let afterReset = makeModel(service: makeService())
        await afterReset.refresh()
        XCTAssertEqual(afterReset.liveAccountState, .signedOut)
    }

    // MARK: Helpers

    private func makeModel(
        service: any CodexiOSServiceProtocol,
        defaults: UserDefaults? = nil,
        history: CodexUsageHistoryStore? = nil,
        widgets: WidgetStoreStandIn? = nil,
        activity: any CodexiOSLiveActivityManaging = RecordingLiveActivity(),
        center: RecordingNotificationCenter? = nil,
        push: PushStandIn? = nil,
        api: OpenAIMonitorModel? = nil,
        clock: SteppedTestClock? = nil
    ) -> CodexiOSModel {
        CodexiOSModel.forTests(
            service: service,
            defaults: defaults ?? makeDefaults(),
            historyStore: history ?? makeHistory(),
            liveActivityManager: activity,
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: push ?? PushStandIn(),
            widgetPublisher: widgets ?? WidgetStoreStandIn(),
            notificationCenter: center ?? RecordingNotificationCenter(),
            apiMonitor: api ?? OpenAIMonitorModel(
                load: { nil }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in }
            ),
            openURLAction: { _ in true },
            copyTextAction: { _ in },
            now: { clock?.date ?? Date() }
        )
    }

    private func makeHistory() -> CodexUsageHistoryStore {
        CodexUsageHistoryStore(fileURL: root.appendingPathComponent("\(UUID().uuidString).json"))
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "CodexiOSModelRefreshTests.\(UUID().uuidString)")!
    }

    private func reading(
        email: String = "person@example.invalid", at capturedAt: Date, used: Double
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: capturedAt,
            executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "plus"),
            limits: [CodexLimit(
                id: "codex", rawLimitName: "Codex", bucket: .codex,
                primary: CodexQuotaWindow(
                    usedPercent: used, windowDurationMinutes: 300, resetsAt: start.addingTimeInterval(2 * 3_600)
                ),
                secondary: CodexQuotaWindow(
                    usedPercent: used, windowDurationMinutes: 10_080, resetsAt: start.addingTimeInterval(4 * 86_400)
                )
            )]
        )
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while condition() == false, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }
}

@MainActor final class SteppedTestClock {
    var date: Date
    init(_ date: Date) { self.date = date }
}

private final class SignInFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var isCurrent: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private extension CodexiOSSnapshotOutcome {
    static let offline = CodexiOSSnapshotOutcome.unavailable(
        message: "No internet connection.", hasStoredCredentials: true, retry: .immediate
    )
}

/// Answers each check with the next outcome, and with "offline" once there are none left.
private actor ScriptedService: CodexiOSServiceProtocol {
    private var outcomes: [CodexiOSSnapshotOutcome]
    private let account: CodexAccount?
    private let signIn: SignInFlag
    private(set) var checks = 0

    init(_ outcomes: [CodexiOSSnapshotOutcome], savedAccount: CodexAccount? = nil, signIn: SignInFlag = SignInFlag()) {
        self.outcomes = outcomes
        account = savedAccount
        self.signIn = signIn
    }

    func savedAccount() async -> CodexAccount? { account }
    func savedReadingCheck() async -> @Sendable () -> Bool { { [signIn] in signIn.isCurrent } }
    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome {
        checks += 1
        return outcomes.isEmpty ? .offline : outcomes.removeFirst()
    }
    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart? { nil }
    func beginSignIn() async throws -> CodexiOSDeviceAuthStart {
        CodexiOSDeviceAuthStart(flowID: "flow", verificationURL: CodexiOSService.verificationURL, userCode: "CODE-0000")
    }
    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult { .pending("Waiting.") }
    func cancelSignIn() async throws {}
    func signOut() async throws {}
}

private actor RecordingLiveActivity: CodexiOSLiveActivityManaging {
    private(set) var shown: [CodexSnapshot] = []
    private var state = CodexiOSLiveActivityRuntimeState(isAvailable: true, activityID: "running")

    func recover() async -> CodexiOSLiveActivityRuntimeState { state }
    func start(
        snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval
    ) async throws -> CodexiOSLiveActivityRuntimeState { state }
    func update(
        snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState {
        shown.append(snapshot)
        return state
    }
    func markStale(
        snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState { state }
    func redraw(showUsedQuota: Bool, failedCheckStartedAt: Date?) async -> CodexiOSLiveActivityRuntimeState { state }
    func stop() async -> CodexiOSLiveActivityRuntimeState {
        state = CodexiOSLiveActivityRuntimeState(isAvailable: true, activityID: nil)
        return state
    }
}

@MainActor private final class WidgetStoreStandIn: CodexiOSWidgetPublishing {
    private(set) var last: MonitoringWidgetSnapshot?
    func publish(_ value: MonitoringWidgetSnapshot) { last = value }
    func clear() { last = .empty }
    func hasInstalledWidgets() async -> Bool { true }
    func currentSnapshot() -> MonitoringWidgetSnapshot? { last }
}

@MainActor private final class PushStandIn: CodexiOSPushRegistering {
    private(set) var clearCount = 0
    func enable() async {}
    func disable() async {}
    func didRegister(deviceToken: Data) async {}
    func clearLocalRecords() { clearCount += 1 }
}

/// A saved key whose read fails when a test asks for it.
private final class KeyRead: @unchecked Sendable {
    var fails = false
    func read() throws -> OpenAIAPICredential? {
        if fails { throw CocoaError(.fileReadUnknown) }
        return .init(key: "sk-test-unreadable", kind: .regular)
    }
}

/// The status that the API answers with, or nil without a connection. While held, a request waits.
private actor APIAnswer {
    private var status: Int?
    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func set(_ status: Int?) { self.status = status }
    func hold() { isHeld = true }
    func release() {
        isHeld = false
        waiters.forEach { $0.resume() }
        waiters = []
    }
    func next() async -> Int? {
        if isHeld { await withCheckedContinuation { waiters.append($0) } }
        return status
    }
}
