import XCTest
import CodexMeterCore
@testable import Codexex

@MainActor
private final class IsolationWidgetRecorder: CodexiOSWidgetPublishing {
    var last: MonitoringWidgetSnapshot?
    let installed: Bool
    init(installed: Bool, last: MonitoringWidgetSnapshot? = nil) { self.installed = installed; self.last = last }
    func publish(_ value: MonitoringWidgetSnapshot) { last = value }
    func clear() { last = .empty }
    func hasInstalledWidgets() async -> Bool { installed }
    func currentSnapshot() -> MonitoringWidgetSnapshot? { last }
}

@MainActor
final class CodexiOSSourceIsolationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func monitor(
        key: Bool,
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) = { _ in
            throw OpenAIAPIError.unavailable
        },
        clock: @escaping () -> Date = Date.init
    ) -> OpenAIMonitorModel {
        OpenAIMonitorModel(
            client: OpenAIAPIClient(transport: transport),
            load: { key ? .init(key: "sk-test-isolation", kind: .regular) : nil },
            persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in }, clock: clock
        )
    }

    private func makeModel(
        service: StubCodexiOSService,
        widgets: IsolationWidgetRecorder,
        activity: StubCodexiOSLiveActivityManager = StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
        api: OpenAIMonitorModel,
        defaults: UserDefaults? = nil
    ) -> CodexiOSModel {
        CodexiOSModel.forTests(
            service: service,
            defaults: defaults ?? UserDefaults(suiteName: "Isolation.\(UUID().uuidString)")!,
            liveActivityManager: activity,
            widgetPublisher: widgets,
            apiMonitor: api
        )
    }

    func testQuotaOnlyWakeRetainsAPIAmountAndTimestamp() async {
        let apiDate = now.addingTimeInterval(-1_500)
        let cached = MonitoringWidgetSnapshot.merged(current: nil, update: .init(
            api: .updated(.init(remainingUSD: Decimal(string: "2.37")!, observedAt: apiDate))))
        let widgets = IsolationWidgetRecorder(installed: true, last: cached)
        let snapshot = CodexiOSPreviewData.snapshot(now: now)
        let service = StubCodexiOSService(outcomeHandler: { .loaded(snapshot) })
        let model = makeModel(service: service, widgets: widgets, api: monitor(key: true))

        _ = await model.refreshLiveActivityInBackground(refreshAPIWidgets: false)

        XCTAssertEqual(widgets.last?.quotaUpdatedAt, snapshot.capturedAt)
        XCTAssertEqual(widgets.last?.apiRemainingUSD, Decimal(string: "2.37"))
        XCTAssertEqual(widgets.last?.apiUpdatedAt, apiDate)
        XCTAssertEqual(widgets.last?.apiStale, false)
    }

    func testDisconnectedAPIClearsTheStoredBalance() async {
        let cached = MonitoringWidgetSnapshot.merged(current: nil, update: .init(
            api: .updated(.init(remainingUSD: 4, observedAt: now))))
        let widgets = IsolationWidgetRecorder(installed: true, last: cached)
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot(now: Date())) })
        let model = makeModel(service: service, widgets: widgets, api: monitor(key: false))

        await model.refresh()

        XCTAssertNil(widgets.last?.apiRemainingUSD)
    }

    func testSubscriptionLoadsWithoutWaitingForASlowAPICheck() async {
        let widgets = IsolationWidgetRecorder(installed: false)
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) })
        let api = monitor(key: true, transport: { _ in
            try await Task.sleep(for: .seconds(60))
            throw OpenAIAPIError.unavailable
        })
        let model = makeModel(service: service, widgets: widgets, api: api)

        await model.start()

        XCTAssertNotNil(model.snapshot, "Quota must arrive while the API check is still running")
        XCTAssertTrue(api.isRefreshing)
        api.disconnect()
    }

    func testAPIOnlyUserIsDueAfterTheConfiguredInterval() async {
        let checkedAt = now
        // A check that succeeds, because a failed one is repeated sooner than the interval.
        let api = monitor(key: true, transport: { request in
            (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, clock: { checkedAt })
        let model = makeModel(
            service: StubCodexiOSService(outcomeHandler: { .signedOut }),
            widgets: IsolationWidgetRecorder(installed: false), api: api)
        XCTAssertTrue(model.canAutoRefresh)
        XCTAssertTrue(model.isRefreshDue(interval: 300, now: checkedAt), "Never tried yet.")

        await model.refresh()
        await api.waitForPendingRequest()

        XCTAssertNil(api.error)
        XCTAssertEqual(api.lastTriedAt, checkedAt)
        XCTAssertTrue(model.canAutoRefresh)
        XCTAssertFalse(model.isRefreshDue(interval: 300, now: checkedAt.addingTimeInterval(299)))
        XCTAssertTrue(model.isRefreshDue(interval: 300, now: checkedAt.addingTimeInterval(300)))
    }

    func testSavedAPIConnectionDoesNotMaskSubscriptionState() async {
        let service = StubCodexiOSService(outcomeHandler: {
            .authExpired("Sign in again.")
        })
        let model = makeModel(service: service, widgets: IsolationWidgetRecorder(installed: false), api: monitor(key: true))
        await model.refresh()
        XCTAssertEqual(model.liveAccountState, .authExpired)
        XCTAssertTrue(model.apiMonitor.hasKey)
    }

    func testRetryCooldownIsSharedAndEndsAtTheDeadline() async {
        let service = StubCodexiOSService(outcomeHandler: { .unavailable(
            message: "Try later.", hasStoredCredentials: true,
            retry: .init(retryAfter: Date().addingTimeInterval(3), isTransient: true)) })
        let model = makeModel(service: service, widgets: IsolationWidgetRecorder(installed: false), api: monitor(key: false))
        await model.refresh()
        XCTAssertTrue(model.isRetryCoolingDown)
        let epoch = model.retryCooldownEpoch
        await waitUntil(timeout: 30) { model.retryCooldownEpoch > epoch }
        XCTAssertFalse(model.isRetryCoolingDown)
    }

    func testPreviewNeverReachesLiveActivityAndEndsRunningOne() async {
        let activity = StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        let model = makeModel(
            service: StubCodexiOSService(outcomeHandler: { .signedOut }),
            widgets: IsolationWidgetRecorder(installed: false), activity: activity, api: monitor(key: false))
        await activity.resetCalls()

        model.enablePreviewMode()
        await model.refresh()
        await model.startLiveActivity()
        await waitUntil { await activity.recordedCalls().contains(.stop) }

        let calls = await activity.recordedCalls()
        XCTAssertFalse(calls.contains { if case .update = $0 { true } else if case .start = $0 { true } else if case .markStale = $0 { true } else { false } })
        XCTAssertTrue(calls.contains(.stop))
        XCTAssertFalse(model.canStartLiveActivity)
        XCTAssertNotNil(model.liveActivityStartUnavailableReason)
    }

    /// The manager throws in the first case and starts the activity in the second one.
    func testLiveActivityStartFailureDoesNotMarkQuotaStale() async throws {
        struct StartFailure: LocalizedError { var errorDescription: String? { "Synthetic start failure." } }
        for failure in [StartFailure(), nil] {
            let widgets = IsolationWidgetRecorder(installed: true)
            let snapshot = CodexiOSPreviewData.snapshot(now: Date())
            let activity = StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: nil),
                startState: .init(isAvailable: true, activityID: "started"), startError: failure)
            let model = makeModel(
                service: StubCodexiOSService(outcomeHandler: { .loaded(snapshot) }),
                widgets: widgets, activity: activity, api: monitor(key: false))
            await model.refresh()
            let published = try XCTUnwrap(widgets.last)
            let history = model.usageHistory
            await activity.resetCalls()

            await model.startLiveActivity()
            // Publishes what the model holds now, as the next change of it would.
            model.refreshIntervalDidChange()

            let calls = await activity.recordedCalls()
            XCTAssertEqual(calls, [.start(showFiveHour: true)])
            XCTAssertEqual(model.liveActivityMessage, failure?.errorDescription)
            XCTAssertEqual(model.isLiveActivityRunning, failure == nil)
            XCTAssertFalse(model.isLiveActivityTransitioning)
            XCTAssertNil(model.errorMessage)
            XCTAssertTrue(model.isSignedIn)
            XCTAssertEqual(model.snapshot, snapshot)
            XCTAssertEqual(model.lastUpdatedAt, snapshot.capturedAt)
            XCTAssertEqual(model.usageHistory, history)
            XCTAssertNotNil(published.weeklyPercentLeft)
            XCTAssertEqual(published.quotaUpdatedAt, snapshot.capturedAt)
            XCTAssertFalse(published.quotaStale)
            XCTAssertEqual(widgets.last, published)
        }
    }

    /// A quota without a confirmed weekly window cannot start an activity, so the manager is not asked.
    func testAMissingWeeklyPeriodDoesNotMarkQuotaStale() async {
        let widgets = IsolationWidgetRecorder(installed: true)
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot(now: Date())) })
        await makeModel(service: service, widgets: widgets, api: monitor(key: false)).refresh()
        let activity = StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil))
        let model = makeModel(
            service: StubCodexiOSService(outcomeHandler: { .loaded(CodexSnapshot(
                capturedAt: Date(), executablePath: "Synthetic", account: .init(authType: "chatGPT", email: "sample@example.invalid", planType: "plus"), limits: [])) }),
            widgets: widgets, activity: activity, api: monitor(key: false))
        await model.refresh()
        await activity.resetCalls()

        await model.startLiveActivity()

        let calls = await activity.recordedCalls()
        XCTAssertEqual(calls, [])
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.liveActivityMessage)
        XCTAssertEqual(widgets.last?.quotaStale, false)
    }

    func testLeavingPreviewShowsCheckingUntilLiveDataArrives() {
        let model = makeModel(
            service: StubCodexiOSService(outcomeHandler: { try await Task.sleep(for: .seconds(30)); return .signedOut }),
            widgets: IsolationWidgetRecorder(installed: false), api: monitor(key: false))
        model.enablePreviewMode()
        model.disablePreviewMode()
        XCTAssertEqual(model.liveAccountState, .checking)
        XCTAssertNil(model.snapshot)
    }

    func testPreviewSnapshotAndHistoryShareOneSeries() throws {
        for plan in ["PLUS", "PRO"] {
            let snapshot = CodexiOSPreviewData.snapshot(now: now, planType: plan)
            let history = CodexiOSPreviewData.history(for: snapshot)
            let latest = try XCTUnwrap(history.last)
            let limit = try XCTUnwrap(snapshot.codexLimit)
            XCTAssertEqual(history.count, 30)
            XCTAssertEqual(latest.capturedAt, snapshot.capturedAt)
            XCTAssertEqual(latest.weekly?.usedPercent, limit.weeklyWindow?.usedPercent)
            XCTAssertEqual(latest.weekly?.resetsAt, limit.weeklyWindow?.resetsAt)
            XCTAssertEqual(latest.fiveHour?.usedPercent, limit.fiveHourWindow?.usedPercent)
            XCTAssertEqual(latest.fiveHour?.resetsAt, limit.fiveHourWindow?.resetsAt)
            XCTAssertEqual(latest.codexCreditsBalance, limit.credits?.balance)
            XCTAssertEqual(latest.fiveHour == nil, plan == "PRO")
        }
    }

    /// The newest sample must come from the snapshot it is given. Values that no sample snapshot
    /// holds would be lost if the history built a snapshot of its own.
    func testPreviewHistoryReadsTheGivenSnapshotInsteadOfBuildingAnother() throws {
        let reset = now.addingTimeInterval(4_321)
        let given = CodexSnapshot(
            capturedAt: now,
            executablePath: "Fixture",
            account: CodexAccount(authType: "preview", email: "fixture@example.invalid", planType: "PLUS"),
            limits: [CodexLimit(
                id: "codex", rawLimitName: "Codex", bucket: .codex,
                primary: CodexQuotaWindow(usedPercent: 41, windowDurationMinutes: 300, resetsAt: reset),
                secondary: CodexQuotaWindow(usedPercent: 13, windowDurationMinutes: 10_080, resetsAt: reset),
                credits: CodexCredits(hasCredits: true, unlimited: false, balance: "3.75")
            )]
        )

        let history = CodexiOSPreviewData.history(for: given)
        let latest = try XCTUnwrap(history.last)
        XCTAssertEqual(latest.capturedAt, now)
        XCTAssertEqual(latest.fiveHour, CodexUsageHistoryWindow(usedPercent: 41, windowDurationMinutes: 300, resetsAt: reset))
        XCTAssertEqual(latest.weekly, CodexUsageHistoryWindow(usedPercent: 13, windowDurationMinutes: 10_080, resetsAt: reset))
        XCTAssertEqual(latest.codexCreditsBalance, "3.75")

        // The 29 earlier rows depend on the capture time alone, never on the plan or the reading.
        // Every sample has a random identifier, so the comparison gives them all the same one.
        func earlierRows(_ samples: [CodexUsageHistorySample]) -> [CodexUsageHistorySample] {
            let id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
            return samples.dropLast().map {
                CodexUsageHistorySample(id: id, capturedAt: $0.capturedAt, fiveHour: $0.fiveHour,
                    weekly: $0.weekly, codexCreditsBalance: $0.codexCreditsBalance)
            }
        }
        let earlier = earlierRows(history)
        XCTAssertEqual(earlier.count, 29)
        for plan in ["PLUS", "PRO"] {
            let sample = CodexiOSPreviewData.history(for: CodexiOSPreviewData.snapshot(now: now, planType: plan))
            XCTAssertEqual(earlierRows(sample), earlier)
        }
        let first = try XCTUnwrap(earlier.first)
        XCTAssertEqual(first.capturedAt, Calendar.current.date(byAdding: .day, value: -29, to: now))
        XCTAssertEqual(first.fiveHour?.usedPercent, 20)
        XCTAssertEqual(first.weekly?.usedPercent, 20)
        XCTAssertEqual(first.codexCreditsBalance, "22.00")
    }
}
