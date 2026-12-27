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

    // MARK: Notices that arrive late

    private let pressureID = CodexiOSQuotaNotificationIdentifier.identifier(for: .fiveHourPressure)
    private let reminderID = CodexiOSQuotaNotificationIdentifier.identifier(for: .fiveHourResetSoon)

    /// The notification centre gets a request only after the person has done something that makes it obsolete.
    func testARequestThatReachesTheCentreTooLateIsTakenBack() async throws {
        enum Step: CaseIterable { case kindOff, allOff, discreet, reset, preview, signOut }
        for holdsReminder in [false, true] {
            for step in Step.allCases {
                let name = "\(step), \(holdsReminder ? "reminder" : "notice")"
                let center = LateNotificationCenter { ($0.fireDate != nil) == holdsReminder }
                let defaults = makeDefaults()
                defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
                let model = makeModel(
                    service: ScriptedService([.loaded(reading(at: start, used: 92))]), defaults: defaults, center: center
                )
                let check = Task { await model.refresh() }
                try await waitUntil { center.isHolding }

                var change: Task<Void, Never>?
                switch step {
                case .kindOff: model.setQuotaNotification(holdsReminder ? .fiveHourResetSoon : .fiveHourPressure, enabled: false)
                case .allOff: await model.setQuotaNotificationsEnabled(false)
                case .discreet: change = Task { await model.discreetExternalSummaryDidChange(true) }
                case .reset: await model.resetApp()
                case .preview: model.enablePreviewMode()
                case .signOut: await model.signOut()
                }
                try await Task.sleep(for: .milliseconds(20))
                center.release()
                await check.value
                await change?.value
                try await waitUntil { center.isIdle }
                try await Task.sleep(for: .milliseconds(20))

                let shown = center.delivered.merging(center.pending) { first, _ in first }
                let recorded = Set((defaults.dictionary(forKey: CodexiOSSettingsKeys.quotaNotificationFingerprints) ?? [:]).keys)
                switch step {
                case .kindOff:
                    XCTAssertEqual(Array(shown.keys), [holdsReminder ? pressureID : reminderID], name)
                    XCTAssertEqual(recorded, ["account", holdsReminder ? "fiveHourPressure" : "fiveHourResetSoon"], name)
                case .discreet:
                    XCTAssertFalse(shown.isEmpty, name)
                    XCTAssertFalse(shown.values.contains { $0.body.contains("92%") }, name)
                case .allOff, .reset, .preview, .signOut:
                    XCTAssertTrue(shown.isEmpty, name)
                    XCTAssertTrue(recorded.isEmpty, name)
                }
            }
        }
    }

    /// The reminder was planned earlier, and its window is now inside the last minutes before the reset.
    func testDiscreetTextDuringANoticeStillAnnouncesTheResetThatIsNear() async throws {
        let center = LateNotificationCenter { $0.fireDate == nil }
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        let reset = start.addingTimeInterval(2 * 3_600)
        let scheduler = CodexiOSQuotaNotificationScheduler(center: center, defaults: defaults)
        await scheduler.update(snapshot: reading(at: start, used: 80), insights: nil, now: start)
        XCTAssertNotNil(center.pending[reminderID])

        // The weekly allowance is used up as well, so this check has a notice to hand over.
        let near = reset.addingTimeInterval(-600)
        let snapshot = CodexSnapshot(
            capturedAt: near, executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: "plus"),
            limits: [CodexLimit(
                id: "codex", rawLimitName: "Codex", bucket: .codex,
                primary: CodexQuotaWindow(usedPercent: 80, windowDurationMinutes: 300, resetsAt: reset),
                secondary: CodexQuotaWindow(usedPercent: 100, windowDurationMinutes: 10_080, resetsAt: start.addingTimeInterval(4 * 86_400))
            )]
        )
        let check = Task { await scheduler.update(snapshot: snapshot, insights: nil, now: near) }
        try await waitUntil { center.isHolding }
        CodexDiscreetPreference.set(true, in: defaults)
        let change = Task {
            await scheduler.discreetPreferenceChanged(discreet: true, snapshot: snapshot, insights: nil, now: near)
        }
        try await Task.sleep(for: .milliseconds(20))
        center.release()
        await check.value
        await change.value

        XCTAssertNil(center.pending[reminderID])
        XCTAssertEqual(center.delivered[reminderID]?.title, "Codexex: 5-hour reset ahead")
    }

    func testALateRequestOfThePreviousAccountDoesNotReplaceTheNewOne() async throws {
        for holdsReminder in [false, true] {
            let center = LateNotificationCenter { ($0.fireDate != nil) == holdsReminder }
            let defaults = makeDefaults()
            defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
            let signIn = SignInFlag()
            let first = makeModel(
                service: ScriptedService(
                    [.loaded(reading(email: "first@example.invalid", at: start, used: 92))], signIn: signIn
                ), defaults: defaults, center: center
            )
            let second = reading(email: "second@example.invalid", at: start, used: 95)
            let other = makeModel(service: ScriptedService([.loaded(second)]), defaults: defaults, center: center)

            let firstCheck = Task { await first.refresh() }
            try await waitUntil { center.isHolding }
            signIn.isCurrent = false
            let secondCheck = Task { await other.refresh() }
            try await waitUntil { other.isSignedIn }
            try await Task.sleep(for: .milliseconds(20))
            center.release()
            await firstCheck.value
            await secondCheck.value

            XCTAssertTrue(center.delivered[pressureID]?.body.contains("95%") == true)
            XCTAssertTrue(center.pending[reminderID]?.body.contains("95%") == true)
            let recorded = defaults.dictionary(forKey: CodexiOSSettingsKeys.quotaNotificationFingerprints)
            XCTAssertEqual(recorded?["account"] as? String, second.accountScope?.rawValue)

            // Each notice still comes once for each window.
            let sent = center.accepted.filter { $0.fireDate == nil }.count
            let relaunched = makeModel(service: ScriptedService([.loaded(second)]), defaults: defaults, center: center)
            await relaunched.refresh()
            XCTAssertEqual(center.accepted.filter { $0.fireDate == nil }.count, sent)
        }
    }

    func testARefusedReplacementLeavesNoReminderForAnotherTime() async {
        let center = LateNotificationCenter { _ in false }
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled)
        func check(at time: TimeInterval, resetDelay: TimeInterval) async {
            let window = CodexQuotaWindow(
                usedPercent: 80, windowDurationMinutes: 300, resetsAt: start.addingTimeInterval(2 * 3_600 + resetDelay)
            )
            let snapshot = CodexSnapshot(
                capturedAt: start.addingTimeInterval(time), executablePath: "Codexex iOS Tests",
                account: CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: "plus"),
                limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex, primary: window, secondary: nil)]
            )
            await makeModel(service: ScriptedService([.loaded(snapshot)]), defaults: defaults, center: center).refresh()
        }
        await check(at: 0, resetDelay: 0)
        let planned = center.pending[reminderID]
        XCTAssertNotNil(planned)

        center.refuses = true
        await check(at: 60, resetDelay: 0)
        XCTAssertEqual(center.pending[reminderID], planned, "The reminder for this very reset is still right.")
        await check(at: 120, resetDelay: 3_600)
        XCTAssertNil(center.pending[reminderID], "It would name a reset that has moved.")

        center.refuses = false
        await check(at: 180, resetDelay: 3_600)
        XCTAssertEqual(center.pending[reminderID]?.fireDate, planned?.fireDate?.addingTimeInterval(3_600))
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
        center: (any CodexiOSNotificationCenter)? = nil,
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

/// Holds the first matching request before it takes effect, as when the system answers late.
@MainActor private final class LateNotificationCenter: CodexiOSNotificationCenter {
    private(set) var pending: [String: CodexiOSNotificationRequest] = [:]
    private(set) var delivered: [String: CodexiOSNotificationRequest] = [:]
    private(set) var accepted: [CodexiOSNotificationRequest] = []
    var refuses = false
    private let holds: (CodexiOSNotificationRequest) -> Bool
    private var held: CheckedContinuation<Void, Never>?
    private var hasHeld = false
    private var running = 0
    var isHolding: Bool { held != nil }
    var isIdle: Bool { running == 0 }

    init(holds: @escaping (CodexiOSNotificationRequest) -> Bool) { self.holds = holds }

    func release() { held?.resume(); held = nil }
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState { .authorized }
    func add(_ request: CodexiOSNotificationRequest) async -> Bool {
        running += 1
        defer { running -= 1 }
        if hasHeld == false, holds(request) {
            hasHeld = true
            await withCheckedContinuation { held = $0 }
        }
        if refuses { return false }
        accepted.append(request)
        if request.fireDate == nil {
            pending[request.identifier] = nil
            delivered[request.identifier] = request
        } else {
            pending[request.identifier] = request
        }
        return true
    }
    func removePending(identifiers: [String]) { identifiers.forEach { pending[$0] = nil } }
    func removeDelivered(identifiers: [String]) { identifiers.forEach { delivered[$0] = nil } }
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
