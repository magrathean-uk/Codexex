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

    func testAnotherAccountNeverKeepsTheAllowanceOfThePreviousOne() async {
        // Without a weekly period there is nothing for the activity to show, and without any period nothing for the widget.
        let cases: [(Periods, widget: [Int?], activityStays: Bool)] = [
            (.both, [80, 80], true), (.monthly, [nil, nil], false), (.fiveHour, [nil, 80], false), (.creditsOnly, [nil, nil], false)
        ]
        for (periods, widget, activityStays) in cases {
            let defaults = makeDefaults()
            let widgets = WidgetStoreStandIn()
            let activity = RecordingLiveActivity()
            let first = reading(email: "first@example.invalid", at: start, used: 92)
            // The clock was set back between the two, so the first reading looks like the newer one.
            let second = reading(email: "second@example.invalid", at: start.addingTimeInterval(-60), used: 20, periods: periods)
            let api = MonitoringWidgetAPIReading(remainingUSD: 12.5, observedAt: start)
            // While the key is locked, the model leaves the API reading to the widget.
            func makeLockedMonitor() -> OpenAIMonitorModel {
                OpenAIMonitorModel(
                    load: { throw OpenAIAPICredentialStore.CredentialError.locked }, persist: { _ in }, delete: {},
                    loadConsent: { false }, persistConsent: { _ in }
                )
            }
            let model = makeModel(
                service: ScriptedService([.loaded(first), .loaded(second)]), defaults: defaults, widgets: widgets,
                activity: activity, api: makeLockedMonitor()
            )
            await model.refresh()
            widgets.publish(MonitoringWidgetUpdate(api: .updated(api)))
            XCTAssertEqual(widgets.last?.weeklyPercentLeft, 8)

            await model.refresh()

            XCTAssertEqual([widgets.last?.weeklyPercentLeft, widgets.last?.fiveHourPercentLeft], widget, "\(periods)")
            XCTAssertEqual(widgets.last?.quotaUpdatedAt, widget == [nil, nil] ? nil : second.capturedAt, "\(periods)")
            XCTAssertEqual(model.isLiveActivityRunning, activityStays, "\(periods)")
            let shown = await activity.shown
            XCTAssertEqual(shown.last?.accountScope, activityStays ? second.accountScope : first.accountScope, "\(periods)")

            // A failed check, and then a new launch, still know whose reading is held.
            await model.refresh()
            let relaunched = makeModel(
                service: ScriptedService([], savedAccount: second.account), defaults: defaults, widgets: widgets,
                activity: activity, api: makeLockedMonitor()
            )
            await relaunched.start()
            XCTAssertEqual([widgets.last?.weeklyPercentLeft, widgets.last?.fiveHourPercentLeft], widget, "\(periods)")
            XCTAssertEqual(relaunched.isLiveActivityRunning, activityStays, "\(periods)")
            XCTAssertEqual(widgets.last?.apiRemainingUSD, 12.5, "The API source has its own reading.")
        }
    }

    func testTheSameAccountKeepsItsAllowanceWithoutANewOne() async {
        for periods in [Periods.monthly, .creditsOnly] {
            let defaults = makeDefaults()
            let widgets = WidgetStoreStandIn()
            let activity = RecordingLiveActivity()
            let first = reading(at: start.addingTimeInterval(-60), used: 92)
            await makeModel(service: ScriptedService([.loaded(first)]), defaults: defaults, widgets: widgets, activity: activity).refresh()

            let relaunched = makeModel(
                service: ScriptedService([.loaded(reading(at: start, used: 20, periods: periods))], savedAccount: first.account),
                defaults: defaults, widgets: widgets, activity: activity
            )
            await relaunched.start()
            XCTAssertEqual(widgets.last?.weeklyPercentLeft, 8, "\(periods)")
            XCTAssertTrue(relaunched.isLiveActivityRunning)
            XCTAssertTrue(relaunched.isLiveActivityStale)

            await relaunched.refresh()
            XCTAssertEqual(widgets.last?.quotaUpdatedAt, first.capturedAt, "Offline, the reading keeps its own time.")
            XCTAssertEqual(widgets.last?.quotaStale, true)
            XCTAssertTrue(relaunched.isLiveActivityRunning)
        }
    }

    func testALaunchForAnotherSavedAccountRemovesTheHeldAllowanceBeforeAnyAnswer() async {
        for inBackground in [false, true] {
            let defaults = makeDefaults()
            let widgets = WidgetStoreStandIn()
            let activity = RecordingLiveActivity()
            let first = reading(email: "first@example.invalid", at: start, used: 92)
            await makeModel(service: ScriptedService([.loaded(first)]), defaults: defaults, widgets: widgets, activity: activity).refresh()

            let second = reading(email: "second@example.invalid", at: start, used: 20)
            let model = makeModel(
                service: ScriptedService([], savedAccount: second.account), defaults: defaults, widgets: widgets, activity: activity
            )
            if inBackground {
                _ = await model.refreshLiveActivityInBackground()
            } else {
                await model.start()
                XCTAssertNil(widgets.last?.weeklyPercentLeft)
            }
            XCTAssertFalse(model.isLiveActivityRunning, "in background: \(inBackground)")
        }
    }

    func testALateAnswerForThePreviousAccountChangesNothing() async {
        let signIn = SignInFlag()
        let defaults = makeDefaults()
        let widgets = WidgetStoreStandIn()
        let activity = RecordingLiveActivity()
        let late = makeModel(
            service: ScriptedService([.loaded(reading(email: "first@example.invalid", at: start, used: 92))], signIn: signIn),
            defaults: defaults, widgets: widgets, activity: activity
        )
        await late.refresh()
        let second = reading(email: "second@example.invalid", at: start, used: 20)
        await makeModel(service: ScriptedService([.loaded(second)]), defaults: defaults, widgets: widgets, activity: activity).refresh()

        signIn.isCurrent = false
        late.refreshIntervalDidChange()
        // This check fails, and the sign-in that it was for is gone.
        await late.refresh()
        await late.updateLiveActivityPresentation(showFiveHour: true, showUsedQuota: true)

        XCTAssertTrue(late.isLiveActivityRunning, "It belongs to the second account.")
        XCTAssertEqual(defaults.string(forKey: CodexiOSModel.liveActivityOwnerKey), second.accountScope?.rawValue)
        XCTAssertEqual(widgets.last?.weeklyPercentLeft, 80)
        let shown = await activity.shown
        XCTAssertEqual(shown.last?.accountScope, second.accountScope)
    }

    func testTheOwnerOfTheAllowanceStaysOutOfTheAppGroup() async throws {
        let defaults = makeDefaults()
        let widgets = WidgetStoreStandIn()
        let first = reading(at: start, used: 92)
        let model = makeModel(service: ScriptedService([.loaded(first)]), defaults: defaults, widgets: widgets)
        await model.refresh()

        let mark = try XCTUnwrap(first.accountScope).rawValue
        XCTAssertEqual(defaults.string(forKey: CodexiOSModel.widgetQuotaOwnerKey), mark)
        let shared = String(decoding: try JSONEncoder().encode(XCTUnwrap(widgets.last)), as: UTF8.self)
        XCTAssertFalse(shared.contains(mark))
        XCTAssertFalse(shared.contains("person"))

        await model.signOut()
        XCTAssertNil(defaults.string(forKey: CodexiOSModel.widgetQuotaOwnerKey))
        XCTAssertNil(defaults.string(forKey: CodexiOSModel.liveActivityOwnerKey))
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

    func testOnlyTheAPIIsCheckedWhenQuotaMustWait() async {
        let clock = SteppedTestClock(start)
        let requests = LockedCounter()
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
            requests.increment()
            throw OpenAIAPIError.unauthorized
        }), load: { .init(key: "sk-test-refused", kind: .regular) }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in }, clock: { MainActor.assumeIsolated { clock.date } })
        let service = ScriptedService([.unavailable(
            message: "Wait.", hasStoredCredentials: true,
            retry: .init(retryAfter: start.addingTimeInterval(600), isTransient: true)
        )])
        let model = makeModel(service: service, api: api, clock: clock)
        await model.refresh()
        await api.waitForPendingRequest()
        XCTAssertEqual(requests.value, 1)

        clock.date += 300
        await model.refreshDueSources()
        await api.waitForPendingRequest()
        let checks = await service.checks
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(requests.value, 2)
        XCTAssertTrue(model.isRetryCoolingDown)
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
    func testAutomaticChecksLookForAMissingCredentialAtTheChosenInterval() async {
        let clock = SteppedTestClock(start)
        let interval: TimeInterval = 3_600
        let requests = LockedCounter()
        var reads = 0
        var saved: OpenAIAPICredential? = .init(key: "sk-test-saved", kind: .regular)
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { request in
            requests.increment()
            return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }), load: { reads += 1; return saved }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in }, clock: { MainActor.assumeIsolated { clock.date } })
        let defaults = makeDefaults()
        defaults.set(Int(interval), forKey: CodexiOSSettingsKeys.refreshIntervalSeconds)
        // Signed out of ChatGPT, so only the API connection can make a check due.
        let model = makeModel(service: StubCodexiOSService(outcomeHandler: { .signedOut }), defaults: defaults, api: api, clock: clock)
        await model.refresh()
        await api.waitForPendingRequest()
        XCTAssertEqual(requests.value, 1)

        saved = nil
        clock.date += interval
        await model.refreshDueSources()
        XCTAssertFalse(api.hasKey)
        XCTAssertTrue(model.canAutoRefresh)

        // It comes back, but the Keychain is not read again before the interval has passed.
        saved = .init(key: "sk-test-restored", kind: .regular)
        let readsSoFar = reads
        clock.date += interval - 1
        await model.refreshDueSources()
        XCTAssertEqual(reads, readsSoFar)
        clock.date += 1
        await model.refreshDueSources()
        await api.waitForPendingRequest()
        XCTAssertTrue(api.hasKey && api.isValidated)
        XCTAssertEqual(requests.value, 2)

        // A disconnect is final.
        api.disconnect()
        XCTAssertFalse(model.canAutoRefresh)
    }

    func testLeavingSampleDataDuringACheckAsksAgainOnceThatCheckHasEnded() async throws {
        let gate = SnapshotFetchGate()
        // Distinct accounts, amounts and times, so that the answer to the first check cannot pass for the second.
        let first = reading(email: "first@example.invalid", at: start.addingTimeInterval(-60), used: 92)
        let second = reading(email: "second@example.invalid", at: start, used: 20)
        let service = StubCodexiOSService(outcomeHandler: { await gate.wait() })
        let history = makeHistory()
        let widgets = WidgetStoreStandIn()
        let activity = RecordingLiveActivity()
        let model = makeModel(service: service, history: history, widgets: widgets, activity: activity)
        func state() async -> String {
            "\(await service.fetchCallCount()) fetches, refreshing: \(model.isRefreshing), account: \(model.liveAccountState)"
        }
        let running = Task { await model.refresh() }
        try await waitUntil(state: state) { await service.fetchCallCount() == 1 }

        model.enablePreviewMode()
        model.disablePreviewMode()
        try await waitUntil(state: state) { model.isLiveActivityTransitioning == false }
        XCTAssertTrue(model.isCheckingSavedAccount)
        let checksWhileHeld = await service.fetchCallCount()
        XCTAssertEqual(checksWhileHeld, 1, "The second check must wait for the end of the first.")
        await gate.release(snapshot: first)
        await waitForEnd(of: running)
        try await waitUntil(state: state) { await service.fetchCallCount() == 2 }

        // The second check is still held, so whatever shows now came from the first one.
        XCTAssertTrue(model.isCheckingSavedAccount)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.lastUpdatedAt)
        XCTAssertNil(model.activeAccountScope)
        XCTAssertTrue(model.usageHistory.isEmpty)
        await gate.release(snapshot: second)
        try await waitUntil(state: state) { model.isSignedIn && model.isRefreshing == false }

        XCTAssertEqual(model.snapshot, second)
        XCTAssertEqual(model.lastUpdatedAt, second.capturedAt)
        XCTAssertEqual(model.activeAccountScope, second.accountScope)
        let stored = await history.loadAll(now: start)
        XCTAssertEqual(stored.map(\.capturedAt), [second.capturedAt])
        XCTAssertEqual(stored.map { $0.weekly?.usedPercent }, [20])
        XCTAssertEqual(widgets.last?.quotaUpdatedAt, second.capturedAt)
        XCTAssertEqual(widgets.last?.weeklyPercentLeft, 80)
        XCTAssertFalse(widgets.published.contains { $0.quotaUpdatedAt == first.capturedAt })
        let shown = await activity.shown
        XCTAssertEqual(shown, [second])
        let checks = await service.fetchCallCount()
        XCTAssertEqual(checks, 2)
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

    private enum Periods { case both, monthly, fiveHour, creditsOnly }

    private func reading(
        email: String = "person@example.invalid", at capturedAt: Date, used: Double, periods: Periods = .both
    ) -> CodexSnapshot {
        let fiveHour = CodexQuotaWindow(
            usedPercent: used, windowDurationMinutes: 300, resetsAt: start.addingTimeInterval(2 * 3_600)
        )
        let longer = CodexQuotaWindow(
            usedPercent: used, windowDurationMinutes: periods == .monthly ? 43_200 : 10_080,
            resetsAt: start.addingTimeInterval(4 * 86_400)
        )
        return CodexSnapshot(
            capturedAt: capturedAt,
            executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "plus"),
            limits: [CodexLimit(
                id: "codex", rawLimitName: "Codex", bucket: .codex,
                primary: periods == .both || periods == .fiveHour ? fiveHour : nil,
                secondary: periods == .both || periods == .monthly ? longer : nil,
                credits: periods == .creditsOnly ? CodexCredits(hasCredits: true, unlimited: false, balance: "8.40") : nil
            )]
        )
    }

    private func waitUntil(
        state: (@MainActor () async -> String)? = nil,
        file: StaticString = #filePath, line: UInt = #line, _ condition: @MainActor () async -> Bool
    ) async throws {
        await CodexMeteriOSTests.waitUntil(timeout: 3, state: state, file: file, line: line, condition)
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
    private(set) var published: [MonitoringWidgetSnapshot] = []
    private(set) var last: MonitoringWidgetSnapshot?
    func publish(_ value: MonitoringWidgetSnapshot) { last = value; published.append(value) }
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
