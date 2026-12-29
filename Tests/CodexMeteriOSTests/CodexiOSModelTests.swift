import ActivityKit
import XCTest
import CodexMeterCore
@testable import Codexex

@MainActor
private final class RecordingWakeRegistration: CodexiOSPushRegistering {
    private(set) var enableCount = 0
    private(set) var disableCount = 0
    private let relay: LiveActivityCallGate?
    /// `relay` keeps a removal waiting for its answer.
    init(relay: LiveActivityCallGate? = nil) { self.relay = relay }
    func enable() async { enableCount += 1 }
    func disable() async {
        disableCount += 1
        await relay?.wait()
    }
    func didRegister(deviceToken: Data) async {}
}

@MainActor
final class CodexiOSModelTests: XCTestCase {
    func testPreviewDataUsesPlusTierForFiveHourPresentation() {
        let snapshot = CodexiOSPreviewData.snapshot(now: Date(timeIntervalSince1970: 1_800_000_000))

        XCTAssertEqual(snapshot.account.displayPlan, "Plus")
        XCTAssertTrue(snapshot.showsFiveHourLimit)
    }

    func testPreviewDataUsesProTierForWeeklyPresentation() {
        let snapshot = CodexiOSPreviewData.snapshot(
            now: Date(timeIntervalSince1970: 1_800_000_000),
            planType: "PRO"
        )

        XCTAssertEqual(snapshot.account.displayPlan, "Pro 200")
        XCTAssertFalse(snapshot.showsFiveHourLimit)
        XCTAssertNil(snapshot.codexLimit?.fiveHourWindow)
        XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.percentText(.left), "32%")
    }

    func testProAccountShowsReportedFiveHourWindow() {
        let preview = CodexiOSPreviewData.snapshot(now: Date(timeIntervalSince1970: 1_800_000_000))
        let snapshot = CodexSnapshot(
            capturedAt: preview.capturedAt,
            executablePath: preview.executablePath,
            account: CodexAccount(authType: "chatgpt", email: nil, planType: "PRO"),
            limits: preview.limits
        )

        XCTAssertTrue(snapshot.showsFiveHourLimit)
        XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.windowDurationMinutes, 300)
        XCTAssertNotNil(snapshot.codexLimit?.weeklyWindow)
    }

    func testIOSHistoryModesExcludeCycle() {
        XCTAssertEqual(CodexiOSHistoryMode.allCases.map(\.title), ["Peaks", "Month"])
        XCTAssertNil(CodexiOSHistoryMode(rawValue: "thisCycle"))
    }

    func testModelStartsByCheckingSavedAccount() {
        let model = CodexiOSModel.forTests()

        XCTAssertTrue(model.isCheckingSavedAccount)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.statusMessage, "Checking saved account.")
    }

    func testStoredPreviewModeIsSeededBeforeAsynchronousStart() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)

        let model = CodexiOSModel.forTests(defaults: defaults)

        XCTAssertTrue(model.previewModeEnabled)
        XCTAssertNotNil(model.snapshot)
        XCTAssertNotNil(model.lastUpdatedAt)
        XCTAssertFalse(model.usageHistory.isEmpty)
        XCTAssertEqual(model.statusMessage, "Preview mode is active.")
    }

    func testExpiredPendingSignInOnLaunchReturnsToSignedOutRecovery() async {
        let service = StubCodexiOSService(
            recoverHandler: { throw CodexiOSError.signInExpired }
        )
        let model = CodexiOSModel.forTests(service: service)

        await model.start()
        let fetchCount = await service.fetchCallCount()

        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.canAutoRefresh)
        XCTAssertEqual(model.statusMessage, "Sign-in code expired. Start again.")
        XCTAssertEqual(fetchCount, 0)
    }

    func testSignedInLaunchCompletesWithoutSignedOutInterimState() async {
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) })
        let model = CodexiOSModel.forTests(service: service)

        XCTAssertTrue(model.isCheckingSavedAccount)

        await model.start()

        XCTAssertFalse(model.isCheckingSavedAccount)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertNotNil(model.snapshot)
        XCTAssertEqual(model.statusMessage, "Signed in.")
    }

    func testSignedOutLaunchOnlyShowsSignedOutAfterCheckFinishes() async {
        let service = StubCodexiOSService(outcomeHandler: { .signedOut })
        let model = CodexiOSModel.forTests(service: service)

        await model.start()

        XCTAssertFalse(model.isCheckingSavedAccount)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.hasCompletedOnboarding)
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.statusMessage, "Sign in with ChatGPT to read your Codex quota.")
    }

    func testPreviewModeSkipsLiveRefreshOnStart() async {
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) })
        let defaults = makeDefaults()
        let model = CodexiOSModel.forTests(service: service, defaults: defaults)

        model.enablePreviewMode()
        await model.start()
        let fetchCount = await service.fetchCallCount()

        XCTAssertNotNil(model.snapshot)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertTrue(defaults.bool(forKey: CodexiOSSettingsKeys.hasCompletedOnboarding))
        XCTAssertTrue(defaults.bool(forKey: CodexiOSSettingsKeys.previewModeEnabled))
        XCTAssertEqual(fetchCount, 0)
    }

    func testSceneReturnChecksPendingSignInAndCompletesOnboarding() async {
        let url = URL(string: "https://auth.openai.com/codex/device")!
        let recorder = URLRecorder()
        let copyRecorder = CopyRecorder()
        let service = StubCodexiOSService(
            outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) },
            beginHandler: {
                CodexiOSDeviceAuthStart(flowID: "flow-1", verificationURL: url, userCode: "ABCD-1234")
            },
            pollHandler: { _ in
                .signedIn
            }
        )
        let model = CodexiOSModel.forTests(
            service: service,
            openURLAction: { url in
                await recorder.record(url)
                return true
            },
            copyTextAction: { text in
                copyRecorder.record(text)
            }
        )

        await model.beginSignIn()
        let openedURLs = await recorder.urls()
        let copiedValues = copyRecorder.values
        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertEqual(model.deviceCode, "ABCD-1234")
        XCTAssertTrue(model.isSignInCodePresented)
        XCTAssertEqual(model.signInApproval, .waiting)
        XCTAssertEqual(copiedValues, [])
        XCTAssertEqual(openedURLs, [], "Safari must not open before the person has seen the code.")
        XCTAssertFalse(model.hasOpenedSignInPage)

        // "Not now" only closes the code, so opening the browser stays the next step.
        model.isSignInCodePresented = false
        XCTAssertFalse(model.hasOpenedSignInPage)

        await model.copyCodeAndOpenSignInPage()
        let openedSignInURLs = await recorder.urls()
        XCTAssertEqual(copyRecorder.values, ["ABCD-1234"])
        XCTAssertEqual(openedSignInURLs, [url])
        XCTAssertFalse(model.isSignInCodePresented)
        XCTAssertTrue(model.hasOpenedSignInPage)
        XCTAssertEqual(model.statusMessage, "Safari opened. Enter the device code to continue.")

        await model.handleSceneDidBecomeActive(
            autoCheckSignInOnReturn: true,
            refreshWhenActive: false
        )
        let pollCount = await service.pollCallCount()
        let fetchCount = await service.fetchCallCount()

        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertFalse(model.hasPendingSignIn)
        XCTAssertFalse(model.hasOpenedSignInPage)
        XCTAssertNotNil(model.snapshot)
        XCTAssertEqual(pollCount, 1)
        XCTAssertEqual(fetchCount, 1)
    }

    func testSignInAfterLeavingPreviewShowsAndCopiesDeviceCode() async {
        let url = URL(string: "https://auth.openai.com/codex/device")!
        let copyRecorder = CopyRecorder()
        let service = StubCodexiOSService(
            beginHandler: {
                CodexiOSDeviceAuthStart(flowID: "flow-2", verificationURL: url, userCode: "WXYZ-9876")
            }
        )
        let model = CodexiOSModel.forTests(
            service: service,
            copyTextAction: { text in
                copyRecorder.record(text)
            }
        )

        model.enablePreviewMode()
        model.disablePreviewMode()
        await model.beginSignIn()

        XCTAssertFalse(model.previewModeEnabled)
        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertEqual(model.deviceCode, "WXYZ-9876")
        XCTAssertTrue(model.isSignInCodePresented)
        XCTAssertEqual(copyRecorder.values, [])
        XCTAssertEqual(model.statusMessage, "Copy the code, then open your browser to enter it.")
    }

    func testColdStartShowsLastReadingOfSavedAccountUntilTheCheckEnds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: root.appendingPathComponent("usage-history.json"))
        // Stored check times keep whole seconds.
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let earlier = makePeriodSnapshot(
            capturedAt: now.addingTimeInterval(-7_200),
            fiveHour: fiveHourWindow(used: 10, resetsAt: now.addingTimeInterval(-3_700)),
            weekly: weeklyWindow(used: 12, resetsAt: now.addingTimeInterval(3 * 86_400))
        )
        // Nothing used in one period and a third in the other, so that neither can stand in for the other.
        let last = makePeriodSnapshot(
            capturedAt: now.addingTimeInterval(-3_600),
            fiveHour: fiveHourWindow(used: 0, resetsAt: now.addingTimeInterval(5_400)),
            weekly: weeklyWindow(used: 34, resetsAt: now.addingTimeInterval(3 * 86_400))
        )
        let otherAccount = makePeriodSnapshot(
            capturedAt: now.addingTimeInterval(-60),
            fiveHour: fiveHourWindow(used: 90, resetsAt: now.addingTimeInterval(600)),
            weekly: weeklyWindow(used: 95, resetsAt: now.addingTimeInterval(86_400)),
            email: "history-b@example.test"
        )
        for snapshot in [earlier, last, otherAccount] { _ = await history.append(snapshot: snapshot) }
        let gate = SnapshotFetchGate()
        let service = StubCodexiOSService(outcomeHandler: { await gate.wait() }, storedAccount: last.account)
        let model = CodexiOSModel.forTests(service: service, historyStore: history)
        XCTAssertTrue(CodexiOSShellView.showsLaunchLoading(for: model, hasCompletedOnboarding: true))

        let start = Task { @MainActor in await model.start() }
        await waitUntil { await service.fetchCallCount() > 0 }

        XCTAssertTrue(model.isCheckingSavedAccount)
        XCTAssertFalse(CodexiOSShellView.showsLaunchLoading(for: model, hasCompletedOnboarding: true))
        XCTAssertTrue(CodexiOSShellView.showsLaunchLoading(for: model, hasCompletedOnboarding: false))
        XCTAssertNotEqual(last.accountScope, otherAccount.accountScope)
        XCTAssertEqual(model.activeAccountScope, last.accountScope)
        XCTAssertEqual(model.snapshot?.accountScope, last.accountScope)
        XCTAssertEqual(model.snapshot?.capturedAt, last.capturedAt)
        XCTAssertEqual(model.lastUpdatedAt, last.capturedAt)
        XCTAssertEqual(model.snapshot?.codexLimit?.fiveHourWindow, last.codexLimit?.primary)
        XCTAssertEqual(model.snapshot?.codexLimit?.weeklyWindow, last.codexLimit?.secondary)
        XCTAssertEqual(model.usageHistory.map { $0.fiveHour?.usedPercent }, [10, 0])
        XCTAssertEqual(model.usageHistory.map { $0.weekly?.usedPercent }, [12, 34])

        let fresh = makeHistorySnapshot(capturedAt: now, usedPercent: 41)
        await gate.release(snapshot: fresh)
        await start.value

        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.snapshot, fresh)
        XCTAssertEqual(model.lastUpdatedAt, fresh.capturedAt)
    }

    func testColdStartKeepsAMissingOrEndedPeriodApartFromTheOtherOne() async {
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let fiveHour = fiveHourWindow(used: 0, resetsAt: now.addingTimeInterval(5_400))
        let weekly = weeklyWindow(used: 34, resetsAt: now.addingTimeInterval(3 * 86_400))
        let ended = fiveHourWindow(used: 7, resetsAt: now.addingTimeInterval(-600))
        let cases: [(name: String, fiveHour: CodexQuotaWindow?, weekly: CodexQuotaWindow?)] = [
            ("no 5-hour period", nil, weekly), ("no weekly period", fiveHour, nil), ("5-hour reset passed", ended, weekly)
        ]
        for stored in cases {
            let last = makePeriodSnapshot(
                capturedAt: now.addingTimeInterval(-3_600), fiveHour: stored.fiveHour, weekly: stored.weekly
            )
            await holdingTheLaunchCheck(stored: last, account: last.account) { model in
                XCTAssertEqual(model.activeAccountScope, last.accountScope, stored.name)
                XCTAssertEqual(model.lastUpdatedAt, last.capturedAt, stored.name)
                // A missing period stays missing, and one that has ended keeps its amount and its own reset.
                XCTAssertEqual(model.snapshot?.codexLimit?.fiveHourWindow, stored.fiveHour, stored.name)
                XCTAssertEqual(model.snapshot?.codexLimit?.weeklyWindow, stored.weekly, stored.name)
            }
        }
        XCTAssertEqual(CodexiOSResetDashboardView.resetText(for: ended.resetsAt, now: now), CodexTimeText.resetPassed)
        XCTAssertNotEqual(CodexiOSResetDashboardView.resetText(for: weekly.resetsAt, now: now), CodexTimeText.resetPassed)
    }

    func testColdStartShowsNothingOfAnotherAccountWhileTheCheckRuns() async {
        let stored = makeHistorySnapshot(capturedAt: Date(), usedPercent: 34)
        let saved = CodexAccount(authType: "chatgpt", email: "history-b@example.test", planType: "pro")
        await holdingTheLaunchCheck(stored: stored, account: saved) { model in
            XCTAssertEqual(model.activeAccountScope, CodexAccountScope(account: saved))
            XCTAssertNil(model.snapshot)
            XCTAssertNil(model.lastUpdatedAt)
            XCTAssertTrue(model.usageHistory.isEmpty)
            XCTAssertTrue(CodexiOSShellView.showsLaunchLoading(for: model, hasCompletedOnboarding: true))
        }
    }

    func testOfflineColdStartKeepsLastReadingWithoutRepublishingIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: root.appendingPathComponent("usage-history.json"))
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        // The reset has passed since the last check.
        let last = makeHistorySnapshot(
            capturedAt: now.addingTimeInterval(-3_600), usedPercent: 34, resetsAt: now.addingTimeInterval(-600)
        )
        _ = await history.append(snapshot: last)
        let liveActivity = StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        let widgets = ColdStartWidgetRecorder()
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(
                outcomeHandler: {
                    .unavailable(message: "No internet connection.", hasStoredCredentials: true, retry: .immediate)
                },
                storedAccount: last.account
            ),
            historyStore: history,
            liveActivityManager: liveActivity,
            widgetPublisher: widgets
        )

        await model.start()

        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertEqual(model.errorMessage, "No internet connection.")
        XCTAssertEqual(model.lastUpdatedAt, last.capturedAt)
        let weekly = try XCTUnwrap(model.snapshot?.codexLimit?.weeklyWindow)
        XCTAssertEqual(weekly.usedPercent, 34)
        XCTAssertEqual(CodexiOSResetDashboardView.resetText(for: weekly.resetsAt, now: now), CodexTimeText.resetPassed)
        let calls = await liveActivity.recordedCalls()
        // The activity marks its own reading as old; one rebuilt from history must not reach it.
        XCTAssertEqual(calls, [.recover, .redraw(showUsedQuota: false, afterFailure: true)])
        XCTAssertFalse(widgets.updates.isEmpty)
        XCTAssertTrue(widgets.updates.allSatisfy { if case .updated = $0.quota { false } else { true } })
    }

    func testColdStartNeverShowsAnotherAccountsReading() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: root.appendingPathComponent("usage-history.json"))
        _ = await history.append(snapshot: makeHistorySnapshot(capturedAt: Date(), usedPercent: 34))
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(
                outcomeHandler: {
                    .unavailable(message: "No internet connection.", hasStoredCredentials: true, retry: .immediate)
                },
                storedAccount: CodexAccount(authType: "chatgpt", email: "history-b@example.test", planType: "pro")
            ),
            historyStore: history
        )

        await model.start()

        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.lastUpdatedAt)
        XCTAssertTrue(model.usageHistory.isEmpty)
    }

    func testColdStartRemovesLastReadingWhenTheCheckFindsNoSignIn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: root.appendingPathComponent("usage-history.json"))
        let last = makeHistorySnapshot(capturedAt: Date(), usedPercent: 34)
        _ = await history.append(snapshot: last)
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(
                outcomeHandler: { .authExpired("Sign-in expired. Sign in again.") },
                storedAccount: last.account
            ),
            historyStore: history
        )

        await model.start()

        XCTAssertEqual(model.liveAccountState, .authExpired)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.lastUpdatedAt)
        XCTAssertTrue(model.usageHistory.isEmpty)
    }

    func testFirstCheckWithoutAReadingKeepsTheStoredSignIn() async {
        let service = StubCodexiOSService(outcomeHandler: {
            .unavailable(
                message: "OpenAI is rate-limiting requests. Try again soon.",
                hasStoredCredentials: true,
                retry: .immediate
            )
        })
        let model = CodexiOSModel.forTests(service: service)

        await model.refresh()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertEqual(model.statusMessage, "OpenAI is rate-limiting requests. Try again soon.")
        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertNil(model.snapshot)
    }

    func testRequestErrorsDoNotLeakRawResponseBody() async {
        let service = StubCodexiOSService(outcomeHandler: { throw CodexiOSError.requestFailed(500) })
        let model = CodexiOSModel.forTests(service: service)

        await model.refresh()

        XCTAssertEqual(model.errorMessage, "OpenAI is having trouble right now. Try again soon.")
        XCTAssertEqual(model.statusMessage, "OpenAI is having trouble right now. Try again soon.")
        XCTAssertFalse(model.statusMessage.contains("access_token"))
    }

    func testLaunchRecoversExistingActivityAndRefreshUpdatesIt() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel.forTests(
            service: makeSignedInService(),
            liveActivityManager: liveActivity
        )

        await model.start()

        XCTAssertTrue(model.hasCheckedLiveActivityAvailability)
        XCTAssertTrue(model.isLiveActivityAvailable)
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "existing")
        let launchCalls = await liveActivity.recordedCalls()
        XCTAssertEqual(launchCalls, [.recover, .update(showFiveHour: true)])
        let launchReadings = await liveActivity.recordedReadings()
        XCTAssertEqual(launchReadings, model.snapshot.map { [.init($0)] })

        await liveActivity.resetCalls()
        await model.refresh()

        let refreshCalls = await liveActivity.recordedCalls()
        XCTAssertEqual(refreshCalls, [.update(showFiveHour: true)])
        let refreshReadings = await liveActivity.recordedReadings()
        XCTAssertEqual(refreshReadings, model.snapshot.map { [.init($0)] })
        XCTAssertEqual(model.liveActivityID, "existing")
    }

    func testAuthorizationDeniedDoesNotClaimLiveActivityStarted() async {
        let unavailable = CodexiOSLiveActivityRuntimeState(
            isAvailable: false,
            activityID: nil
        )
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: unavailable,
            startState: unavailable
        )
        let model = CodexiOSModel.forTests(
            service: makeSignedInService(),
            liveActivityManager: liveActivity
        )
        await model.start()
        await liveActivity.resetCalls()

        await model.startLiveActivity()

        XCTAssertFalse(model.isLiveActivityAvailable)
        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertNil(model.liveActivityID)
        let startCalls = await liveActivity.recordedCalls()
        XCTAssertEqual(startCalls, [.start(showFiveHour: true)])
        XCTAssertEqual(model.statusMessage, "Live Activities are unavailable on this device.")
    }

    func testRapidStartRequestsAreSerialized() async {
        let startGate = LiveActivityCallGate()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: nil),
            startState: .init(isAvailable: true, activityID: "started"),
            startGate: startGate
        )
        let model = CodexiOSModel.forTests(
            service: makeSignedInService(),
            liveActivityManager: liveActivity
        )
        await model.start()
        await liveActivity.resetCalls()

        let firstStart = Task { @MainActor in
            await model.startLiveActivity()
        }
        await waitUntil { await liveActivity.recordedCalls().contains(.start(showFiveHour: true)) }

        // In its own task: a second start that is let through waits for the first one, which this gate still holds.
        let secondStart = Task { @MainActor in
            await model.startLiveActivity()
        }
        await waitForEnd(of: secondStart)
        await startGate.release()
        await firstStart.value
        await secondStart.value

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.start(showFiveHour: true)])
        let readings = await liveActivity.recordedReadings()
        XCTAssertEqual(readings, model.snapshot.map { [.init($0)] })
        XCTAssertFalse(model.isLiveActivityTransitioning)
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "started")
    }

    func testSuccessfulRefreshUpdatesSameRecoveredActivity() async {
        let now = Date()
        let first = makeHistorySnapshot(capturedAt: now.addingTimeInterval(-60), usedPercent: 20)
        let otherAccount = makeHistorySnapshot(capturedAt: now, usedPercent: 30, email: "history-b@example.test")
        let outcomes = SnapshotOutcomeQueue([.loaded(first), .loaded(otherAccount)])
        let service = StubCodexiOSService(outcomeHandler: { await outcomes.next() })
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "same-id")
        )
        let model = CodexiOSModel.forTests(service: service, liveActivityManager: liveActivity)

        await model.refresh()
        await model.refresh()

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.update(showFiveHour: true), .update(showFiveHour: true)])
        let readings = await liveActivity.recordedReadings()
        XCTAssertEqual(readings, [.init(first), .init(otherAccount)])
        XCTAssertNotEqual(readings.first?.accountScope, readings.last?.accountScope)
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "same-id")
    }

    func testTransientRefreshMarksActivityStaleAndKeepsLastGoodSnapshot() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "same-id")
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { throw CodexiOSError.requestFailed(500) }),
            liveActivityManager: liveActivity
        )
        let lastGood = CodexiOSPreviewData.snapshot()
        model.snapshot = lastGood

        await model.refresh()

        XCTAssertEqual(model.snapshot, lastGood)
        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.markStale(showFiveHour: true)])
        let readings = await liveActivity.recordedReadings()
        XCTAssertEqual(readings, [.init(lastGood)])
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "same-id")
    }

    func testRefreshDiscoveredAuthLossEndsActivity() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .signedOut }),
            liveActivityManager: liveActivity
        )
        model.snapshot = CodexiOSPreviewData.snapshot()

        await model.refresh()

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.stop])
        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertNil(model.snapshot)
    }

    func testExplicitSignOutEndsActivityEvenWhenServiceFails() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(signOutHandler: {
                throw CodexiOSError.requestFailed(500)
            }),
            liveActivityManager: liveActivity
        )

        await model.signOut()

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.stop])
        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertEqual(model.errorMessage, "OpenAI is having trouble right now. Try again soon.")
    }

    func testSignOutDeletesTokensBeforeTheLiveActivityAndTheRelay() async {
        let relay = LiveActivityCallGate()
        let push = RecordingWakeRegistration(relay: relay)
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "running")
        )
        let service = StubCodexiOSService(signOutHandler: {
            let calls = await liveActivity.recordedCalls()
            XCTAssertEqual(calls, [])
        })
        let model = CodexiOSModel.forTests(
            service: service,
            liveActivityManager: liveActivity,
            pushRegistrationManager: push
        )

        let signOut = Task { @MainActor in await model.signOut() }
        await waitUntil { push.disableCount > 0 }
        let signOutCount = await service.signOutCallCount()
        await relay.release()
        await signOut.value

        XCTAssertEqual(signOutCount, 1)
        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.stop])
    }

    func testSlowRelayDoesNotDelayTheFirstQuotaCheck() async {
        let relay = LiveActivityCallGate()
        let push = RecordingWakeRegistration(relay: relay)
        let service = makeSignedInService()
        let model = CodexiOSModel.forTests(service: service, pushRegistrationManager: push)

        let start = Task { @MainActor in await model.start() }
        await waitUntil { await service.fetchCallCount() > 0 }
        let fetchCount = await service.fetchCallCount()
        await relay.release()
        await start.value

        XCTAssertEqual(push.disableCount, 1)
        XCTAssertEqual(fetchCount, 1)
    }

    func testSignOutWinsOverAnInFlightStart() async {
        let startGate = LiveActivityCallGate()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: nil),
            startState: .init(isAvailable: true, activityID: "orphan"),
            startGate: startGate
        )
        let model = CodexiOSModel.forTests(
            service: makeSignedInService(),
            liveActivityManager: liveActivity
        )
        await model.start()
        await liveActivity.resetCalls()

        let startTask = Task { @MainActor in
            await model.startLiveActivity()
        }
        await waitUntil { await liveActivity.recordedCalls().contains(.start(showFiveHour: true)) }
        let signOutTask = Task { @MainActor in
            await model.signOut()
        }
        await waitUntil { model.liveAccountState == .signedOut }
        await startGate.release()
        await startTask.value
        await signOutTask.value

        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertNil(model.liveActivityID)
        XCTAssertEqual(model.liveAccountState, .signedOut)
        let calls = await liveActivity.recordedCalls()
        XCTAssertTrue(calls.contains(.stop))
    }

    /// The start is held before it reaches the serial manager, so the sign-out finishes first and its stop
    /// finds nothing to end. Only the stop of the late start itself can then remove the new activity.
    func testStartThatOutlivesACompletedSignOutStopsItsOwnActivity() async {
        let startGate = LiveActivityCallGate()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: nil),
            startState: .init(isAvailable: true, activityID: "orphan")
        )
        let coordinator = DelayedStartLiveActivityManager(
            manager: CodexiOSLiveActivitySerialManager(manager: liveActivity),
            startGate: startGate
        )
        let push = RecordingWakeRegistration()
        let model = CodexiOSModel.forTests(
            service: makeSignedInService(),
            liveActivityCoordinator: coordinator,
            pushRegistrationManager: push
        )
        await model.start()
        await liveActivity.resetCalls()

        let start = Task { @MainActor in await model.startLiveActivity() }
        await waitUntil { await coordinator.heldStartCount == 1 }
        await model.signOut()
        let callsAtSignOut = await liveActivity.recordedCalls()
        XCTAssertEqual(callsAtSignOut, [.stop])
        XCTAssertEqual(model.statusMessage, "Signed out.")

        await startGate.release()
        await start.value

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.stop, .start(showFiveHour: true), .stop])
        let remaining = await liveActivity.currentState()
        XCTAssertNil(remaining.activityID, "No activity of the signed-out account may stay on the Lock Screen")
        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertNil(model.liveActivityID)
        XCTAssertFalse(model.isLiveActivityTransitioning)
        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertEqual(model.statusMessage, "Signed out.")
        XCTAssertEqual(push.enableCount, 0)
    }

    func testSignOutEndsTheActivityThatARefreshIsStillUpdating() async {
        let updateGate = LiveActivityCallGate()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing"),
            updateGate: updateGate
        )
        let service = makeSignedInService()
        let model = CodexiOSModel.forTests(service: service, liveActivityManager: liveActivity)

        let refresh = Task { @MainActor in await model.refresh() }
        await waitUntil { await liveActivity.recordedCalls().contains(.update(showFiveHour: true)) }
        let signOut = Task { @MainActor in await model.signOut() }
        await waitUntil { await service.signOutCallCount() == 1 }
        await updateGate.release()
        await refresh.value
        await signOut.value

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.update(showFiveHour: true), .stop])
        let remaining = await liveActivity.currentState()
        XCTAssertNil(remaining.activityID)
        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertNil(model.liveActivityID)
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.isLiveActivityTransitioning)
        XCTAssertEqual(model.liveAccountState, .signedOut)
    }

    func testDisablingPreviewEndsExistingActivityBeforeRefreshing() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "preview")
        )
        let model = CodexiOSModel.forTests(defaults: defaults, liveActivityManager: liveActivity)
        await model.start()
        await liveActivity.resetCalls()

        model.disablePreviewMode()
        await waitUntil { model.isLiveActivityTransitioning == false }

        XCTAssertFalse(model.previewModeEnabled)
        XCTAssertFalse(model.isLiveActivityRunning)
        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls.first, .stop)
    }

    func testDisablingPreviewDropsSamplesAndKeepsAccountHistoryOnDisk() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: fileURL)
        let realSnapshot = makeHistorySnapshot(capturedAt: Date(), usedPercent: 21)
        _ = await history.append(snapshot: realSnapshot)
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        let model = CodexiOSModel.forTests(defaults: defaults, historyStore: history)
        await model.start()
        XCTAssertGreaterThan(model.usageHistory.count, 1)

        model.disablePreviewMode()
        await waitUntil { model.isLiveActivityTransitioning == false }

        // No account is active yet, so no series is shown; the stored one stays on disk under its own scope.
        XCTAssertTrue(model.usageHistory.isEmpty)
        let stored = await history.load(now: Date(), scope: realSnapshot.accountScope)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.fiveHour?.usedPercent, 21)
    }

    func testStaleActivityStaysStaleWhenFiveHourPresentationChanges() async {
        let sequence = FetchSequence([
            .success(CodexiOSPreviewData.snapshot()),
            .failure(500)
        ])
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "stale")
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: {
                try await sequence.next()
            }),
            liveActivityManager: liveActivity
        )
        await model.start()
        await liveActivity.resetCalls()

        await model.refresh()
        await liveActivity.resetCalls()

        await model.updateLiveActivityPresentation(showFiveHour: true, showUsedQuota: false)

        XCTAssertTrue(model.isLiveActivityStale)
        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.markStale(showFiveHour: true)])
    }

    func testUsedQuotaPresentationUpdatesRunningLiveActivityImmediately() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) }),
            liveActivityManager: liveActivity
        )
        await model.start()
        await liveActivity.resetCalls()

        await model.updateLiveActivityPresentation(showFiveHour: false, showUsedQuota: true)

        XCTAssertTrue(model.isLiveActivityRunning)
        let calls = await liveActivity.recordedCalls()
        let showUsedQuotaValues = await liveActivity.recordedShowUsedQuota()
        XCTAssertEqual(calls, [.update(showFiveHour: false)])
        XCTAssertEqual(showUsedQuotaValues, [true])
    }

    func testDiscreetChangeReachesTheActivityWhenTheModelHasNoReading() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { throw CodexiOSError.requestFailed(500) }),
            liveActivityManager: liveActivity
        )
        await model.start()
        await liveActivity.resetCalls()

        await model.discreetExternalSummaryDidChange(true)

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.redraw(showUsedQuota: false, afterFailure: false)])
    }

    func testReadingWithoutAWeeklyPeriodKeepsTheActivityAsStale() async {
        let fiveHourOnly = CodexSnapshot(
            capturedAt: Date(),
            executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatgpt", email: nil, planType: "pro"),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(usedPercent: 20, windowDurationMinutes: 300, resetsAt: nil),
                    secondary: nil
                )
            ]
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .loaded(fiveHourOnly) }),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            )
        )

        await model.refresh()

        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertTrue(model.isLiveActivityStale)
    }

    func testBackgroundReadingWithoutAWeeklyPeriodReportsSuccessUntilACheckFails() async {
        let fiveHourOnly = CodexSnapshot(
            capturedAt: Date(),
            executablePath: "Codexex iOS Tests",
            account: CodexiOSPreviewData.snapshot().account,
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(usedPercent: 20, windowDurationMinutes: 300, resetsAt: nil),
                    secondary: nil
                )
            ]
        )
        let sequence = FetchSequence([
            .success(CodexiOSPreviewData.snapshot()), .success(fiveHourOnly), .failure(500)
        ])
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { try await sequence.next() }),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            )
        )
        await model.refresh()
        XCTAssertFalse(model.isLiveActivityStale)

        let fetched = await model.refreshLiveActivityInBackground()

        XCTAssertTrue(fetched)
        XCTAssertEqual(model.snapshot, fiveHourOnly)
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertTrue(model.isLiveActivityStale)

        let failed = await model.refreshLiveActivityInBackground()

        XCTAssertFalse(failed)
        XCTAssertTrue(model.isLiveActivityStale)
    }

    func testSampleModeNeverDrivesTheLiveActivity() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel.forTests(defaults: defaults, liveActivityManager: liveActivity)
        await model.start()
        await liveActivity.resetCalls()

        await model.updateLiveActivityPresentation(showFiveHour: false, showUsedQuota: true)

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [])
    }

    func testBackgroundRefreshUpdatesRecoveredLiveActivity() async {
        let service = StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) })
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel.forTests(service: service, liveActivityManager: liveActivity)

        let didRefresh = await model.refreshLiveActivityInBackground()
        let fetchCount = await service.fetchCallCount()
        let calls = await liveActivity.recordedCalls()

        XCTAssertTrue(didRefresh)
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(calls, [.recover, .update(showFiveHour: true)])
        XCTAssertTrue(model.isLiveActivityRunning)
    }

    func testRecoveryOfEndedActivityRemovesWakeRegistration() async {
        let push = RecordingWakeRegistration()
        let service = StubCodexiOSService()
        let model = CodexiOSModel.forTests(service: service, pushRegistrationManager: push)

        _ = await model.refreshLiveActivityInBackground()

        XCTAssertEqual(push.disableCount, 1)
        let fetchCount = await service.fetchCallCount()
        XCTAssertEqual(fetchCount, 0)
    }

    func testSilentPushOnTheOpenModelReportsOnlyWhatThisCheckDid() async {
        let now = Date()
        let outcomes = SnapshotOutcomeQueue([
            .loaded(makeHistorySnapshot(capturedAt: now.addingTimeInterval(-600), usedPercent: 20)),
            .loaded(makeHistorySnapshot(capturedAt: now, usedPercent: 30)),
            .unavailable(
                message: "Try again later.", hasStoredCredentials: true,
                retry: .init(retryAfter: now.addingTimeInterval(3_600), isTransient: true)
            )
        ])
        let service = StubCodexiOSService(outcomeHandler: { await outcomes.next() })
        let model = CodexiOSModel.forTests(
            service: service,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        )
        await model.refresh()

        let updated = await CodexiOSSilentPushQuotaCheck.run(on: model)
        XCTAssertEqual(updated, .newData)
        XCTAssertEqual(model.lastUpdatedAt, now)

        // A failed check keeps the old reading, which must not count as new.
        let failed = await CodexiOSSilentPushQuotaCheck.run(on: model)
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(model.lastUpdatedAt, now)

        let waiting = await CodexiOSSilentPushQuotaCheck.run(on: model)
        let fetchCount = await service.fetchCallCount()
        XCTAssertEqual(waiting, .noData)
        XCTAssertEqual(fetchCount, 3, "Nothing is asked during the cooldown.")
    }

    func testSilentPushDoesNotTakeSampleDataForAReading() async {
        let gate = SnapshotFetchGate()
        let service = StubCodexiOSService(outcomeHandler: { await gate.wait() })
        let model = CodexiOSModel.forTests(
            service: service,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        )
        let running = Task { await model.refresh() }
        await waitUntil { await service.fetchCallCount() == 1 }
        let wake = Task { await CodexiOSSilentPushQuotaCheck.run(on: model) }
        await Task.yield()

        model.enablePreviewMode()
        XCTAssertNotNil(model.lastUpdatedAt)
        await gate.release(snapshot: makeHistorySnapshot(capturedAt: Date(), usedPercent: 40))
        await running.value

        let result = await wake.value
        XCTAssertEqual(result, .noData)
        XCTAssertFalse(model.showsConfirmedReading)
        let fetchCount = await service.fetchCallCount()
        XCTAssertEqual(fetchCount, 1, "Sample data asks nothing.")
    }

    func testSilentPushDoesNotTakeARestoredReadingForACheck() async {
        let history = makeTemporaryHistoryStore()
        let stored = makeHistorySnapshot(capturedAt: Date().addingTimeInterval(-3_600), usedPercent: 34)
        _ = await history.append(snapshot: stored)
        let launchGate = LiveActivityCallGate()
        let service = StubCodexiOSService(
            recoverHandler: { await launchGate.wait(); return nil }, storedAccount: stored.account
        )
        let activity = HeldRecoveryLiveActivity()
        let model = CodexiOSModel.forTests(service: service, historyStore: history, liveActivityManager: activity)

        // The wake begins before the launch has put the stored reading on screen, and ends after that.
        let wake = Task { await CodexiOSSilentPushQuotaCheck.run(on: model) }
        await waitUntil { await activity.isHolding }
        XCTAssertNil(model.lastUpdatedAt)
        let start = Task { await model.start() }
        await waitUntil { model.lastUpdatedAt != nil }
        await activity.release()

        let result = await wake.value
        XCTAssertEqual(result, .noData)
        XCTAssertNotNil(model.snapshot)
        XCTAssertFalse(model.showsConfirmedReading)
        let fetchCount = await service.fetchCallCount()
        XCTAssertEqual(fetchCount, 0)
        await launchGate.release()
        await start.value
    }

    func testSilentPushReportsNothingAfterASignOutTookTheReadingAway() async {
        let gate = SnapshotFetchGate()
        let service = StubCodexiOSService(outcomeHandler: { await gate.wait() })
        let model = CodexiOSModel.forTests(
            service: service,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        )
        let running = Task { await model.refresh() }
        await waitUntil { await service.fetchCallCount() == 1 }
        let wake = Task { await CodexiOSSilentPushQuotaCheck.run(on: model) }
        await Task.yield()
        await gate.release(snapshot: makeHistorySnapshot(capturedAt: Date(), usedPercent: 40))
        await running.value
        XCTAssertEqual(model.confirmedReadingCount, 1)
        await model.signOut()

        let result = await wake.value
        XCTAssertNotEqual(result, .newData)
        XCTAssertNil(model.snapshot)
    }

    func testSilentPushCountsACheckThatReturnsTheSameTimeAgain() async {
        let reading = makeHistorySnapshot(capturedAt: Date().addingTimeInterval(-60), usedPercent: 40)
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .loaded(reading) }),
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        )
        await model.refresh()

        let result = await CodexiOSSilentPushQuotaCheck.run(on: model)
        XCTAssertEqual(result, .newData)
        XCTAssertEqual(model.lastUpdatedAt, reading.capturedAt, "The time of the reading stays what it is.")
        XCTAssertEqual(model.confirmedReadingCount, 2)
    }

    func testSilentPushLeavesAPendingSignInAlone() async {
        let service = StubCodexiOSService(outcomeHandler: { .signedOut })
        let model = CodexiOSModel.forTests(
            service: service,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running"))
        )
        await model.beginSignIn()
        XCTAssertTrue(model.hasPendingSignIn)

        let result = await CodexiOSSilentPushQuotaCheck.run(on: model)
        _ = await model.refreshLiveActivityInBackground(refreshAPIWidgets: false)
        let fetchCount = await service.fetchCallCount()
        XCTAssertEqual(result, .noData)
        XCTAssertEqual(fetchCount, 0)
        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertNotNil(model.deviceCode)
    }

    func testBackgroundSignOutDoesNotReportSuccessfulRefresh() async {
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .signedOut }),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            )
        )

        let success = await model.refreshLiveActivityInBackground()

        XCTAssertFalse(success)
        XCTAssertNil(model.lastUpdatedAt)
    }

    func testResetLocalDataClearsIOSSettings() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        defaults.set(600, forKey: CodexiOSSettingsKeys.refreshIntervalSeconds)
        defaults.set("stored", forKey: "ios.summarySnoozeFingerprint")

        CodexiOSAppResetter.resetLocalData(defaults: defaults)

        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.hasCompletedOnboarding))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.previewModeEnabled))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.refreshIntervalSeconds))
        XCTAssertNil(defaults.object(forKey: "ios.summarySnoozeFingerprint"), "Keys of earlier versions go too.")
    }

    func testTypedAuthExpiryRequiresSignInWithoutShowingNetworkError() async {
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .authExpired("Sign-in expired. Sign in again.") })
        )

        await model.refresh()

        XCTAssertEqual(model.liveAccountState, .authExpired)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.statusMessage, "Sign-in expired. Sign in again.")
        XCTAssertNil(model.snapshot)
    }

    func testUnavailableOutcomeKeepsLastGoodSnapshotAndRetryDate() async {
        let lastGood = CodexiOSPreviewData.snapshot()
        let retryAt = Date().addingTimeInterval(120)
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: {
                .unavailable(
                    message: "OpenAI is rate-limiting requests. Try again soon.",
                    hasStoredCredentials: true,
                    retry: .init(retryAfter: retryAt, isTransient: true)
                )
            })
        )
        model.snapshot = lastGood

        await model.refresh()

        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertEqual(model.snapshot, lastGood)
        XCTAssertEqual(model.retryAvailableAt, retryAt)
        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertTrue(model.canAutoRefresh)
    }

    func testSignOutWinsOverDelayedRefresh() async {
        let gate = SnapshotFetchGate()
        let service = StubCodexiOSService(outcomeHandler: {
            await gate.wait()
        })
        let model = CodexiOSModel.forTests(service: service)

        let refresh = Task { @MainActor in await model.refresh() }
        await waitUntil { await service.fetchCallCount() > 0 }
        await model.signOut()
        await gate.release(snapshot: CodexiOSPreviewData.snapshot())
        await refresh.value
        let signOutCount = await service.signOutCallCount()

        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(signOutCount, 1)
    }

    func testPreviewWinsOverDelayedRefresh() async {
        let gate = SnapshotFetchGate()
        let service = StubCodexiOSService(outcomeHandler: {
            await gate.wait()
        })
        let model = CodexiOSModel.forTests(service: service)

        let refresh = Task { @MainActor in await model.refresh() }
        await waitUntil { await service.fetchCallCount() > 0 }
        model.enablePreviewMode()
        let preview = model.snapshot
        await gate.release(snapshot: CodexiOSPreviewData.snapshot(now: Date().addingTimeInterval(5_000)))
        await refresh.value

        XCTAssertTrue(model.previewModeEnabled)
        XCTAssertEqual(model.snapshot, preview)
    }

    func testStartRecoversPersistedPendingSignIn() async {
        let auth = CodexiOSDeviceAuthStart(
            flowID: String(repeating: "f", count: 43),
            verificationURL: CodexiOSService.verificationURL,
            userCode: "ABCD-1234"
        )
        let service = StubCodexiOSService(
            pollHandler: { _ in .pending("Still waiting.") },
            recoverHandler: { auth }
        )
        let model = CodexiOSModel.forTests(
            service: service,
            openURLAction: { _ in
                XCTFail("Recovered sign-in must not open Safari without a tap.")
                return false
            },
            copyTextAction: { _ in XCTFail("Recovered sign-in must not copy automatically.") }
        )

        await model.start()
        let pollCount = await service.pollCallCount()

        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertEqual(model.deviceCode, "ABCD-1234")
        XCTAssertEqual(pollCount, 1)
    }

    func testCancelSignInClearsPendingUIAndSecureFlow() async {
        let service = StubCodexiOSService()
        let model = CodexiOSModel.forTests(service: service)
        await model.beginSignIn()

        await model.cancelSignIn()
        let cancelCount = await service.cancelCallCount()

        XCTAssertFalse(model.isSignInCodePresented)
        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertNil(model.flowID)
        XCTAssertNil(model.deviceCode)
        XCTAssertEqual(cancelCount, 1)
    }

    func testStartAgainGetsANewCodeWhileACheckIsRunning() async {
        let lateReplies: [(name: String, reply: @Sendable () throws -> CodexiOSPollResult)] = [
            ("pending", { .pending("Reply to the first code.") }),
            ("approved", { .signedIn }),
            ("expired", { throw CodexiOSError.signInExpired })
        ]
        for late in lateReplies {
            let flows = SignInFlowRecorder()
            let gate = LiveActivityCallGate()
            let service = StubCodexiOSService(
                beginHandler: { await flows.begin() },
                pollHandler: { flowID in
                    await flows.record("poll \(flowID)")
                    guard flowID == "flow-1" else { return .pending("Reply to the second code.") }
                    await gate.wait()
                    return try late.reply()
                },
                cancelHandler: { await flows.record("cancel") }
            )
            let model = CodexiOSModel.forTests(service: service)
            func expectTheSecondFlow(_ moment: String, line: UInt = #line) {
                let moment = "\(late.name) reply, \(moment)"
                XCTAssertTrue(model.hasPendingSignIn, moment, line: line)
                XCTAssertEqual(model.flowID, "flow-2", moment, line: line)
                XCTAssertEqual(model.deviceCode, "CODE-0002", moment, line: line)
                XCTAssertTrue(model.isSignInCodePresented, moment, line: line)
                XCTAssertEqual(model.signInApproval, .waiting, moment, line: line)
                XCTAssertEqual(model.statusMessage, "Copy the code, then open your browser to enter it.", moment, line: line)
                XCTAssertNil(model.errorMessage, moment, line: line)
                XCTAssertFalse(model.isSigningIn, moment, line: line)
            }
            await model.beginSignIn()
            XCTAssertEqual(model.deviceCode, "CODE-0001")
            let check = Task { @MainActor in await model.checkSignIn() }
            // The recorded call, not the count: the count rises before the call is in the list.
            await waitUntil { await flows.calls.contains("poll flow-1") }

            let restart = Task { @MainActor in await model.restartSignIn() }
            await waitForEnd(of: restart)
            expectTheSecondFlow("before it arrives")
            await gate.release()
            await restart.value
            await check.value

            expectTheSecondFlow("after it arrived")
            let fetchCount = await service.fetchCallCount()
            XCTAssertEqual(fetchCount, 0, "A late \(late.name) reply must not start the quota check of the new flow.")
            await model.checkSignIn()
            XCTAssertEqual(model.statusMessage, "Reply to the second code.")
            let calls = await flows.calls
            XCTAssertEqual(calls, ["begin flow-1", "poll flow-1", "cancel", "begin flow-2", "poll flow-2"], late.name)
        }
    }

    func testOnboardingAnswersTheWidgetsRequestToConnect() async {
        let model = CodexiOSModel.forTests(service: makeSignedInService())
        await model.handleWidgetLink(.connectSubscription)
        XCTAssertEqual(model.requestedWidgetLink, .connectSubscription)

        await model.refresh()

        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertNil(model.requestedWidgetLink)
    }

    func testCopyIsOnlyPerformedByExplicitCopyAction() async {
        let copyRecorder = CopyRecorder()
        let model = CodexiOSModel.forTests(copyTextAction: { copyRecorder.record($0) })

        await model.beginSignIn()
        XCTAssertTrue(copyRecorder.values.isEmpty)

        model.copyCode()
        XCTAssertEqual(copyRecorder.values, ["CODE-0000"])
    }

    func testFailedSafariOpenKeepsPendingSignInAndShowsManualRecovery() async {
        let copyRecorder = CopyRecorder()
        let model = CodexiOSModel.forTests(
            openURLAction: { _ in false },
            copyTextAction: { copyRecorder.record($0) }
        )

        await model.beginSignIn()
        XCTAssertTrue(copyRecorder.values.isEmpty)

        await model.copyCodeAndOpenSignInPage()

        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.signInApproval, .browserUnavailable)
        XCTAssertEqual(
            model.statusMessage,
            "Could not open Safari. Copy the code, then open auth.openai.com/codex/device manually."
        )
        XCTAssertEqual(copyRecorder.values, ["CODE-0000"])
    }

    func testStartIsIdempotentAcrossConcurrentAndRepeatedCalls() async {
        let service = StubCodexiOSService()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: nil)
        )
        let model = CodexiOSModel.forTests(service: service, liveActivityManager: liveActivity)

        let first = Task { @MainActor in await model.start() }
        let second = Task { @MainActor in await model.start() }
        await first.value
        await second.value
        await model.start()

        let fetchCount = await service.fetchCallCount()
        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(calls.filter { $0 == .recover }.count, 1)
    }

    func testPreviewWinsOverSuspendedStartupRecovery() async {
        let recoverGate = LiveActivityCallGate()
        let updateGate = LiveActivityCallGate()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "recovered"),
            recoverGate: recoverGate,
            updateGate: updateGate,
            updateState: .init(isAvailable: true, activityID: nil)
        )
        let service = StubCodexiOSService(
            recoverHandler: {
                CodexiOSDeviceAuthStart(
                    flowID: String(repeating: "f", count: 43),
                    verificationURL: CodexiOSService.verificationURL,
                    userCode: "ABCD-1234"
                )
            }
        )
        let model = CodexiOSModel.forTests(service: service, liveActivityManager: liveActivity)

        let start = Task { @MainActor in await model.start() }
        await waitUntil { await liveActivity.recordedCalls().contains(.recover) }
        model.enablePreviewMode()
        let previewSnapshot = model.snapshot
        await recoverGate.release()
        // The start must end while updates are held. If a sample update is let through, it waits at that gate,
        // so the gate opens before anything that could wait for it.
        await waitForEnd(of: start)
        await updateGate.release()
        await start.value
        await waitUntil { await liveActivity.recordedCalls().contains(.stop) }
        let pollCount = await service.pollCallCount()
        let calls = await liveActivity.recordedCalls()
        XCTAssertFalse(calls.contains(.update(showFiveHour: true)), "Sample readings must never reach a live activity")
        XCTAssertTrue(calls.contains(.stop), "Entering samples ends the recovered live activity")

        XCTAssertTrue(model.previewModeEnabled)
        XCTAssertEqual(model.snapshot, previewSnapshot)
        XCTAssertFalse(model.hasPendingSignIn)
        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertEqual(pollCount, 0)

        await waitUntil { model.isLiveActivityTransitioning == false }
    }

    func testAWaitForAStateThatNeverComesEndsAtItsLimit() async {
        let began = Date()
        let came = await comes(within: 0.2) { false }
        XCTAssertFalse(came)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(began), 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }

    func testModelsUseOneProcessHistoryWriterByDefault() {
        func makeModel() -> CodexiOSModel {
            CodexiOSModel(
                service: StubCodexiOSService(),
                defaults: makeDefaults(),
                liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
                backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
                pushRegistrationManager: RecordingWakeRegistration(),
                widgetPublisher: ResetTestWidgetPublisher(),
                notificationCenter: SilentNotificationCenter(),
                apiMonitor: makeIsolatedMonitor(),
                openURLAction: { _ in true },
                copyTextAction: { _ in }
            )
        }

        XCTAssertTrue(makeModel().historyStore === makeModel().historyStore)
    }

    func testModelsUseOneProcessLiveActivityCoordinatorByDefault() {
        func makeModel() -> CodexiOSModel {
            CodexiOSModel(
                service: StubCodexiOSService(),
                defaults: makeDefaults(),
                historyStore: makeTemporaryHistoryStore(),
                backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
                pushRegistrationManager: RecordingWakeRegistration(),
                widgetPublisher: ResetTestWidgetPublisher(),
                notificationCenter: SilentNotificationCenter(),
                apiMonitor: makeIsolatedMonitor(),
                openURLAction: { _ in true },
                copyTextAction: { _ in }
            )
        }
        let first = makeModel()
        let second = makeModel()

        let firstCoordinator = first.liveActivityManager as? CodexiOSLiveActivitySerialManager
        let secondCoordinator = second.liveActivityManager as? CodexiOSLiveActivitySerialManager
        guard let firstCoordinator, let secondCoordinator else {
            return XCTFail("Expected the process-shared serial coordinator")
        }
        XCTAssertTrue(firstCoordinator === secondCoordinator)
    }

    func testTwoModelsQueueLiveActivityRecoveryThroughSharedCoordinator() async {
        let recoverGate = LiveActivityCallGate()
        let underlying = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing"),
            recoverGate: recoverGate
        )
        let coordinator = CodexiOSLiveActivitySerialManager(manager: underlying)
        let first = CodexiOSModel.forTests(liveActivityCoordinator: coordinator)
        let second = CodexiOSModel.forTests(liveActivityCoordinator: coordinator)

        let firstStart = Task { @MainActor in await first.start() }
        await waitUntil { await underlying.recordedCalls().contains(.recover) }
        let secondStart = Task { @MainActor in await second.start() }
        await waitUntil { await coordinator.queuedOperationCount() > 0 }

        let callsBeforeRelease = await underlying.recordedCalls()
        XCTAssertEqual(callsBeforeRelease.filter { $0 == .recover }.count, 1)
        await recoverGate.release()
        await firstStart.value
        await secondStart.value
        let callsAfterRelease = await underlying.recordedCalls()
        XCTAssertEqual(callsAfterRelease.filter { $0 == .recover }.count, 2)
    }

    func testOlderBackgroundCompletionCannotOverwriteNewerForegroundLiveActivity() async {
        let now = Date()
        let older = CodexiOSPreviewData.snapshot(now: now)
        let newer = CodexiOSPreviewData.snapshot(now: now.addingTimeInterval(30))
        let backgroundGate = SnapshotFetchGate()
        let underlying = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let coordinator = CodexiOSLiveActivitySerialManager(manager: underlying)
        let background = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { await backgroundGate.wait() }),
            liveActivityCoordinator: coordinator
        )
        let foreground = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .loaded(newer) }),
            liveActivityCoordinator: coordinator
        )

        let backgroundRefresh = Task { @MainActor in
            await background.refreshLiveActivityInBackground()
        }
        await waitUntil { await underlying.recordedCalls().contains(.recover) }
        await foreground.refresh()
        await backgroundGate.release(snapshot: older)
        _ = await backgroundRefresh.value

        let calls = await underlying.recordedCalls()
        XCTAssertEqual(calls.filter { $0 == .update(showFiveHour: true) }.count, 1)
        let readings = await underlying.recordedReadings()
        XCTAssertEqual(readings, [.init(newer)])
        XCTAssertEqual(calls.last, .recover)
    }

    func testStoppingLiveActivityStartsNewSnapshotOrderingEpoch() async throws {
        let now = Date()
        let newer = CodexiOSPreviewData.snapshot(now: now.addingTimeInterval(30))
        let olderNewLifecycle = CodexiOSPreviewData.snapshot(now: now)
        let underlying = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "old"),
            startState: .init(isAvailable: true, activityID: "new")
        )
        let coordinator = CodexiOSLiveActivitySerialManager(manager: underlying)

        _ = await coordinator.update(
            snapshot: newer,
            showFiveHour: false,
            showUsedQuota: false,
            cadence: 300
        )
        _ = await coordinator.stop()
        let restarted = try await coordinator.start(
            snapshot: olderNewLifecycle,
            showFiveHour: false,
            showUsedQuota: false,
            cadence: 300
        )

        XCTAssertEqual(restarted.activityID, "new")
        let calls = await underlying.recordedCalls()
        XCTAssertEqual(calls, [.update(showFiveHour: false), .stop, .start(showFiveHour: false)])
    }

    func testLiveActivityFollowsTheClockAfterItIsSetBack() async {
        let fixture = LiveActivityClockFixture()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        fixture.clock.set(start.addingTimeInterval(2 * 3600))
        await fixture.update(at: start.addingTimeInterval(2 * 3600 - 60))
        await fixture.update(at: start.addingTimeInterval(2 * 3600))

        fixture.clock.set(start.addingTimeInterval(30))
        // The reading on screen can still be marked as old, as after a failed check.
        await fixture.markStale(at: start.addingTimeInterval(2 * 3600))
        await fixture.update(at: start.addingTimeInterval(20))
        // Checks that finish late: one from before the correction, one from after it.
        await fixture.update(at: start.addingTimeInterval(2 * 3600 + 1))
        await fixture.update(at: start.addingTimeInterval(10))
        await fixture.update(at: start.addingTimeInterval(30))

        await fixture.assertShown([2 * 3600 - 60, 2 * 3600, 2 * 3600, 20, 30], after: start)
    }

    func testLiveActivityKeepsTheOrderOfReadingsAfterTheClockIsSetForward() async {
        let fixture = LiveActivityClockFixture()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        fixture.clock.set(start)
        await fixture.update(at: start)
        fixture.clock.set(start.addingTimeInterval(2 * 3600))
        await fixture.update(at: start.addingTimeInterval(2 * 3600))
        // Taken before the change, finished after it.
        await fixture.update(at: start.addingTimeInterval(5))
        // Within the tolerance a date slightly ahead of the clock is an ordinary reading.
        await fixture.update(at: start.addingTimeInterval(2 * 3600 + CodexQuotaFreshness.futureTolerance))
        await fixture.update(at: start.addingTimeInterval(2 * 3600 + 1))

        await fixture.assertShown([0, 2 * 3600, 2 * 3600 + CodexQuotaFreshness.futureTolerance], after: start)
    }

    func testStoppedLiveActivityStartsAgainAfterTheClockIsSetBack() async throws {
        let fixture = LiveActivityClockFixture()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        fixture.clock.set(start.addingTimeInterval(2 * 3600))
        await fixture.update(at: start.addingTimeInterval(2 * 3600))
        _ = await fixture.manager.stop()
        fixture.clock.set(start)
        _ = try await fixture.manager.start(
            snapshot: CodexiOSPreviewData.snapshot(now: start), showFiveHour: false, showUsedQuota: false, cadence: 300)
        await fixture.update(at: start.addingTimeInterval(-10))
        await fixture.update(at: start.addingTimeInterval(10))

        await fixture.assertShown([2 * 3600, 0, 10], after: start)
    }

    func testCancelledQueuedLiveActivityUpdateDoesNotReachActivityKitManager() async {
        let recoverGate = LiveActivityCallGate()
        let underlying = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing"),
            recoverGate: recoverGate
        )
        let coordinator = CodexiOSLiveActivitySerialManager(manager: underlying)
        let snapshot = CodexiOSPreviewData.snapshot()

        let recover = Task { @Sendable in await coordinator.recover() }
        await waitUntil { await underlying.recordedCalls().contains(.recover) }
        let update = Task { @Sendable in
            await coordinator.update(
                snapshot: snapshot,
                showFiveHour: false,
                showUsedQuota: false,
                cadence: 300
            )
        }
        await waitUntil { await coordinator.queuedOperationCount() > 0 }
        update.cancel()
        await recoverGate.release()
        _ = await recover.value
        _ = await update.value

        let calls = await underlying.recordedCalls()
        XCTAssertEqual(calls, [.recover])
    }

    func testForegroundAndBackgroundModelsPreserveConcurrentHistorySamples() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: fileURL)
        let now = Date()
        let foregroundSnapshot = makeHistorySnapshot(capturedAt: now, usedPercent: 21)
        let backgroundSnapshot = makeHistorySnapshot(capturedAt: now.addingTimeInterval(1), usedPercent: 67)
        let foreground = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .loaded(foregroundSnapshot) }),
            historyStore: history
        )
        let background = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .loaded(backgroundSnapshot) }),
            historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            )
        )

        async let foregroundRefresh: Void = foreground.refresh()
        async let backgroundRefresh: Bool = background.refreshLiveActivityInBackground()
        _ = await (foregroundRefresh, backgroundRefresh)

        let samples = await history.loadAll(now: now.addingTimeInterval(2))
        XCTAssertEqual(Set(samples.compactMap { $0.fiveHour?.usedPercent }), Set([21, 67]))
    }

    func testSignOutCanBeRetriedAfterPartialCredentialDeletionFailure() async {
        let attempts = FailingFirstSignOut()
        let service = StubCodexiOSService(
            outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) },
            signOutHandler: { try await attempts.run() }
        )
        let model = CodexiOSModel.forTests(service: service)
        await model.refresh()

        await model.signOut()
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.canAutoRefresh)

        await model.signOut()
        let signOutCount = await service.signOutCallCount()
        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(signOutCount, 2)
    }

    func testBackgroundFailureAlwaysSubmitsNextRefresh() async {
        let scheduler = StubBackgroundRefreshScheduler()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "running")
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { throw CodexiOSError.requestFailed(500) }),
            liveActivityManager: liveActivity,
            backgroundRefreshScheduler: scheduler
        )

        let success = await model.refreshLiveActivityInBackground()

        XCTAssertFalse(success)
        XCTAssertEqual(scheduler.scheduledCadences.count, 1)
        XCTAssertEqual(scheduler.scheduledCadences.last, 300)
        // The model of a background wake has no reading, so the activity marks its own as old.
        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.recover, .redraw(showUsedQuota: false, afterFailure: true)])
        XCTAssertTrue(model.isLiveActivityStale)
    }

    func testResetClearsDefaultsHistoryAndCredentialsWithoutExiting() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: fileURL)
        _ = await history.append(snapshot: CodexiOSPreviewData.snapshot(), now: Date())
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        let service = StubCodexiOSService()
        var stateAtWebsiteCleanup: [(signOuts: Int, historyExists: Bool)] = []
        let model = CodexiOSModel.forTests(
            service: service, defaults: defaults, historyStore: history,
            clearWebsiteData: {
                stateAtWebsiteCleanup.append((
                    await service.signOutCallCount(), fileManager.fileExists(atPath: fileURL.path)))
            }
        )

        await model.resetApp()
        let signOutCount = await service.signOutCallCount()

        XCTAssertEqual(signOutCount, 1)
        XCTAssertEqual(stateAtWebsiteCleanup.count, 1)
        XCTAssertEqual(stateAtWebsiteCleanup.first?.signOuts, 1, "the sign-in goes first")
        XCTAssertEqual(stateAtWebsiteCleanup.first?.historyExists, true, "the history goes last")
        XCTAssertFalse(fileManager.fileExists(atPath: fileURL.path))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.hasCompletedOnboarding))
        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertFalse(model.hasCompletedOnboarding)
        XCTAssertNil(model.errorMessage)
    }

    func testResetSurfacesCredentialDeletionFailureButStillClearsOtherData() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        let history = CodexUsageHistoryStore(fileURL: fileURL)
        _ = await history.append(snapshot: CodexiOSPreviewData.snapshot(), now: Date())
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        var websiteCleanups = 0
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(signOutHandler: {
                throw CodexiOSError.secureStoreFailure("Keychain deletion failed.")
            }),
            defaults: defaults,
            historyStore: history,
            clearWebsiteData: { websiteCleanups += 1 }
        )

        await model.resetApp()

        XCTAssertEqual(websiteCleanups, 1)
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertEqual(model.errorMessage, "Some local data could not be deleted. Keychain deletion failed.")
        XCTAssertEqual(model.resetFailureMessage, model.errorMessage)
        XCTAssertFalse(fileManager.fileExists(atPath: fileURL.path))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.hasCompletedOnboarding))
        XCTAssertTrue(model.hasCompletedOnboarding)
    }

    func testResetAttemptsAPIKeyRemovalInPreviewAndSurfacesFailureAfterClearingLocalData() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("history.json")
        let history = CodexUsageHistoryStore(fileURL: fileURL)
        _ = await history.append(snapshot: CodexiOSPreviewData.snapshot())
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        defaults.set(600, forKey: CodexiOSSettingsKeys.refreshIntervalSeconds)
        let pendingKey = "codexex.openAIAPIKeyRemovalPending"
        var deletionAttempts = 0
        let api = OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
            XCTFail("Reset must not contact the provider.")
            throw OpenAIAPIError.unavailable
        }), load: { .init(key: "sk-preview-reset-fixture", kind: .regular) },
            persist: { _ in XCTFail("Reset must not save a credential.") },
            delete: { deletionAttempts += 1; throw OpenAIAPICredentialStore.CredentialError.unavailable },
            loadConsent: { false }, persistConsent: { _ in },
            loadDeletionPending: { false }, persistDeletionPending: { defaults.set($0, forKey: pendingKey) })
        let service = StubCodexiOSService()
        var websiteCleanups = 0
        let model = CodexiOSModel.forTests(
            service: service,
            defaults: defaults,
            historyStore: history,
            apiMonitor: api,
            openURLAction: { _ in false },
            clearWebsiteData: { websiteCleanups += 1 }
        )
        XCTAssertTrue(model.previewModeEnabled)

        await model.resetApp()

        XCTAssertEqual(websiteCleanups, 1)
        XCTAssertEqual(deletionAttempts, 1, "Reset must attempt the injected API store even while Preview was active.")
        XCTAssertTrue(api.deletionPending)
        XCTAssertTrue(defaults.bool(forKey: pendingKey), "The next launch must finish the removal.")
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertEqual(model.errorMessage, "Some local data could not be deleted. API key could not be removed from Keychain.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.previewModeEnabled))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.refreshIntervalSeconds))
        let signOutCount = await service.signOutCallCount()
        XCTAssertEqual(signOutCount, 1)
    }

    func testEndedActivitiesDoNotCountAsRunning() {
        XCTAssertTrue(CodexiOSLiveActivity.isRunning(.active))
        XCTAssertTrue(CodexiOSLiveActivity.isRunning(.stale))
        XCTAssertFalse(CodexiOSLiveActivity.isRunning(.ended))
        XCTAssertFalse(CodexiOSLiveActivity.isRunning(.dismissed))
    }

    func testRefusedQuotaRequestKeepsTheWidgetReadingAsStale() async {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let widgets = HeldReadingWidgetPublisher(observedAt: observedAt)
        let refused = refusedOutcome
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { refused }),
            widgetPublisher: widgets
        )

        await model.refresh()

        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.liveAccountState, .unavailable)
        // The sign-in is still stored, so the regular checks go on.
        XCTAssertTrue(model.canAutoRefresh)
        XCTAssertEqual(widgets.last.weeklyPercentLeft, 32)
        XCTAssertEqual(widgets.last.fiveHourPercentLeft, 76)
        XCTAssertEqual(widgets.last.quotaUpdatedAt, observedAt)
        XCTAssertTrue(widgets.last.quotaStale)
        XCTAssertEqual(widgets.last.quotaLink, .subscription)
    }

    func testCreditsOnlyReadingKeepsTheWidgetReadingAndItsCheckTime() async {
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let widgets = HeldReadingWidgetPublisher(observedAt: observedAt)
        let creditsOnly = CodexSnapshot(
            capturedAt: observedAt.addingTimeInterval(60),
            executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatgpt", email: "credits@example.test", planType: "pro"),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: nil,
                    secondary: nil,
                    credits: CodexCredits(hasCredits: true, unlimited: false, balance: "8.40")
                )
            ]
        )
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(outcomeHandler: { .loaded(creditsOnly) }),
            widgetPublisher: widgets
        )

        await model.refresh()

        XCTAssertEqual(model.snapshot, creditsOnly)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(widgets.last.weeklyPercentLeft, 32)
        XCTAssertEqual(widgets.last.quotaUpdatedAt, observedAt)
        XCTAssertEqual(widgets.last.quotaLink, .subscription)
    }

    func testFailedSignOutStillRemovesTheHeldWidgetReading() async {
        let widgets = HeldReadingWidgetPublisher(observedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let refused = refusedOutcome
        let model = CodexiOSModel.forTests(
            service: StubCodexiOSService(
                outcomeHandler: { refused },
                signOutHandler: { throw CodexiOSError.secureStoreFailure("Could not delete saved sign-in.") }
            ),
            widgetPublisher: widgets
        )
        await model.refresh()
        XCTAssertEqual(widgets.last.weeklyPercentLeft, 32)

        await model.signOut()
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertNil(widgets.last.weeklyPercentLeft)

        await model.refresh()
        XCTAssertNil(widgets.last.weeklyPercentLeft)
        XCTAssertNil(widgets.last.quotaUpdatedAt)
    }

    /// What the service reports for HTTP 403: the credentials stay stored, and no early retry follows.
    private var refusedOutcome: CodexiOSSnapshotOutcome {
        .unavailable(
            message: "OpenAI denied access to quota data. Try again later.",
            hasStoredCredentials: true,
            retry: .init(retryAfter: nil, isTransient: false)
        )
    }

    /// A signed-in subscription service; Live Activity tests need live readings because samples never reach an activity.
    private func makeSignedInService() -> StubCodexiOSService {
        StubCodexiOSService(outcomeHandler: { .loaded(CodexiOSPreviewData.snapshot()) })
    }

    private func makeHistorySnapshot(
        capturedAt: Date,
        usedPercent: Double,
        email: String = "history-a@example.test",
        resetsAt: Date? = nil
    ) -> CodexSnapshot {
        makePeriodSnapshot(
            capturedAt: capturedAt,
            fiveHour: fiveHourWindow(used: usedPercent, resetsAt: resetsAt),
            weekly: weeklyWindow(used: usedPercent, resetsAt: resetsAt),
            email: email
        )
    }

    private func makePeriodSnapshot(
        capturedAt: Date,
        fiveHour: CodexQuotaWindow?,
        weekly: CodexQuotaWindow?,
        email: String = "history-a@example.test"
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: capturedAt,
            executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatgpt", email: email, planType: "pro"),
            limits: [
                CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex, primary: fiveHour, secondary: weekly)
            ]
        )
    }

    private func fiveHourWindow(used: Double, resetsAt: Date?) -> CodexQuotaWindow {
        CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 300, resetsAt: resetsAt)
    }

    private func weeklyWindow(used: Double, resetsAt: Date?) -> CodexQuotaWindow {
        CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 10_080, resetsAt: resetsAt)
    }

    /// Starts the app with one stored reading and runs `body` while the check of `account` still waits for its answer.
    private func holdingTheLaunchCheck(
        stored: CodexSnapshot, account: CodexAccount, _ body: (CodexiOSModel) -> Void
    ) async {
        let history = makeTemporaryHistoryStore()
        _ = await history.append(snapshot: stored)
        let gate = SnapshotFetchGate()
        let service = StubCodexiOSService(outcomeHandler: { await gate.wait() }, storedAccount: account)
        let model = CodexiOSModel.forTests(service: service, historyStore: history)
        let start = Task { @MainActor in await model.start() }
        await waitUntil { await service.fetchCallCount() > 0 }
        XCTAssertTrue(model.isCheckingSavedAccount)
        body(model)
        await gate.release(snapshot: stored)
        await start.value
        try? await history.clear()
    }
}

/// A model with stand-ins for the widget store, the history file, the notifications, the Live Activity,
/// the push relay, the Keychain and the provider. A test passes only the parts it looks at.
extension CodexiOSModel {
    static func forTests(
        service: any CodexiOSServiceProtocol = StubCodexiOSService(),
        defaults: UserDefaults = makeDefaults(),
        historyStore: CodexUsageHistoryStore = makeTemporaryHistoryStore(),
        liveActivityManager: any CodexiOSLiveActivityManaging = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: nil)
        ),
        liveActivityCoordinator: (any CodexiOSLiveActivityManaging)? = nil,
        backgroundRefreshScheduler: any CodexiOSBackgroundRefreshScheduling = StubBackgroundRefreshScheduler(),
        pushRegistrationManager: any CodexiOSPushRegistering = RecordingWakeRegistration(),
        widgetPublisher: any CodexiOSWidgetPublishing = ResetTestWidgetPublisher(),
        notificationCenter: any CodexiOSNotificationCenter = SilentNotificationCenter(),
        apiMonitor: OpenAIMonitorModel = makeIsolatedMonitor(),
        openURLAction: @escaping CodexiOSOpenURLAction = { _ in true },
        copyTextAction: @escaping CodexiOSCopyTextAction = { _ in },
        clearWebsiteData: @escaping @MainActor () async -> Void = {},
        now: @escaping @MainActor () -> Date = { Date() }
    ) -> CodexiOSModel {
        CodexiOSModel(
            service: service,
            defaults: defaults,
            historyStore: historyStore,
            liveActivityCoordinator: liveActivityCoordinator ?? CodexiOSLiveActivitySerialManager(manager: liveActivityManager),
            backgroundRefreshScheduler: backgroundRefreshScheduler,
            pushRegistrationManager: pushRegistrationManager,
            widgetPublisher: widgetPublisher,
            notificationCenter: notificationCenter,
            apiMonitor: apiMonitor,
            openURLAction: openURLAction,
            copyTextAction: copyTextAction,
            clearWebsiteData: clearWebsiteData,
            now: now
        )
    }
}

private func makeDefaults() -> UserDefaults {
    let suiteName = "CodexiOSModelTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
}

private func makeTemporaryHistoryStore() -> CodexUsageHistoryStore {
    CodexUsageHistoryStore(
        fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("usage-history.json")
    )
}

@MainActor private func makeIsolatedMonitor() -> OpenAIMonitorModel {
    OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
        XCTFail("Quota model tests must not perform provider API requests.")
        throw OpenAIAPIError.unavailable
    }), load: { nil }, persist: { _ in }, delete: {},
        loadConsent: { false }, persistConsent: { _ in })
}

/// Waits until the condition holds. After the limit the test fails with the last `state` instead of hanging the
/// run. Returns whether the condition came, for a test that cannot go on without it.
@MainActor
@discardableResult
func waitUntil(
    timeout: TimeInterval = 10,
    state: (@MainActor () async -> String)? = nil,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () async -> Bool
) async -> Bool {
    if await comes(within: timeout, condition) { return true }
    let last = await state?()
    XCTFail(
        "The expected state did not come within \(timeout) seconds." + (last.map { " Last state: \($0)" } ?? ""),
        file: file, line: line
    )
    return false
}

/// Whether the condition holds at some moment before the limit.
@MainActor
func comes(within limit: TimeInterval, _ condition: @MainActor () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(limit)
    while await condition() == false {
        guard Date() < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// Fails the test when the task does not end by itself, for example because it waits at a gate that the test
/// still holds. The test can then open the gate and go on.
@MainActor
func waitForEnd(of task: Task<Void, Never>, file: StaticString = #filePath, line: UInt = #line) async {
    let ended = LockedCounter()
    Task {
        await task.value
        ended.increment()
    }
    await waitUntil(state: { "the task is still running" }, file: file, line: line) { ended.value > 0 }
}

@MainActor private struct SilentNotificationCenter: CodexiOSNotificationCenter {
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState { .notDetermined }
    func add(_ request: CodexiOSNotificationRequest) async -> Bool { true }
    func removePending(identifiers: [String]) {}
    func removeDelivered(identifiers: [String]) {}
}

/// Starts with a stored reading, as after an earlier successful check in another process.
@MainActor private final class HeldReadingWidgetPublisher: CodexiOSWidgetPublishing {
    private(set) var last: MonitoringWidgetSnapshot
    init(observedAt: Date) {
        last = MonitoringWidgetSnapshot(snapshot: CodexiOSPreviewData.snapshot(now: observedAt))
    }
    func publish(_ value: MonitoringWidgetSnapshot) { last = value }
    func clear() { last = .empty }
    func hasInstalledWidgets() async -> Bool { true }
    func currentSnapshot() -> MonitoringWidgetSnapshot? { last }
}

@MainActor private struct ResetTestWidgetPublisher: CodexiOSWidgetPublishing {
    func publish(_ value: MonitoringWidgetSnapshot) {}
    func clear() {}
    func hasInstalledWidgets() async -> Bool { false }
}

@MainActor private final class ColdStartWidgetRecorder: CodexiOSWidgetPublishing {
    private(set) var updates: [MonitoringWidgetUpdate] = []
    func publish(_ value: MonitoringWidgetSnapshot) {}
    func publish(_ update: MonitoringWidgetUpdate) { updates.append(update) }
    func clear() {}
    func hasInstalledWidgets() async -> Bool { true }
}

/// Answers each check with the next outcome.
private actor SnapshotOutcomeQueue {
    private var outcomes: [CodexiOSSnapshotOutcome]
    init(_ outcomes: [CodexiOSSnapshotOutcome]) { self.outcomes = outcomes }
    func next() -> CodexiOSSnapshotOutcome { outcomes.removeFirst() }
}

actor SnapshotFetchGate {
    private var waiting: [CheckedContinuation<CodexiOSSnapshotOutcome, Never>] = []
    private var queuedOutcome: CodexiOSSnapshotOutcome?

    func wait() async -> CodexiOSSnapshotOutcome {
        if let queuedOutcome {
            self.queuedOutcome = nil
            return queuedOutcome
        }
        return await withCheckedContinuation { waiting.append($0) }
    }

    /// Answers the check that has waited longest, or the next one when none waits.
    func release(snapshot: CodexSnapshot) {
        if waiting.isEmpty {
            queuedOutcome = .loaded(snapshot)
        } else {
            waiting.removeFirst().resume(returning: .loaded(snapshot))
        }
    }
}

actor FailingFirstSignOut {
    private var attemptCount = 0

    func run() throws {
        attemptCount += 1
        if attemptCount == 1 {
            throw CodexiOSError.secureStoreFailure("Could not delete saved sign-in.")
        }
    }
}

actor LiveActivityCallGate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    func wait() async {
        guard isReleased == false else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Lets every caller through, also one that a fault sent here in addition.
    func release() {
        isReleased = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// Issues another flow at each start, and records which flow each call was about.
private actor SignInFlowRecorder {
    private(set) var calls: [String] = []
    private var issued = 0

    func begin() -> CodexiOSDeviceAuthStart {
        issued += 1
        record("begin flow-\(issued)")
        return CodexiOSDeviceAuthStart(
            flowID: "flow-\(issued)", verificationURL: CodexiOSService.verificationURL, userCode: "CODE-000\(issued)"
        )
    }

    func record(_ call: String) { calls.append(call) }
}

@MainActor
final class StubBackgroundRefreshScheduler: CodexiOSBackgroundRefreshScheduling {
    private(set) var scheduledCadences: [TimeInterval] = []
    private(set) var cancelCount = 0

    func schedule(cadence: TimeInterval) {
        scheduledCadences.append(cadence)
    }

    func cancel() {
        cancelCount += 1
    }
}

/// The serial manager over a stub, with a wall clock that a test sets.
private struct LiveActivityClockFixture {
    final class WallClock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date.distantPast

        func set(_ date: Date) { lock.withLock { self.date = date } }
        func now() -> Date { lock.withLock { date } }
    }

    let clock: WallClock
    let manager: CodexiOSLiveActivitySerialManager
    private let underlying: StubCodexiOSLiveActivityManager

    init() {
        let clock = WallClock()
        let underlying = StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "existing"))
        self.clock = clock
        self.underlying = underlying
        manager = CodexiOSLiveActivitySerialManager(manager: underlying, now: { clock.now() })
    }

    func update(at date: Date) async {
        _ = await manager.update(
            snapshot: CodexiOSPreviewData.snapshot(now: date), showFiveHour: false, showUsedQuota: false, cadence: 300)
    }

    func markStale(at date: Date) async {
        _ = await manager.markStale(
            snapshot: CodexiOSPreviewData.snapshot(now: date), showFiveHour: false, showUsedQuota: false, cadence: 300)
    }

    /// The readings that reached the activity, by their own check times.
    func assertShown(
        _ offsets: [TimeInterval], after start: Date, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let shown = await underlying.recordedReadings().map { $0.capturedAt.timeIntervalSince(start) }
        XCTAssertEqual(shown, offsets, file: file, line: line)
    }
}

actor StubCodexiOSLiveActivityManager: CodexiOSLiveActivityManaging {
    enum Call: Equatable, Sendable {
        case recover
        case start(showFiveHour: Bool)
        case update(showFiveHour: Bool)
        case markStale(showFiveHour: Bool)
        case redraw(showUsedQuota: Bool, afterFailure: Bool)
        case stop
    }

    /// Which reading a call was given.
    struct Reading: Equatable, Sendable {
        let capturedAt: Date
        let accountScope: CodexAccountScope?

        init(_ snapshot: CodexSnapshot) {
            capturedAt = snapshot.capturedAt
            accountScope = snapshot.accountScope
        }
    }

    private var state: CodexiOSLiveActivityRuntimeState
    private let startState: CodexiOSLiveActivityRuntimeState
    private let startError: (any Error)?
    private let startGate: LiveActivityCallGate?
    private let recoverGate: LiveActivityCallGate?
    private let updateGate: LiveActivityCallGate?
    private let updateState: CodexiOSLiveActivityRuntimeState?
    private var calls: [Call] = []
    private var readings: [Reading] = []
    private var showUsedQuotaValues: [Bool] = []

    init(
        state: CodexiOSLiveActivityRuntimeState,
        startState: CodexiOSLiveActivityRuntimeState? = nil,
        startError: (any Error)? = nil,
        startGate: LiveActivityCallGate? = nil,
        recoverGate: LiveActivityCallGate? = nil,
        updateGate: LiveActivityCallGate? = nil,
        updateState: CodexiOSLiveActivityRuntimeState? = nil
    ) {
        self.state = state
        self.startState = startState ?? state
        self.startError = startError
        self.startGate = startGate
        self.recoverGate = recoverGate
        self.updateGate = updateGate
        self.updateState = updateState
    }

    func recover() async -> CodexiOSLiveActivityRuntimeState {
        calls.append(.recover)
        if let recoverGate { await recoverGate.wait() }
        return state
    }

    func start(
        snapshot: CodexSnapshot,
        showFiveHour: Bool,
        showUsedQuota: Bool,
        cadence: TimeInterval
    ) async throws -> CodexiOSLiveActivityRuntimeState {
        calls.append(.start(showFiveHour: showFiveHour))
        readings.append(Reading(snapshot))
        showUsedQuotaValues.append(showUsedQuota)
        if let startGate { await startGate.wait() }
        if let startError { throw startError }
        state = startState
        return state
    }

    func update(
        snapshot: CodexSnapshot,
        showFiveHour: Bool,
        showUsedQuota: Bool,
        cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState {
        calls.append(.update(showFiveHour: showFiveHour))
        readings.append(Reading(snapshot))
        showUsedQuotaValues.append(showUsedQuota)
        if let updateGate { await updateGate.wait() }
        if let updateState { state = updateState }
        return state
    }

    func markStale(
        snapshot: CodexSnapshot,
        showFiveHour: Bool,
        showUsedQuota: Bool,
        cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState {
        calls.append(.markStale(showFiveHour: showFiveHour))
        readings.append(Reading(snapshot))
        showUsedQuotaValues.append(showUsedQuota)
        return state
    }

    func redraw(showUsedQuota: Bool, failedCheckStartedAt: Date?) async -> CodexiOSLiveActivityRuntimeState {
        calls.append(.redraw(showUsedQuota: showUsedQuota, afterFailure: failedCheckStartedAt != nil))
        return state
    }

    func stop() async -> CodexiOSLiveActivityRuntimeState {
        calls.append(.stop)
        state = CodexiOSLiveActivityRuntimeState(
            isAvailable: state.isAvailable,
            activityID: nil
        )
        return state
    }

    /// What the system would still show.
    func currentState() -> CodexiOSLiveActivityRuntimeState {
        state
    }

    func resetCalls() {
        calls = []
        readings = []
        showUsedQuotaValues = []
    }

    func recordedCalls() -> [Call] {
        calls
    }

    /// One entry for each start, update and stale mark.
    func recordedReadings() -> [Reading] {
        readings
    }

    func recordedShowUsedQuota() -> [Bool] {
        showUsedQuotaValues
    }
}

/// Holds a start back before it reaches `manager`, while every other call passes.
private actor DelayedStartLiveActivityManager: CodexiOSLiveActivityManaging {
    private let manager: any CodexiOSLiveActivityManaging
    private let startGate: LiveActivityCallGate
    private(set) var heldStartCount = 0

    init(manager: any CodexiOSLiveActivityManaging, startGate: LiveActivityCallGate) {
        self.manager = manager
        self.startGate = startGate
    }

    func start(
        snapshot: CodexSnapshot,
        showFiveHour: Bool,
        showUsedQuota: Bool,
        cadence: TimeInterval
    ) async throws -> CodexiOSLiveActivityRuntimeState {
        heldStartCount += 1
        await startGate.wait()
        return try await manager.start(
            snapshot: snapshot, showFiveHour: showFiveHour, showUsedQuota: showUsedQuota, cadence: cadence
        )
    }

    func update(
        snapshot: CodexSnapshot,
        showFiveHour: Bool,
        showUsedQuota: Bool,
        cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState {
        await manager.update(
            snapshot: snapshot, showFiveHour: showFiveHour, showUsedQuota: showUsedQuota, cadence: cadence
        )
    }

    func markStale(
        snapshot: CodexSnapshot,
        showFiveHour: Bool,
        showUsedQuota: Bool,
        cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState {
        await manager.markStale(
            snapshot: snapshot, showFiveHour: showFiveHour, showUsedQuota: showUsedQuota, cadence: cadence
        )
    }

    func recover() async -> CodexiOSLiveActivityRuntimeState { await manager.recover() }

    func redraw(showUsedQuota: Bool, failedCheckStartedAt: Date?) async -> CodexiOSLiveActivityRuntimeState {
        await manager.redraw(showUsedQuota: showUsedQuota, failedCheckStartedAt: failedCheckStartedAt)
    }

    func stop() async -> CodexiOSLiveActivityRuntimeState { await manager.stop() }
}

actor StubCodexiOSService: CodexiOSServiceProtocol {
    typealias OutcomeHandler = @Sendable () async throws -> CodexiOSSnapshotOutcome
    typealias BeginHandler = @Sendable () async throws -> CodexiOSDeviceAuthStart
    typealias PollHandler = @Sendable (String) async throws -> CodexiOSPollResult
    typealias SignOutHandler = @Sendable () async throws -> Void
    typealias RecoverHandler = @Sendable () async throws -> CodexiOSDeviceAuthStart?
    typealias CancelHandler = @Sendable () async throws -> Void

    private let outcomeHandler: OutcomeHandler
    private let beginHandler: BeginHandler
    private let pollHandler: PollHandler
    private let signOutHandler: SignOutHandler
    private let recoverHandler: RecoverHandler
    private let cancelHandler: CancelHandler
    private let storedAccount: CodexAccount?

    private var fetchCount = 0
    private var pollCount = 0
    private var signOutCount = 0
    private var cancelCount = 0

    init(
        outcomeHandler: @escaping OutcomeHandler = { .signedOut },
        beginHandler: @escaping BeginHandler = {
            CodexiOSDeviceAuthStart(
                flowID: "flow-default",
                verificationURL: URL(string: "https://auth.openai.com/codex/device")!,
                userCode: "CODE-0000"
            )
        },
        pollHandler: @escaping PollHandler = { _ in
            .pending("Still waiting. Finish in Safari, then check again.")
        },
        signOutHandler: @escaping SignOutHandler = {},
        recoverHandler: @escaping RecoverHandler = { nil },
        cancelHandler: @escaping CancelHandler = {},
        storedAccount: CodexAccount? = nil
    ) {
        self.outcomeHandler = outcomeHandler
        self.beginHandler = beginHandler
        self.pollHandler = pollHandler
        self.signOutHandler = signOutHandler
        self.recoverHandler = recoverHandler
        self.cancelHandler = cancelHandler
        self.storedAccount = storedAccount
    }

    func savedAccount() async -> CodexAccount? { storedAccount }

    func fetchSnapshot() async throws -> CodexiOSSnapshotOutcome {
        fetchCount += 1
        return try await outcomeHandler()
    }

    func recoverPendingSignIn() async throws -> CodexiOSDeviceAuthStart? {
        try await recoverHandler()
    }

    func beginSignIn() async throws -> CodexiOSDeviceAuthStart {
        try await beginHandler()
    }

    func pollSignIn(flowID: String) async throws -> CodexiOSPollResult {
        pollCount += 1
        return try await pollHandler(flowID)
    }

    func cancelSignIn() async throws {
        cancelCount += 1
        try await cancelHandler()
    }

    func signOut() async throws {
        signOutCount += 1
        try await signOutHandler()
    }

    func fetchCallCount() -> Int {
        fetchCount
    }

    func pollCallCount() -> Int {
        pollCount
    }

    func signOutCallCount() -> Int {
        signOutCount
    }

    func cancelCallCount() -> Int {
        cancelCount
    }
}

actor FetchSequence {
    enum Result: Sendable {
        case success(CodexSnapshot)
        case failure(Int)
    }

    private var results: [Result]

    init(_ results: [Result]) {
        self.results = results
    }

    func next() throws -> CodexiOSSnapshotOutcome {
        let result = results.isEmpty ? .failure(500) : results.removeFirst()
        switch result {
        case .success(let snapshot):
            return .loaded(snapshot)
        case .failure(let status):
            throw CodexiOSError.requestFailed(status)
        }
    }
}

actor URLRecorder {
    private var values: [URL] = []

    func record(_ url: URL) {
        values.append(url)
    }

    func urls() -> [URL] {
        values
    }
}

@MainActor
final class CopyRecorder {
    private(set) var values: [String] = []

    func record(_ value: String) {
        values.append(value)
    }
}

/// No activity runs. The first recovery waits until it is released.
private actor HeldRecoveryLiveActivity: CodexiOSLiveActivityManaging {
    private let gate = LiveActivityCallGate()
    private(set) var isHolding = false
    private let state = CodexiOSLiveActivityRuntimeState(isAvailable: true, activityID: nil)

    func release() async { await gate.release() }
    func recover() async -> CodexiOSLiveActivityRuntimeState {
        isHolding = true
        await gate.wait()
        return state
    }
    func start(
        snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval
    ) async throws -> CodexiOSLiveActivityRuntimeState { state }
    func update(
        snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState { state }
    func markStale(
        snapshot: CodexSnapshot, showFiveHour: Bool, showUsedQuota: Bool, cadence: TimeInterval
    ) async -> CodexiOSLiveActivityRuntimeState { state }
    func redraw(showUsedQuota: Bool, failedCheckStartedAt: Date?) async -> CodexiOSLiveActivityRuntimeState { state }
    func stop() async -> CodexiOSLiveActivityRuntimeState { state }
}
