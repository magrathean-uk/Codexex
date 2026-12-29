import Foundation
import Testing
import CodexMeterCore
@testable import Codexex

@Suite @MainActor struct CodexiOSWidgetTests {
    private func makeModel(installed: Bool, outcome: CodexiOSSnapshotOutcome) -> (CodexiOSModel, WidgetRecorder, StubBackgroundRefreshScheduler, StubCodexiOSService) {
        makeModel(installed: installed, service: StubCodexiOSService(outcomeHandler: { outcome }))
    }

    private func makeModel(installed: Bool, service: StubCodexiOSService, cached: MonitoringWidgetSnapshot? = nil) -> (CodexiOSModel, WidgetRecorder, StubBackgroundRefreshScheduler, StubCodexiOSService) {
        let defaults = UserDefaults(suiteName: "WidgetTests.\(UUID().uuidString)")!
        let widgets = WidgetRecorder(installed: installed)
        widgets.last = cached
        let scheduler = StubBackgroundRefreshScheduler()
        let api = OpenAIMonitorModel(load: { nil }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        let model = CodexiOSModel.forTests(service: service, defaults: defaults,
            historyStore: CodexUsageHistoryStore(fileURL: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")),
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
            backgroundRefreshScheduler: scheduler, pushRegistrationManager: WidgetWakeRegistration(), widgetPublisher: widgets, apiMonitor: api,
            openURLAction: { _ in true }, copyTextAction: { _ in })
        return (model, widgets, scheduler, service)
    }

    @Test func coldUnavailableRetainsCachedQuotaWithoutRehydratingModel() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = CodexiOSPreviewData.snapshot(now: observedAt)
        let cached = MonitoringWidgetSnapshot(snapshot: snapshot, apiRemainingUSD: 2, apiUpdatedAt: observedAt)
        let service = StubCodexiOSService(outcomeHandler: { .unavailable(
            message: "No quota data yet. Try again.", hasStoredCredentials: true, retry: .immediate
        ) })
        let (model, widgets, _, _) = makeModel(installed: true, service: service, cached: cached)

        await model.refresh()
        let published = try #require(widgets.last)
        #expect(published.weeklyPercentLeft == 32)
        #expect(published.fiveHourPercentLeft == 76)
        #expect(published.quotaUpdatedAt == observedAt)
        #expect(published.weeklyResetAt == cached.weeklyResetAt)
        #expect(published.fiveHourResetAt == cached.fiveHourResetAt)
        #expect(published.quotaStale)
        #expect(published.apiRemainingUSD == nil)
        #expect(model.snapshot == nil)
        #expect(widgets.published.allSatisfy { $0.weeklyPercentLeft == 32 && $0.quotaUpdatedAt == observedAt })
    }

    @Test func refusedQuotaRequestKeepsCachedQuotaAndRegularChecks() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let cached = MonitoringWidgetSnapshot(snapshot: CodexiOSPreviewData.snapshot(now: observedAt))
        let service = StubCodexiOSService(outcomeHandler: { .unavailable(
            message: "OpenAI denied access to quota data. Try again later.", hasStoredCredentials: true,
            retry: .init(retryAfter: nil, isTransient: false)
        ) })
        let (model, widgets, _, _) = makeModel(installed: true, service: service, cached: cached)

        await model.refresh()
        let published = try #require(widgets.last)
        #expect(published.weeklyPercentLeft == 32)
        #expect(published.quotaUpdatedAt == observedAt)
        #expect(published.quotaStale)
        #expect(model.canAutoRefresh)
    }

    @Test func unreadableSignInAtLaunchKeepsCachedQuotaAsStale() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let cached = MonitoringWidgetSnapshot(snapshot: CodexiOSPreviewData.snapshot(now: observedAt))
        let service = StubCodexiOSService(recoverHandler: {
            throw CodexiOSError.secureStoreFailure("The Keychain is locked.")
        })
        let (model, widgets, _, _) = makeModel(installed: true, service: service, cached: cached)

        await model.start()
        // The widget follows a change of the model in a later turn of the main actor.
        let deadline = Date().addingTimeInterval(3)
        while widgets.last?.quotaStale != true, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let published = try #require(widgets.last)
        #expect(model.liveAccountState == .unavailable)
        #expect(published.weeklyPercentLeft == 32)
        #expect(published.quotaUpdatedAt == observedAt)
        #expect(published.quotaStale)
    }

    @Test func failedWakeWithOnlyAQuotaWidgetKeepsItsSchedule() async {
        let cached = MonitoringWidgetSnapshot(snapshot: CodexiOSPreviewData.snapshot())
        let (model, _, scheduler, _) = makeModel(installed: true,
            service: StubCodexiOSService(outcomeHandler: { throw CodexiOSError.requestFailed(500) }), cached: cached)

        #expect(await model.refreshLiveActivityInBackground() == false)
        #expect(!scheduler.scheduledCadences.isEmpty)
    }

    /// No reading, key, activity or reminder: only the saved sign-in makes another wake worthwhile.
    @Test func failedFirstCheckKeepsTheWakeOfAQuotaWidget() async {
        let failures: [@Sendable () async throws -> CodexiOSSnapshotOutcome] = [
            { throw CodexiOSError.requestFailed(500) },
            { .unavailable(message: "No quota data yet. Try again.", hasStoredCredentials: true, retry: .immediate) }
        ]
        for failure in failures {
            let wakes = PendingWakeScheduler()
            // The system asks for the next wake before the check, because it may end the app during it.
            wakes.schedule(cadence: 300)
            let model = makeWakeModel(kinds: [MonitoringWidgetStore.quotaKind], wakes: wakes,
                service: StubCodexiOSService(outcomeHandler: {
                    #expect(await wakes.isPending)
                    return try await failure()
                }))

            #expect(await model.refreshLiveActivityInBackground() == false)
            #expect(model.liveAccountState == .unavailable)
            #expect(model.snapshot == nil)
            #expect(wakes.isPending)
        }
    }

    @Test(arguments: [CodexiOSSnapshotOutcome.signedOut, .authExpired("Sign in again."), .unavailable(
        message: "Sign in again.", hasStoredCredentials: false, retry: .immediate)])
    func checkWithoutASavedSignInEndsTheWakeOfAQuotaWidget(outcome: CodexiOSSnapshotOutcome) async {
        let wakes = PendingWakeScheduler()
        wakes.schedule(cadence: 300)
        let model = makeWakeModel(kinds: [MonitoringWidgetStore.quotaKind], wakes: wakes,
            service: StubCodexiOSService(outcomeHandler: { outcome }))

        _ = await model.refreshLiveActivityInBackground()
        await updateWakes(of: model)
        #expect(!wakes.isPending)
    }

    @Test func wakesOfAQuotaWidgetFollowTheAccountAcrossASwitch() async {
        let wakes = PendingWakeScheduler()
        let widgets = WidgetRecorder(installed: true, kinds: [MonitoringWidgetStore.quotaKind])
        let outcomes = WidgetOutcomeSequence([.loaded(CodexiOSPreviewData.snapshot()), .unavailable(
            message: "No quota data yet. Try again.", hasStoredCredentials: true, retry: .immediate)])
        let model = makeWakeModel(widgets: widgets, wakes: wakes, service: StubCodexiOSService(
            outcomeHandler: { await outcomes.next() }, pollHandler: { _ in .signedIn }))
        await model.refresh()
        await updateWakes(of: model)
        #expect(wakes.isPending)

        await model.signOut()
        await updateWakes(of: model)
        #expect(!wakes.isPending)

        await model.beginSignIn()
        await updateWakes(of: model)
        #expect(!wakes.isPending)

        await model.checkSignIn()
        await updateWakes(of: model)
        #expect(model.liveAccountState == .unavailable)
        #expect(wakes.isPending)
        #expect(widgets.last?.weeklyPercentLeft == nil, "Nothing of the first account may return.")
    }

    /// One wake for each mix of installed widgets and sources: what it asks, and whether another one follows.
    @Test func wakesFollowTheSourcesThatTheInstalledWidgetsShow() async {
        let quota: Set<String> = [MonitoringWidgetStore.quotaKind], balance: Set<String> = [MonitoringWidgetStore.apiKind]
        let regular = OpenAIAPICredential(key: "sk-test-widget-only", kind: .regular)
        let billing = OpenAIAPICredential(key: "sess-test-widget-only", kind: .billingSession)
        let loaded = CodexiOSSnapshotOutcome.loaded(CodexiOSPreviewData.snapshot())
        struct Mix {
            var kinds: Set<String>, outcome: CodexiOSSnapshotOutcome
            var key: OpenAIAPICredential?, consent = false, activity: String?
            var quotaChecks: Int, balanceChecks: Int, continues: Bool
        }
        let mixes: [Mix] = [
            .init(kinds: quota, outcome: loaded, quotaChecks: 1, balanceChecks: 0, continues: true),
            .init(kinds: quota, outcome: .signedOut, key: regular, quotaChecks: 1, balanceChecks: 0, continues: false),
            .init(kinds: quota, outcome: .signedOut, key: billing, consent: true, quotaChecks: 1, balanceChecks: 0, continues: false),
            .init(kinds: balance, outcome: loaded, quotaChecks: 0, balanceChecks: 0, continues: false),
            .init(kinds: balance, outcome: loaded, key: regular, consent: true, quotaChecks: 0, balanceChecks: 0, continues: false),
            .init(kinds: balance, outcome: loaded, key: billing, quotaChecks: 0, balanceChecks: 0, continues: false),
            .init(kinds: balance, outcome: .signedOut, key: billing, consent: true, quotaChecks: 1, balanceChecks: 1, continues: true),
            .init(kinds: quota.union(balance), outcome: .signedOut, key: billing, consent: true, quotaChecks: 1, balanceChecks: 1, continues: true),
            // A running activity needs its wakes whatever the widgets show.
            .init(kinds: balance, outcome: loaded, key: billing, activity: "running", quotaChecks: 1, balanceChecks: 0, continues: true)
        ]
        for (index, mix) in mixes.enumerated() {
            let requests = LockedCounter()
            let wakes = PendingWakeScheduler()
            wakes.schedule(cadence: 300)
            let service = StubCodexiOSService(outcomeHandler: { mix.outcome })
            let model = makeWakeModel(kinds: mix.kinds, wakes: wakes, service: service, activityID: mix.activity,
                api: OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
                    requests.increment()
                    throw OpenAIAPIError.unavailable
                }), load: { mix.key }, persist: { _ in }, delete: {}, loadConsent: { mix.consent }, persistConsent: { _ in }))

            _ = await model.refreshLiveActivityInBackground()
            #expect(await service.fetchCallCount() == mix.quotaChecks, "Mix \(index)")
            #expect(requests.value == mix.balanceChecks, "Mix \(index)")
            await updateWakes(of: model)
            #expect(wakes.isPending == mix.continues, "Mix \(index)")
        }
    }

    /// Zero dollars are a reading, and a locked key can be read again once the phone is unlocked.
    @Test func lockedKeyKeepsTheWakeOfABalanceWidgetThatCanUseIt() async {
        for (held, consent, continues) in [(Decimal(0), false, true), (nil, true, true), (nil, false, false)] as [(Decimal?, Bool, Bool)] {
            let wakes = PendingWakeScheduler()
            wakes.schedule(cadence: 300)
            let widgets = WidgetRecorder(installed: true, kinds: [MonitoringWidgetStore.apiKind])
            widgets.last = held.map { .init(apiRemainingUSD: $0, apiUpdatedAt: Date().addingTimeInterval(-60)) }
            let model = makeWakeModel(widgets: widgets, wakes: wakes, service: StubCodexiOSService(),
                api: OpenAIMonitorModel(load: { throw OpenAIAPICredentialStore.CredentialError.locked },
                    persist: { _ in }, delete: {}, loadConsent: { consent }, persistConsent: { _ in }))

            _ = await model.refreshLiveActivityInBackground()
            await updateWakes(of: model)
            #expect(wakes.isPending == continues)
            #expect(widgets.last?.apiRemainingUSD == held)
        }
    }

    /// A missing credential keeps the wakes of a balance widget only while balance access could use a restored one.
    @Test(arguments: [true, false]) func wakesLookForAMissingCredentialOnlyWithBalanceAccess(consent: Bool) async {
        let credential = consent
            ? OpenAIAPICredential(key: "sess-test-widget-only", kind: .billingSession)
            : OpenAIAPICredential(key: "sk-test-widget-only", kind: .regular)
        var saved: OpenAIAPICredential? = credential
        let requests = LockedCounter()
        let wakes = PendingWakeScheduler()
        let service = StubCodexiOSService()
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { request in
            requests.increment()
            return (Data(#"{"total_available":2.37,"total_granted":5}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }), load: { saved }, persist: { _ in }, delete: {}, loadConsent: { consent }, persistConsent: { _ in })
        let model = makeWakeModel(kinds: [MonitoringWidgetStore.apiKind], wakes: wakes, service: service, api: api)
        saved = nil
        api.refresh()
        #expect(api.credentialWentMissing)

        wakes.schedule(cadence: 300)
        _ = await model.refreshLiveActivityInBackground()
        await updateWakes(of: model)
        #expect(wakes.isPending == consent)
        #expect(await service.fetchCallCount() == (consent ? 1 : 0))
        #expect(requests.value == 0)

        guard consent else { return }
        saved = credential
        _ = await model.refreshLiveActivityInBackground()
        await updateWakes(of: model)
        #expect(requests.value == 1)
        #expect(api.balance?.remainingUSD == Decimal(string: "2.37"))
        #expect(wakes.isPending)
    }

    private func makeWakeModel(
        kinds: Set<String> = [], widgets: WidgetRecorder? = nil, wakes: PendingWakeScheduler,
        service: StubCodexiOSService, activityID: String? = nil, api: OpenAIMonitorModel? = nil
    ) -> CodexiOSModel {
        CodexiOSModel.forTests(service: service,
            defaults: UserDefaults(suiteName: "WidgetWake.\(UUID().uuidString)")!,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: activityID)),
            backgroundRefreshScheduler: wakes, pushRegistrationManager: WidgetWakeRegistration(),
            widgetPublisher: widgets ?? WidgetRecorder(installed: true, kinds: kinds),
            apiMonitor: api ?? OpenAIMonitorModel(load: { nil }, persist: { _ in }, delete: {},
                loadConsent: { false }, persistConsent: { _ in }))
    }

    /// The model also does this by itself, but in a later turn of the main actor.
    private func updateWakes(of model: CodexiOSModel) async {
        await model.handleSceneDidBecomeActive(autoCheckSignInOnReturn: false, refreshWhenActive: false)
    }

    @Test func apiObservationWhileCheckingRetainsCachedQuota() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let cached = MonitoringWidgetSnapshot(snapshot: CodexiOSPreviewData.snapshot(now: observedAt))
        let (model, widgets, _, _) = makeModel(installed: true,
            service: StubCodexiOSService(outcomeHandler: { .signedOut }), cached: cached)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            widgets.onPublish = { continuation.resume() }
            model.apiMonitor.saveKey("", kind: .regular)
        }
        let published = try #require(widgets.last)
        #expect(model.isCheckingSavedAccount)
        #expect(published.weeklyPercentLeft == 32)
        #expect(published.quotaUpdatedAt == observedAt)
        // No balance was held, so there is nothing to mark stale; the API part stays empty.
        #expect(published.apiRemainingUSD == nil)
        #expect(!published.apiStale)
    }

    @Test func coldUnavailableDoesNotRetainPreviewQuota() async throws {
        let cached = MonitoringWidgetSnapshot(snapshot: CodexiOSPreviewData.snapshot(), isPreview: true)
        let service = StubCodexiOSService(outcomeHandler: { .unavailable(
            message: "No quota data yet. Try again.", hasStoredCredentials: true, retry: .immediate
        ) })
        let (model, widgets, _, _) = makeModel(installed: true, service: service, cached: cached)

        await model.refresh()
        let published = try #require(widgets.last)
        #expect(published.weeklyPercentLeft == nil)
        #expect(published.quotaUpdatedAt == nil)
        #expect(!published.isPreview)
    }

    @Test(arguments: [CodexiOSSnapshotOutcome.signedOut, .authExpired("Sign in again.")])
    func coldAccountExitClearsCachedQuota(outcome: CodexiOSSnapshotOutcome) async throws {
        let cached = MonitoringWidgetSnapshot(snapshot: CodexiOSPreviewData.snapshot())
        let (model, widgets, _, _) = makeModel(installed: true,
            service: StubCodexiOSService(outcomeHandler: { outcome }), cached: cached)

        await model.refresh()
        let published = try #require(widgets.last)
        #expect(published.weeklyPercentLeft == nil)
        #expect(published.fiveHourPercentLeft == nil)
        #expect(published.quotaUpdatedAt == nil)
    }

    @Test func unavailableAfterSuccessPublishesLastObservationAsStale() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = CodexiOSPreviewData.snapshot(now: observedAt, planType: "PRO")
        let sequence = WidgetOutcomeSequence([.loaded(snapshot), .unavailable(
            message: "No quota data yet. Try again.", hasStoredCredentials: true, retry: .immediate
        )])
        let (model, widgets, _, _) = makeModel(installed: true,
            service: StubCodexiOSService(outcomeHandler: { await sequence.next() }))

        await model.refresh()
        let initial = try #require(widgets.last)
        #expect(initial.weeklyPercentLeft == 32)
        #expect(initial.quotaUpdatedAt == observedAt)
        #expect(!initial.quotaIsStale(at: observedAt))
        #expect(initial.quotaIsStale(at: observedAt.addingTimeInterval(MonitoringWidgetSnapshot.freshnessInterval)))

        await model.refresh()
        let retained = try #require(widgets.last)
        #expect(retained.weeklyPercentLeft == 32)
        #expect(retained.quotaUpdatedAt == observedAt)
        #expect(retained.quotaStale)
        #expect(retained.quotaIsStale(at: observedAt))
        #expect(model.liveAccountState == .unavailable)
    }

    @Test func unavailableFirstObservationPublishesNoQuota() async throws {
        let (model, widgets, _, _) = makeModel(installed: true, outcome: .unavailable(
            message: "No quota data yet. Try again.", hasStoredCredentials: true, retry: .immediate
        ))

        await model.refresh()
        let published = try #require(widgets.last)
        #expect(published.weeklyPercentLeft == nil)
        #expect(published.fiveHourPercentLeft == nil)
        #expect(published.quotaUpdatedAt == nil)
        #expect(model.snapshot == nil)
        #expect(model.liveAccountState == .unavailable)
        #expect(model.canAutoRefresh)
    }

    @Test func genuineZeroRemainingIsPublished() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = CodexSnapshot(capturedAt: observedAt, executablePath: "iOS test",
            account: CodexAccount(authType: "chatgpt", email: nil, planType: "pro"),
            limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex,
                primary: CodexQuotaWindow(usedPercent: 100, windowDurationMinutes: 10_080, resetsAt: nil),
                secondary: nil)])
        let (model, widgets, _, _) = makeModel(installed: true, outcome: .loaded(snapshot))

        await model.refresh()
        let published = try #require(widgets.last)
        #expect(published.weeklyPercentLeft == 0)
        #expect(published.quotaUpdatedAt == observedAt)
        #expect(!published.quotaStale)
    }

    @Test func widgetRefreshesWithoutLiveActivity() async {
        let snapshot = CodexiOSPreviewData.snapshot()
        let (model, widgets, scheduler, service) = makeModel(installed: true, outcome: .loaded(snapshot))
        #expect(await model.refreshLiveActivityInBackground())
        #expect(await service.fetchCallCount() == 1)
        #expect(!model.isLiveActivityRunning)
        #expect(widgets.last?.quotaUpdatedAt == snapshot.capturedAt)
        #expect(widgets.last?.weeklyPercentLeft != nil)
        #expect(!scheduler.scheduledCadences.isEmpty)
    }

    @Test func noWidgetOrActivityDoesNotPoll() async {
        let (model, _, scheduler, service) = makeModel(installed: false, outcome: .signedOut)
        #expect(await model.refreshLiveActivityInBackground())
        #expect(await service.fetchCallCount() == 0)
        #expect(scheduler.scheduledCadences.isEmpty)
    }

    @Test func silentWakeRefreshesQuotaWithoutWaitingForAPIMonitor() async {
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) })
        let activity = StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        // Everything that a balance request needs is there: its widget, a billing session and the consent.
        let widgets = WidgetRecorder(installed: true)
        let balanceCheckedAt = Date().addingTimeInterval(-60)
        widgets.last = .init(apiRemainingUSD: 4, apiUpdatedAt: balanceCheckedAt)
        let scheduler = StubBackgroundRefreshScheduler()
        let requests = LockedCounter()
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { request in
            requests.increment()
            let reply = Data(#"{"total_available":2.37,"total_granted":5}"#.utf8)
            return (reply, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }), load: { .init(key: "sess-test-widget-only", kind: .billingSession) },
            persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in })
        let model = CodexiOSModel.forTests(service: service,
            defaults: UserDefaults(suiteName: "SilentWakeWidget.\(UUID().uuidString)")!,
            liveActivityManager: activity, backgroundRefreshScheduler: scheduler,
            pushRegistrationManager: WidgetWakeRegistration(), widgetPublisher: widgets, apiMonitor: api,
            openURLAction: { _ in true }, copyTextAction: { _ in })

        #expect(await model.refreshLiveActivityInBackground(refreshAPIWidgets: false))
        #expect(await service.fetchCallCount() == 1)
        #expect(await activity.recordedCalls().contains(.update(showFiveHour: true)))
        #expect(!scheduler.scheduledCadences.isEmpty, "API widgets retain the BG refresh path")
        #expect(requests.value == 0, "Silent quota wake must not start an unrelated API request")
        #expect(widgets.last?.apiRemainingUSD == 4)
        #expect(widgets.last?.apiUpdatedAt == balanceCheckedAt)

        // The same model at an ordinary background refresh does ask for it.
        #expect(await model.refreshLiveActivityInBackground())
        #expect(await service.fetchCallCount() == 2)
        #expect(requests.value == 1)
        await publishesAPIReading(widgets, amount: Decimal(string: "2.37"), stale: false)
        #expect(widgets.last?.apiUpdatedAt != balanceCheckedAt)
    }

    @Test func backgroundQuotaUpdatesBeforeAPIWidgetRequestAndSurvivesAPIFailure() async {
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) })
        let activity = StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
            #expect(await service.fetchCallCount() == 1)
            #expect(await activity.recordedCalls().contains(.update(showFiveHour: true)))
            throw OpenAIAPIError.unavailable
        }), load: { .init(key: "sess-test-widget-only", kind: .billingSession) },
            persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in })
        let model = CodexiOSModel.forTests(service: service,
            defaults: UserDefaults(suiteName: "QuotaFirstWidget.\(UUID().uuidString)")!,
            liveActivityManager: activity, backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: WidgetWakeRegistration(), widgetPublisher: WidgetRecorder(installed: true),
            apiMonitor: api, openURLAction: { _ in true }, copyTextAction: { _ in })

        #expect(await model.refreshLiveActivityInBackground())
        #expect(api.error != nil)
        #expect(!model.isLiveActivityStale)
    }

    @Test func cancelledBackgroundRecoveryDoesNotUnregisterThePhone() async {
        let push = WidgetWakeRegistration()
        let model = CodexiOSModel.forTests(service: StubCodexiOSService(outcomeHandler: { .signedOut }),
            defaults: UserDefaults(suiteName: "CancelledWake.\(UUID().uuidString)")!,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running")),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(), pushRegistrationManager: push,
            widgetPublisher: WidgetRecorder(installed: false),
            apiMonitor: OpenAIMonitorModel(load: { nil }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in }),
            openURLAction: { _ in true }, copyTextAction: { _ in })
        let operation = Task { await model.refreshLiveActivityInBackground() }
        operation.cancel()
        #expect(await operation.value == false)
        #expect(push.disableCount == 0)
    }

    @Test func signOutClearsQuotaAndResetClearsAll() async {
        let (model, widgets, _, _) = makeModel(installed: true, outcome: .loaded(CodexiOSPreviewData.snapshot()))
        await model.refresh()
        #expect(widgets.last?.weeklyPercentLeft != nil)
        await model.signOut()
        #expect(widgets.last?.weeklyPercentLeft == nil)
        await model.resetApp()
        #expect(widgets.clearCount > 0)
        #expect(widgets.last?.apiRemainingUSD == nil)
    }

    @Test func lockedCredentialLeavesLastObservationUnchanged() async {
        let (_, widgets, _, _) = makeModel(installed: true, outcome: .signedOut)
        let date = Date().addingTimeInterval(-60)
        widgets.last = .init(apiRemainingUSD: Decimal(string: "2.37"), apiUpdatedAt: date)
        let inaccessible = OpenAIMonitorModel(load: { throw OpenAIAPICredentialStore.CredentialError.locked },
            persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        let lockedModel = CodexiOSModel.forTests(service: StubCodexiOSService(outcomeHandler: { .signedOut }),
            defaults: UserDefaults(suiteName: "LockedWidget.\(UUID().uuidString)")!,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(), pushRegistrationManager: WidgetWakeRegistration(), widgetPublisher: widgets, apiMonitor: inaccessible,
            openURLAction: { _ in true }, copyTextAction: { _ in })
        #expect(await lockedModel.refreshLiveActivityInBackground() == false)
        #expect(widgets.last?.apiRemainingUSD == Decimal(string: "2.37"))
        #expect(widgets.last?.apiUpdatedAt == date)
        #expect(widgets.last?.apiStale == false, "The age limit alone decides when this balance is old.")
    }

    /// A balance check that succeeds, then one that fails, and an organisation without prepaid credits.
    @Test func balanceWidgetKeepsAFailedBalanceAsStaleAndShowsNoAmountWithoutPrepaidCredits() async {
        let date = Date().addingTimeInterval(-60)
        let cases: [(reply: String?, amount: Decimal?, stale: Bool)] = [
            (#"{"total_available":2.37,"total_granted":5}"#, Decimal(string: "2.37"), false),
            (nil, 4, true),
            (#"{"total_available":0,"total_granted":0}"#, nil, false),
            (#"{"total_available":0,"total_granted":5}"#, 0, false)
        ]
        for expected in cases {
            let widgets = WidgetRecorder(installed: true)
            widgets.last = .init(apiRemainingUSD: 4, apiUpdatedAt: date)
            let model = makeBalanceModel(widgets: widgets, consent: true) { request in
                guard let reply = expected.reply else { throw OpenAIAPIError.unavailable }
                return (Data(reply.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }

            await model.refresh()
            await model.apiMonitor.waitForPendingRequest()
            await publishesAPIReading(widgets, amount: expected.amount, stale: expected.stale)
        }
    }

    @Test func balanceWidgetKeepsTheAmountOfALockedCredentialAndDropsThatOfAMissingOne() async {
        var now = Date().addingTimeInterval(-600)
        var saved: OpenAIAPICredential? = .init(key: "sess-test-widget-only", kind: .billingSession)
        var isLocked = false
        let widgets = WidgetRecorder(installed: true)
        let model = makeBalanceModel(widgets: widgets, consent: true, load: {
            if isLocked { throw OpenAIAPICredentialStore.CredentialError.locked }
            return saved
        }, clock: { now }) { request in
            (Data(#"{"total_available":2.37,"total_granted":5}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let amount = Decimal(string: "2.37")
        await model.refresh()
        await model.apiMonitor.waitForPendingRequest()
        await publishesAPIReading(widgets, amount: amount, stale: false)

        isLocked = true
        now.addTimeInterval(120)
        await model.refresh()
        #expect(model.apiMonitor.keyIsLocked && model.apiMonitor.balance?.remainingUSD == amount)
        await publishesAPIReading(widgets, amount: amount, stale: false)

        isLocked = false
        saved = nil
        await model.refresh()
        #expect(!model.apiMonitor.hasKey && !model.apiMonitor.canContinue)
        await publishesAPIReading(widgets, amount: nil, stale: false)

        saved = .init(key: "sess-test-widget-restored", kind: .billingSession)
        await model.refresh()
        await model.apiMonitor.waitForPendingRequest()
        await publishesAPIReading(widgets, amount: amount, stale: false)
    }

    @Test func balanceIsRequestedInTheBackgroundOnlyForItsOwnWidget() async {
        let balanceWidget: Set<String> = [MonitoringWidgetStore.apiKind]
        let cases: [(kinds: Set<String>, consent: Bool, requests: Int)] = [
            ([MonitoringWidgetStore.quotaKind], true, 0), (balanceWidget, false, 0), (balanceWidget, true, 1)
        ]
        for expected in cases {
            let requests = LockedCounter()
            let widgets = WidgetRecorder(installed: true, kinds: expected.kinds)
            let model = makeBalanceModel(widgets: widgets, consent: expected.consent) { _ in
                requests.increment()
                throw OpenAIAPIError.unavailable
            }

            _ = await model.refreshLiveActivityInBackground()
            #expect(requests.value == expected.requests)
        }
    }

    /// A wake that ends while the person's own request runs, either a refresh or a new billing sign-in.
    @Test(.timeLimit(.minutes(1))) func anExpiredWakeStopsOnlyTheRequestThatItStarted() async {
        enum Starter { case foregroundRefresh, foregroundReplacement, wake }
        for starter in [Starter.foregroundRefresh, .foregroundReplacement, .wake] {
            let requests = LockedCounter(), released = LockedCounter(), cancelled = LockedCounter(), saved = LockedCounter()
            let widgets = WidgetRecorder(installed: true, kinds: [MonitoringWidgetStore.apiKind])
            let quotaChecks = LockedCounter()
            let model = makeBalanceModel(
                widgets: widgets, consent: true, persist: { _ in saved.increment() },
                outcome: {
                    quotaChecks.increment()
                    if starter == .wake { #expect(requests.value == 0, "The quota comes first in a wake.") }
                    return .signedOut
                }
            ) { request in
                requests.increment()
                // Like URLSession, it throws when its task is cancelled.
                do { while released.value == 0 { try await Task.sleep(for: .milliseconds(2)) } } catch {
                    cancelled.increment()
                    throw error
                }
                return (Data(#"{"total_available":7.5,"total_granted":9}"#.utf8),
                        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            switch starter {
            case .foregroundRefresh: model.apiMonitor.refresh()
            case .foregroundReplacement: model.apiMonitor.saveKey("sess-test-replacement", kind: .billingSession)
            case .wake: break
            }

            let wake = Task { await model.refreshLiveActivityInBackground() }
            while quotaChecks.value == 0 || requests.value == 0 { try? await Task.sleep(for: .milliseconds(2)) }
            // The wake waits for the request only after its quota check.
            try? await Task.sleep(for: .milliseconds(50))
            wake.cancel()
            #expect(await wake.value == false)

            #expect(cancelled.value == (starter == .wake ? 1 : 0), "\(starter)")
            #expect(model.apiMonitor.isRefreshing == (starter != .wake), "\(starter)")
            #expect((model.apiMonitor.lastTriedAt == nil) == (starter != .foregroundRefresh), "\(starter)")
            released.increment()
            await model.apiMonitor.waitForPendingRequest()
            #expect(requests.value == 1)
            #expect(quotaChecks.value == 1)
            #expect(model.apiMonitor.balance?.remainingUSD == (starter == .wake ? nil : 7.5), "\(starter)")
            #expect(saved.value == (starter == .foregroundReplacement ? 1 : 0))
            if starter == .foregroundReplacement { #expect(model.apiMonitor.billingSignIn == .succeeded) }
        }
    }

    @Test func refreshIntervalReachesTheWidgetsAsTheirAgeLimit() async {
        let defaults = UserDefaults(suiteName: "WidgetAgeLimit.\(UUID().uuidString)")!
        let widgets = WidgetRecorder(installed: true)
        let model = makeBalanceModel(widgets: widgets, consent: false, defaults: defaults) { _ in
            throw OpenAIAPIError.unavailable
        }
        model.refreshIntervalDidChange()
        #expect(widgets.last?.effectiveAgeLimit == 1_800.0)

        defaults.set(3_600, forKey: CodexiOSSettingsKeys.refreshIntervalSeconds)
        model.refreshIntervalDidChange()
        #expect(widgets.last?.effectiveAgeLimit == 7_200.0)
    }

    private func makeBalanceModel(
        widgets: WidgetRecorder, consent: Bool, defaults: UserDefaults? = nil,
        persist: @escaping (OpenAIAPICredential) -> Void = { _ in },
        outcome: @escaping @Sendable () -> CodexiOSSnapshotOutcome = { .signedOut },
        load: @escaping () throws -> OpenAIAPICredential? = { .init(key: "sess-test-widget-only", kind: .billingSession) },
        clock: @escaping () -> Date = Date.init,
        transport: @escaping OpenAIAPIClient.Transport
    ) -> CodexiOSModel {
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: transport), load: load,
            persist: persist, delete: {}, loadConsent: { consent }, persistConsent: { _ in }, clock: clock)
        return CodexiOSModel.forTests(service: StubCodexiOSService(outcomeHandler: { outcome() }),
            defaults: defaults ?? UserDefaults(suiteName: "BalanceWidget.\(UUID().uuidString)")!,
            historyStore: CodexUsageHistoryStore(fileURL: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")),
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(), pushRegistrationManager: WidgetWakeRegistration(),
            widgetPublisher: widgets, apiMonitor: api, openURLAction: { _ in true }, copyTextAction: { _ in })
    }

    /// The widget follows a change of the API monitor in a later turn of the main actor.
    private func publishesAPIReading(_ widgets: WidgetRecorder, amount: Decimal?, stale: Bool) async {
        let deadline = Date().addingTimeInterval(3)
        while widgets.last?.apiRemainingUSD != amount || widgets.last?.apiStale != stale, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(widgets.last?.apiRemainingUSD == amount)
        #expect(widgets.last?.apiStale == stale)
    }
}

private actor WidgetOutcomeSequence {
    private var outcomes: [CodexiOSSnapshotOutcome]
    init(_ outcomes: [CodexiOSSnapshotOutcome]) { self.outcomes = outcomes }
    func next() -> CodexiOSSnapshotOutcome { outcomes.removeFirst() }
}

@MainActor private final class WidgetRecorder: CodexiOSWidgetPublishing {
    let installed: Bool
    let kinds: Set<String>
    var last: MonitoringWidgetSnapshot?
    var published: [MonitoringWidgetSnapshot] = []
    var onPublish: (() -> Void)?
    var clearCount = 0
    init(installed: Bool, kinds: Set<String> = [MonitoringWidgetStore.quotaKind, MonitoringWidgetStore.apiKind]) {
        self.installed = installed
        self.kinds = kinds
    }
    func publish(_ value: MonitoringWidgetSnapshot) {
        last = value; published.append(value)
        let callback = onPublish; onPublish = nil; callback?()
    }
    func clear() { last = .empty; clearCount += 1 }
    func hasInstalledWidgets() async -> Bool { installed }
    func installedWidgetKinds() async -> Set<String> { installed ? kinds : [] }
    func currentSnapshot() -> MonitoringWidgetSnapshot? { last }
}

/// Holds at most one request, as the system does.
@MainActor private final class PendingWakeScheduler: CodexiOSBackgroundRefreshScheduling {
    private(set) var isPending = false
    func schedule(cadence: TimeInterval) { isPending = true }
    func cancel() { isPending = false }
}

@MainActor private final class WidgetWakeRegistration: CodexiOSPushRegistering {
    var disableCount = 0
    func enable() async {}
    func disable() async { disableCount += 1 }
    func didRegister(deviceToken: Data) async {}
}
