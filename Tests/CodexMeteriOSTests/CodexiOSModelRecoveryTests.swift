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

    /// Storage fails once at launch while a code of an earlier run is still waiting.
    func testTryAgainResumesTheCodeThatStorageCouldNotReadAtLaunch() async {
        let recovery = RecoveryReplies([.failure(unreadable), .success(waitingCode)])
        let service = recoveryService(recovery)
        let model = makeModel(service, makeDefaults())
        await model.start()
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertFalse(model.hasPendingSignIn)

        await model.refresh()
        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertEqual(model.flowID, waitingCode.flowID)
        XCTAssertEqual(model.deviceCode, waitingCode.userCode)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isRefreshing)
        let (checks, polls) = (await service.fetchCallCount(), await service.pollCallCount())
        XCTAssertEqual(checks, 0, "The quota check would report signed out.")
        XCTAssertEqual(polls, 1)
    }

    /// The person approved the code in the browser before the second try.
    func testACodeApprovedBeforeTheSecondTryLoadsTheQuota() async {
        let loaded = reading(used: 20)
        let service = recoveryService(
            RecoveryReplies([.failure(unreadable), .success(waitingCode)]), outcome: .loaded(loaded), poll: .signedIn)
        let model = makeModel(service, makeDefaults())
        await model.start()
        await model.refresh()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.snapshot, loaded)
        XCTAssertFalse(model.hasPendingSignIn)
        XCTAssertFalse(model.isRefreshing)
        let (checks, polls) = (await service.fetchCallCount(), await service.pollCallCount())
        XCTAssertEqual(polls, 1, "The code that was waiting has to finish this sign-in.")
        XCTAssertEqual(checks, 1)
    }

    func testEveryTryReadsTheCodeUntilStorageAnswers() async {
        let recovery = RecoveryReplies([.failure(unreadable), .failure(unreadable), .success(waitingCode)])
        let service = recoveryService(recovery)
        let model = makeModel(service, makeDefaults())
        await model.start()
        await model.refresh()
        XCTAssertEqual(model.liveAccountState, .unavailable, "Nothing says yet that the person is signed out.")
        XCTAssertEqual(model.errorMessage, unreadable.localizedDescription)
        await model.refresh()
        XCTAssertEqual(model.flowID, waitingCode.flowID)
        let checks = await service.fetchCallCount()
        XCTAssertEqual(checks, 0)
    }

    func testACodeThatExpiredBeforeTheSecondTryIsNamed() async {
        let recovery = RecoveryReplies([.failure(unreadable), .failure(.signInExpired)])
        let service = recoveryService(recovery)
        let model = makeModel(service, makeDefaults())
        await model.start()
        await model.refresh()
        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertEqual(model.signInApproval, .expired)
        XCTAssertNil(model.errorMessage)
        let checks = await service.fetchCallCount()
        XCTAssertEqual(checks, 0)
        await model.refresh()
        let reads = await recovery.reads
        XCTAssertEqual(reads, 2, "The answer is known.")
    }

    func testWithoutAWaitingCodeTheSecondTryChecksTheQuota() async {
        let recovery = RecoveryReplies([.failure(unreadable), .success(nil)])
        let service = recoveryService(recovery)
        let model = makeModel(service, makeDefaults())
        await model.start()
        await model.refresh()
        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertNil(model.errorMessage)
        await model.refresh()
        let (checks, reads) = (await service.fetchCallCount(), await recovery.reads)
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(reads, 2, "The answer is known.")
    }

    /// The sign-in is saved, but the leftovers of its code stay unreadable.
    func testASavedSignInDoesNotWaitForItsOldCode() async {
        let loaded = reading(used: 20)
        let service = recoveryService(
            RecoveryReplies([.failure(unreadable), .failure(unreadable)]), outcome: .loaded(loaded), account: loaded.account)
        let model = makeModel(service, makeDefaults())
        await model.start()
        XCTAssertEqual(model.liveAccountState, .unavailable)
        await model.refresh()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.snapshot, loaded)
    }

    /// Once a saved sign-in was found, later checks are about the quota only, also when it cannot be read any more.
    func testAFoundSignInEndsTheSearchForTheCode() async {
        let service = FailingRecoveryService(reading(used: 20))
        let model = makeModel(service, makeDefaults())
        await model.start()
        await model.refresh()
        XCTAssertTrue(model.isSignedIn)

        await service.hideAccount()
        await model.refresh()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.canAutoRefresh)
        let (checks, recoveries) = (await service.checks, await service.recoveries)
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(recoveries, 1, "Only the launch looked for a code.")
    }

    /// A wake may find the code, but only the open app asks whether it was approved.
    func testABackgroundWakeFindsTheCodeWithoutCheckingIt() async {
        let service = recoveryService(RecoveryReplies([.failure(unreadable), .success(waitingCode)]))
        // A quota widget with a held reading still needs this wake while the sign-in is unreadable.
        let model = makeModel(service, makeDefaults(), heldQuota: reading(used: 20))
        await model.start()
        _ = await model.refreshLiveActivityInBackground(refreshAPIWidgets: false)
        XCTAssertTrue(model.hasPendingSignIn)
        let (checks, polls) = (await service.fetchCallCount(), await service.pollCallCount())
        XCTAssertEqual(checks, 0)
        XCTAssertEqual(polls, 0)
    }

    func testAStorageFailureAtLaunchIsTriedAgainWithoutATap() async {
        let recovery = RecoveryReplies([.failure(unreadable), .success(waitingCode)])
        let service = recoveryService(recovery)
        let clock = SteppedTestClock(start)
        let scheduler = StubBackgroundRefreshScheduler()
        let model = makeModel(service, makeDefaults(), clock: clock, scheduler: scheduler)
        await model.start()
        XCTAssertFalse(model.isRefreshDue(interval: 300), "The next try waits for a minute.")
        let wakes = scheduler.scheduledCadences.count
        await model.handleSceneDidBecomeActive(autoCheckSignInOnReturn: false, refreshWhenActive: false)
        XCTAssertEqual(scheduler.cancelCount, 0, "The quota widget lost its wake.")
        XCTAssertGreaterThan(scheduler.scheduledCadences.count, wakes)

        clock.date += 61
        XCTAssertTrue(model.isRefreshDue(interval: 300))
        await model.refreshDueSources()
        XCTAssertEqual(model.flowID, waitingCode.flowID)
        let (checks, polls) = (await service.fetchCallCount(), await service.pollCallCount())
        XCTAssertEqual(checks, 0, "The quota check would report signed out.")
        XCTAssertEqual(polls, 1)
    }

    /// The launch must not use up the report, which the store hands out only once.
    func testADamagedHistoryIsStillReportedAfterTheFirstCheck() async throws {
        let url = URL.temporaryDirectory.appendingPathComponent("recovery-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("damaged"))
        }
        try Data("damaged".utf8).write(to: url)
        let loaded = reading(used: 20)
        let model = makeModel(
            ScriptedService([.loaded(loaded)], account: loaded.account), makeDefaults(),
            history: CodexUsageHistoryStore(fileURL: url))
        await model.start()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertNotNil(model.usageHistoryFailure, "The message is gone after one request.")
    }

    /// Each of these ends the sign-in that could not be read, so a later check must not bring it back.
    func testPreviewResetAndSignOutEndTheUnreadCode() async {
        for change in AccountChange.allCases {
            let recovery = RecoveryReplies([.failure(unreadable), .success(waitingCode)])
            let model = makeModel(recoveryService(recovery), makeDefaults())
            await model.start()
            await change.apply(to: model)
            if change == .preview { model.disablePreviewMode() }
            await waitUntil { model.isLiveActivityTransitioning == false }
            await model.refresh()
            let reads = await recovery.reads
            XCTAssertEqual(reads, 1, "\(change)")
            XCTAssertFalse(model.hasPendingSignIn, "\(change)")
        }
    }

    /// The same three while the second try is still reading.
    func testPreviewResetAndSignOutWinOverASecondTryThatIsStillReading() async {
        for change in AccountChange.allCases {
            let gate = LiveActivityCallGate()
            let recovery = RecoveryReplies([.failure(unreadable), .success(waitingCode)], secondReadWaitsFor: gate)
            let service = recoveryService(recovery)
            let model = makeModel(service, makeDefaults())
            await model.start()
            let retry = Task { await model.refresh() }
            await waitUntil { await recovery.reads == 2 }
            await change.apply(to: model)
            await gate.release()
            await retry.value
            XCTAssertFalse(model.hasPendingSignIn, "\(change)")
            XCTAssertNil(model.deviceCode, "\(change)")
            XCTAssertEqual(model.previewModeEnabled, change == .preview)
            let polls = await service.pollCallCount()
            XCTAssertEqual(polls, 0, "\(change)")
        }
    }

    /// iOS still asks for permission when the person resets the app, and gets its answer afterwards.
    func testAPermissionAnswerAfterAResetLeavesRemindersUnset() async {
        for answer in [CodexNotificationAuthorizationState.authorized, .denied] {
            let defaults = makeDefaults()
            let center = HeldPermissionCenter()
            let model = makeModel(recoveryService(RecoveryReplies([])), defaults, center: center)
            let change = Task { await model.setQuotaNotificationsEnabled(true) }
            await waitUntil { center.waiting == 1 }
            await model.resetApp()
            center.answer(answer)
            await change.value
            XCTAssertFalse(model.quotaNotificationsEnabled, "\(answer)")
            XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled), "\(answer)")

            let fresh = Task { await model.setQuotaNotificationsEnabled(true) }
            await waitUntil { center.waiting == 1 }
            center.answer(.authorized)
            await fresh.value
            XCTAssertTrue(model.quotaNotificationsEnabled, "\(answer)")
            XCTAssertTrue(defaults.bool(forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled), "\(answer)")
        }
    }

    /// The first account asked for reminders; after a reset the second one signs in before iOS answers.
    func testAPermissionAnswerForAnEarlierAccountPlansNothingForTheNext() async {
        let defaults = makeDefaults()
        let center = HeldPermissionCenter()
        let next = reading(used: 92, email: "next@example.invalid")
        let model = makeModel(ScriptedService([.loaded(reading(used: 80)), .loaded(next)]), defaults, center: center)
        await model.refresh()
        let change = Task { await model.setQuotaNotificationsEnabled(true) }
        await waitUntil { center.waiting == 1 }
        await model.resetApp()
        await model.refresh()
        XCTAssertEqual(model.snapshot, next)

        center.answer(.authorized)
        await change.value
        XCTAssertTrue(center.added.isEmpty)
        XCTAssertFalse(model.quotaNotificationsEnabled)
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled))
    }

    /// The person chooses again after the reset, before iOS has answered the first request.
    func testTheAnswerBeforeAResetDoesNotDecideTheChoiceAfterIt() async {
        let defaults = makeDefaults()
        let center = HeldPermissionCenter()
        let model = makeModel(recoveryService(RecoveryReplies([])), defaults, center: center)
        let old = Task { await model.setQuotaNotificationsEnabled(true) }
        await waitUntil { center.waiting == 1 }
        await model.resetApp()
        XCTAssertFalse(model.isUpdatingQuotaNotifications)
        let fresh = Task { await model.setQuotaNotificationsEnabled(true) }
        await waitUntil { center.waiting == 2 }

        center.answer(.authorized)
        await old.value
        XCTAssertTrue(model.isUpdatingQuotaNotifications, "The second request still waits.")
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled))

        center.answer(.authorized)
        await fresh.value
        XCTAssertTrue(model.quotaNotificationsEnabled)
        XCTAssertFalse(model.isUpdatingQuotaNotifications)
    }

    func testRemindersCannotBeTurnedOnWhileAResetRuns() async {
        let defaults = makeDefaults()
        let center = RecordingNotificationCenter()
        let gate = LiveActivityCallGate()
        let service = StubCodexiOSService(signOutHandler: { await gate.wait() })
        let model = makeModel(service, defaults, center: center)
        let reset = Task { await model.resetApp() }
        await waitUntil { await service.signOutCallCount() == 1 }
        await model.setQuotaNotificationsEnabled(true)
        XCTAssertEqual(center.statusChecks, 0)
        await gate.release()
        await reset.value
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled))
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

    private let unreadable = CodexiOSError.secureStoreFailure("Could not read the saved sign-in.")
    private let waitingCode = CodexiOSDeviceAuthStart(
        flowID: String(repeating: "f", count: 43), verificationURL: CodexiOSService.verificationURL, userCode: "ABCD-1234")

    /// A new sign-in fails the test, because the waiting code has to be used.
    private func recoveryService(
        _ recovery: RecoveryReplies, outcome: CodexiOSSnapshotOutcome = .signedOut,
        poll: CodexiOSPollResult = .pending("Still waiting."), account: CodexAccount? = nil
    ) -> StubCodexiOSService {
        StubCodexiOSService(
            outcomeHandler: { outcome },
            beginHandler: {
                XCTFail("A new sign-in was started.")
                throw CodexiOSError.notSignedIn
            },
            pollHandler: { _ in poll }, recoverHandler: { try await recovery.next() }, storedAccount: account)
    }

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
        api: OpenAIMonitorModel? = nil, clock: SteppedTestClock? = nil, heldQuota: CodexSnapshot? = nil,
        scheduler: StubBackgroundRefreshScheduler? = nil
    ) -> CodexiOSModel {
        CodexiOSModel.forTests(
            service: service, defaults: defaults, historyStore: history ?? makeHistory(),
            liveActivityManager: IdleActivity(), backgroundRefreshScheduler: scheduler ?? StubBackgroundRefreshScheduler(),
            pushRegistrationManager: IdlePush(), widgetPublisher: IdleWidgets(heldQuota: heldQuota), notificationCenter: center,
            apiMonitor: api ?? OpenAIMonitorModel(
                load: { nil }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in }),
            openURLAction: { _ in true }, copyTextAction: { _ in }, now: { clock?.date ?? Date() })
    }
    private func makeHistory() -> CodexUsageHistoryStore {
        CodexUsageHistoryStore(fileURL: URL.temporaryDirectory.appendingPathComponent("recovery-\(UUID().uuidString).json"))
    }
    private func makeDefaults() -> UserDefaults { UserDefaults(suiteName: "ModelRecovery.\(UUID().uuidString)")! }
    private func reading(used: Double, at date: Date? = nil, email: String = "person@example.invalid") -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: date ?? start, executablePath: "Codexex iOS",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "plus"),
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

/// Answers each read of the saved code with the next reply, and the last reply after that.
private actor RecoveryReplies {
    private let replies: [Result<CodexiOSDeviceAuthStart?, CodexiOSError>]
    private let gate: LiveActivityCallGate?
    private(set) var reads = 0
    init(_ replies: [Result<CodexiOSDeviceAuthStart?, CodexiOSError>], secondReadWaitsFor gate: LiveActivityCallGate? = nil) {
        self.replies = replies
        self.gate = gate
    }
    func next() async throws -> CodexiOSDeviceAuthStart? {
        reads += 1
        let read = reads
        if read == 2 { await gate?.wait() }
        return try replies.isEmpty ? nil : replies[min(read, replies.count) - 1].get()
    }
}

/// The code can never be read. The sign-in is saved, until the test hides it.
private actor FailingRecoveryService: CodexiOSServiceProtocol {
    private let reading: CodexSnapshot
    private var showsAccount = true
    private(set) var checks = 0
    private(set) var recoveries = 0
    init(_ reading: CodexSnapshot) { self.reading = reading }
    func hideAccount() { showsAccount = false }
    func savedAccount() async -> CodexAccount? { showsAccount ? reading.account : nil }
    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome {
        checks += 1
        return .loaded(reading)
    }
    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart? {
        recoveries += 1
        throw CodexiOSError.secureStoreFailure("Could not read the saved sign-in.")
    }
    func beginSignIn() async throws -> CodexiOSDeviceAuthStart { throw CodexiOSError.notSignedIn }
    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult { .pending("Waiting.") }
    func cancelSignIn() async throws {}
    func signOut() async throws {}
}

private enum AccountChange: CaseIterable {
    case preview, reset, signOut
    @MainActor func apply(to model: CodexiOSModel) async {
        switch self {
        case .preview: model.enablePreviewMode()
        case .reset: await model.resetApp()
        case .signOut: await model.signOut()
        }
    }
}

/// Keeps each permission request waiting until the test answers the oldest one.
@MainActor private final class HeldPermissionCenter: CodexiOSNotificationCenter {
    private var requests: [CheckedContinuation<CodexNotificationAuthorizationState, Never>] = []
    private var state = CodexNotificationAuthorizationState.notDetermined
    private(set) var added: [CodexiOSNotificationRequest] = []
    var waiting: Int { requests.count }
    func answer(_ state: CodexNotificationAuthorizationState) {
        self.state = state
        guard requests.isEmpty == false else { return XCTFail("No permission request is waiting.") }
        requests.removeFirst().resume(returning: state)
    }
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        guard requestIfNeeded else { return state }
        return await withCheckedContinuation { requests.append($0) }
    }
    func add(_ request: CodexiOSNotificationRequest) async -> Bool {
        added.append(request)
        return true
    }
    func removePending(identifiers: [String]) {}
    func removeDelivered(identifiers: [String]) {}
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
    private var held: MonitoringWidgetSnapshot?
    init(heldQuota: CodexSnapshot? = nil) {
        held = heldQuota.map { MonitoringWidgetSnapshot(snapshot: $0, quotaStale: true) }
    }
    func currentSnapshot() -> MonitoringWidgetSnapshot? { held }
    func publish(_ value: MonitoringWidgetSnapshot) {}
    func clear() {}
    func hasInstalledWidgets() async -> Bool { true }
}
@MainActor private final class IdlePush: CodexiOSPushRegistering {
    func enable() async {}
    func disable() async {}
    func didRegister(deviceToken: Data) async {}
}
