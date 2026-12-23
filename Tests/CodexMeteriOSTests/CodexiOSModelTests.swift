import ActivityKit
import XCTest
import CodexMeterCore
@testable import Codexex

@MainActor
private final class RecordingWakeRegistration: CodexiOSPushRegistering {
    private(set) var disableCount = 0
    private let relay: LiveActivityCallGate?
    /// `relay` keeps a removal waiting for its answer.
    init(relay: LiveActivityCallGate? = nil) { self.relay = relay }
    func enable() async {}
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

        XCTAssertEqual(snapshot.account.displayPlan, "PLUS")
        XCTAssertTrue(snapshot.showsFiveHourLimit)
    }

    func testPreviewDataUsesProTierForWeeklyPresentation() {
        let snapshot = CodexiOSPreviewData.snapshot(
            now: Date(timeIntervalSince1970: 1_800_000_000),
            planType: "PRO"
        )

        XCTAssertEqual(snapshot.account.displayPlan, "PRO")
        XCTAssertFalse(snapshot.showsFiveHourLimit)
        XCTAssertNil(snapshot.codexLimit?.fiveHourWindow)
        XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.remainingPercent, 60)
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        XCTAssertTrue(model.isCheckingSavedAccount)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.statusMessage, "Checking saved account.")
    }

    func testStoredPreviewModeIsSeededBeforeAsynchronousStart() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)

        let model = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: defaults,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.start()
        let fetchCount = await service.fetchCallCount()

        XCTAssertEqual(model.liveAccountState, .signedOut)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.canAutoRefresh)
        XCTAssertEqual(model.statusMessage, "Sign-in code expired. Start again.")
        XCTAssertEqual(fetchCount, 0)
    }

    func testSignedInLaunchCompletesWithoutSignedOutInterimState() async {
        let service = StubCodexiOSService(
            fetchHandler: {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: CodexiOSPreviewData.snapshot(), errorMessage: nil)
            }
        )
        let defaults = makeDefaults()
        let model = CodexiOSModel(
            service: service,
            defaults: defaults,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        XCTAssertTrue(model.isCheckingSavedAccount)

        await model.start()

        XCTAssertFalse(model.isCheckingSavedAccount)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertNotNil(model.snapshot)
        XCTAssertEqual(model.statusMessage, "Signed in.")
    }

    func testSignedOutLaunchOnlyShowsSignedOutAfterCheckFinishes() async {
        let service = StubCodexiOSService(
            fetchHandler: {
                CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: "Not signed in.")
            }
        )
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.start()

        XCTAssertFalse(model.isCheckingSavedAccount)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.hasCompletedOnboarding)
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.statusMessage, "Sign in with ChatGPT to read your Codex quota.")
    }

    func testPreviewModeSkipsLiveRefreshOnStart() async {
        let service = StubCodexiOSService(
            fetchHandler: {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: CodexiOSPreviewData.snapshot(), errorMessage: nil)
            }
        )
        let defaults = makeDefaults()
        let model = CodexiOSModel(
            service: service,
            defaults: defaults,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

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
            fetchHandler: {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: CodexiOSPreviewData.snapshot(), errorMessage: nil)
            },
            beginHandler: {
                CodexiOSDeviceAuthStart(flowID: "flow-1", verificationURL: url, userCode: "ABCD-1234")
            },
            pollHandler: { _ in
                .signedIn
            }
        )
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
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
        let defaults = makeDefaults()
        let service = StubCodexiOSService(
            beginHandler: {
                CodexiOSDeviceAuthStart(flowID: "flow-2", verificationURL: url, userCode: "WXYZ-9876")
            }
        )
        let model = CodexiOSModel(
            service: service,
            defaults: defaults,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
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
        let earlier = makeHistorySnapshot(capturedAt: now.addingTimeInterval(-7_200), usedPercent: 12)
        let last = makeHistorySnapshot(capturedAt: now.addingTimeInterval(-3_600), usedPercent: 34)
        let otherAccount = makeHistorySnapshot(
            capturedAt: now.addingTimeInterval(-60), usedPercent: 90, email: "history-b@example.test"
        )
        for snapshot in [earlier, last, otherAccount] { _ = await history.append(snapshot: snapshot) }
        let gate = SnapshotFetchGate()
        let service = StubCodexiOSService(fetchHandler: { await gate.wait() }, storedAccount: last.account)
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        XCTAssertTrue(CodexiOSShellView.showsLaunchLoading(for: model, hasCompletedOnboarding: true))

        let start = Task { @MainActor in await model.start() }
        while await service.fetchCallCount() == 0 { await Task.yield() }

        XCTAssertTrue(model.isCheckingSavedAccount)
        XCTAssertFalse(CodexiOSShellView.showsLaunchLoading(for: model, hasCompletedOnboarding: true))
        XCTAssertTrue(CodexiOSShellView.showsLaunchLoading(for: model, hasCompletedOnboarding: false))
        XCTAssertEqual(model.snapshot?.capturedAt, last.capturedAt)
        XCTAssertEqual(model.lastUpdatedAt, last.capturedAt)
        XCTAssertEqual(model.snapshot?.codexLimit?.weeklyWindow?.usedPercent, 34)
        XCTAssertEqual(model.snapshot?.codexLimit?.fiveHourWindow?.usedPercent, 34)
        XCTAssertEqual(model.usageHistory.compactMap { $0.weekly?.usedPercent }, [12, 34])

        let fresh = makeHistorySnapshot(capturedAt: now, usedPercent: 41)
        await gate.release(snapshot: fresh)
        await start.value

        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.snapshot, fresh)
        XCTAssertEqual(model.lastUpdatedAt, fresh.capturedAt)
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(
                outcomeHandler: {
                    .unavailable(message: "No internet connection.", hasStoredCredentials: true, retry: .immediate)
                },
                storedAccount: last.account
            ),
            defaults: makeDefaults(),
            historyStore: history,
            liveActivityManager: liveActivity,
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(),
            widgetPublisher: widgets,
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(
                outcomeHandler: {
                    .unavailable(message: "No internet connection.", hasStoredCredentials: true, retry: .immediate)
                },
                storedAccount: CodexAccount(authType: "chatgpt", email: "history-b@example.test", planType: "pro")
            ),
            defaults: makeDefaults(),
            historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(
                outcomeHandler: { .authExpired("Sign-in expired. Sign in again.") },
                storedAccount: last.account
            ),
            defaults: makeDefaults(),
            historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.start()

        XCTAssertEqual(model.liveAccountState, .authExpired)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.lastUpdatedAt)
        XCTAssertTrue(model.usageHistory.isEmpty)
    }

    func testRefreshUsesAuthModeInsteadOfStatusText() async {
        let service = StubCodexiOSService(
            fetchHandler: {
                CodexServiceSnapshotResponse(
                    authMode: .chatGPT,
                    snapshot: nil,
                    errorMessage: "OpenAI is rate-limiting requests. Try again soon."
                )
            }
        )
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.refresh()

        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.liveAccountState, .unavailable)
        XCTAssertEqual(model.statusMessage, "OpenAI is rate-limiting requests. Try again soon.")
        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertNil(model.snapshot)
    }

    func testRequestErrorsDoNotLeakRawResponseBody() async {
        let service = StubCodexiOSService(
            fetchHandler: {
                throw CodexiOSError.requestFailed(500)
            }
        )
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.refresh()

        XCTAssertEqual(model.errorMessage, "OpenAI is having trouble right now. Try again soon.")
        XCTAssertEqual(model.statusMessage, "OpenAI is having trouble right now. Try again soon.")
        XCTAssertFalse(model.statusMessage.contains("access_token"))
    }

    func testLaunchRecoversExistingActivityAndRefreshUpdatesIt() async {
        let defaults = makeDefaults()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel(
            service: makeSignedInService(),
            defaults: defaults,
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.start()

        XCTAssertTrue(model.hasCheckedLiveActivityAvailability)
        XCTAssertTrue(model.isLiveActivityAvailable)
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "existing")
        let launchCalls = await liveActivity.recordedCalls()
        XCTAssertEqual(launchCalls, [.recover, .update(showFiveHour: true)])

        await liveActivity.resetCalls()
        await model.refresh()

        let refreshCalls = await liveActivity.recordedCalls()
        XCTAssertEqual(refreshCalls, [.update(showFiveHour: true)])
        XCTAssertEqual(model.liveActivityID, "existing")
    }

    func testAuthorizationDeniedDoesNotClaimLiveActivityStarted() async {
        let defaults = makeDefaults()
        let unavailable = CodexiOSLiveActivityRuntimeState(
            isAvailable: false,
            activityID: nil
        )
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: unavailable,
            startState: unavailable
        )
        let model = CodexiOSModel(
            service: makeSignedInService(),
            defaults: defaults,
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let defaults = makeDefaults()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: nil),
            startState: .init(isAvailable: true, activityID: "started"),
            startDelay: .milliseconds(100)
        )
        let model = CodexiOSModel(
            service: makeSignedInService(),
            defaults: defaults,
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        await model.start()
        await liveActivity.resetCalls()

        let firstStart = Task { @MainActor in
            await model.startLiveActivity()
        }
        while model.isLiveActivityTransitioning == false {
            await Task.yield()
        }

        await model.startLiveActivity()
        await firstStart.value

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.start(showFiveHour: true)])
        XCTAssertFalse(model.isLiveActivityTransitioning)
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "started")
    }

    func testSuccessfulRefreshUpdatesSameRecoveredActivity() async {
        let snapshot = CodexiOSPreviewData.snapshot()
        let service = StubCodexiOSService(
            fetchHandler: {
                CodexServiceSnapshotResponse(
                    authMode: .chatGPT,
                    snapshot: snapshot,
                    errorMessage: nil
                )
            }
        )
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "same-id")
        )
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.refresh()

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.update(showFiveHour: true)])
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "same-id")
    }

    func testTransientRefreshMarksActivityStaleAndKeepsLastGoodSnapshot() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "same-id")
        )
        let model = CodexiOSModel(
            service: StubCodexiOSService(fetchHandler: {
                throw CodexiOSError.requestFailed(500)
            }),
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        let lastGood = CodexiOSPreviewData.snapshot()
        model.snapshot = lastGood

        await model.refresh()

        XCTAssertEqual(model.snapshot, lastGood)
        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [.markStale(showFiveHour: true)])
        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertEqual(model.liveActivityID, "same-id")
    }

    func testRefreshDiscoveredAuthLossEndsActivity() async {
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel(
            service: StubCodexiOSService(fetchHandler: {
                CodexServiceSnapshotResponse(
                    authMode: nil,
                    snapshot: nil,
                    errorMessage: "Not signed in."
                )
            }),
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(signOutHandler: {
                throw CodexiOSError.requestFailed(500)
            }),
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: push,
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
        )

        let signOut = Task { @MainActor in await model.signOut() }
        while push.disableCount == 0 { await Task.yield() }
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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: nil)
            ),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: push,
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
        )

        let start = Task { @MainActor in await model.start() }
        let deadline = Date().addingTimeInterval(3)
        while await service.fetchCallCount() == 0, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let fetchCount = await service.fetchCallCount()
        await relay.release()
        await start.value

        XCTAssertEqual(push.disableCount, 1)
        XCTAssertEqual(fetchCount, 1)
    }

    func testSignOutWinsOverAnInFlightStart() async {
        let defaults = makeDefaults()
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: nil),
            startState: .init(isAvailable: true, activityID: "orphan"),
            startDelay: .milliseconds(100)
        )
        let model = CodexiOSModel(
            service: makeSignedInService(),
            defaults: defaults,
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        await model.start()
        await liveActivity.resetCalls()

        let startTask = Task { @MainActor in
            await model.startLiveActivity()
        }
        while model.isLiveActivityTransitioning == false {
            await Task.yield()
        }
        let signOutTask = Task { @MainActor in
            await model.signOut()
        }
        await startTask.value
        await signOutTask.value

        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertNil(model.liveActivityID)
        XCTAssertEqual(model.liveAccountState, .signedOut)
        let calls = await liveActivity.recordedCalls()
        XCTAssertTrue(calls.contains(.stop))
    }

    func testDisablingPreviewEndsExistingActivityBeforeRefreshing() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "preview")
        )
        let model = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: defaults,
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        await model.start()
        await liveActivity.resetCalls()

        model.disablePreviewMode()
        while model.isLiveActivityTransitioning {
            await Task.yield()
        }
        await Task.yield()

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
        let model = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: defaults,
            historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: nil)
            ),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        await model.start()
        XCTAssertGreaterThan(model.usageHistory.count, 1)

        model.disablePreviewMode()
        while model.isLiveActivityTransitioning {
            await Task.yield()
        }

        // No account is active yet, so no series is shown; the stored one stays on disk under its own scope.
        XCTAssertTrue(model.usageHistory.isEmpty)
        let stored = await history.load(now: Date(), scope: realSnapshot.accountScope)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.fiveHour?.usedPercent, 21)
    }

    func testStaleActivityStaysStaleWhenFiveHourPresentationChanges() async {
        let defaults = makeDefaults()
        let sequence = FetchSequence([
            .success(CodexiOSPreviewData.snapshot()),
            .failure(500)
        ])
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "stale")
        )
        let model = CodexiOSModel(
            service: StubCodexiOSService(fetchHandler: {
                try await sequence.next()
            }),
            defaults: defaults,
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(
                fetchHandler: {
                    CodexServiceSnapshotResponse(
                        authMode: .chatGPT,
                        snapshot: CodexiOSPreviewData.snapshot(),
                        errorMessage: nil
                    )
                }
            ),
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(fetchHandler: {
                throw CodexiOSError.requestFailed(500)
            }),
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(),
            widgetPublisher: ResetTestWidgetPublisher(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: { .loaded(fiveHourOnly) }),
            defaults: makeDefaults(),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            ),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
        )

        await model.refresh()

        XCTAssertTrue(model.isLiveActivityRunning)
        XCTAssertTrue(model.isLiveActivityStale)
    }

    func testBackgroundReadingWithoutAWeeklyPeriodReportsSuccessUntilACheckFails() async {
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
        let sequence = FetchSequence([
            .success(CodexiOSPreviewData.snapshot()), .success(fiveHourOnly), .failure(500)
        ])
        let model = CodexiOSModel(
            service: StubCodexiOSService(fetchHandler: { try await sequence.next() }),
            defaults: makeDefaults(),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            ),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(),
            widgetPublisher: ResetTestWidgetPublisher(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: defaults,
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        await model.start()
        await liveActivity.resetCalls()

        await model.updateLiveActivityPresentation(showFiveHour: false, showUsedQuota: true)

        let calls = await liveActivity.recordedCalls()
        XCTAssertEqual(calls, [])
    }

    func testBackgroundRefreshUpdatesRecoveredLiveActivity() async {
        let service = StubCodexiOSService(
            fetchHandler: {
                CodexServiceSnapshotResponse(
                    authMode: .chatGPT,
                    snapshot: CodexiOSPreviewData.snapshot(),
                    errorMessage: nil
                )
            }
        )
        let liveActivity = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing")
        )
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: nil)
            ),
            pushRegistrationManager: push,
            widgetPublisher: ResetTestWidgetPublisher(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
        )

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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running")),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(),
            widgetPublisher: ResetTestWidgetPublisher(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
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

    func testSilentPushLeavesAPendingSignInAlone() async {
        let service = StubCodexiOSService(outcomeHandler: { .signedOut })
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: "running")),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(),
            widgetPublisher: ResetTestWidgetPublisher(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: { .signedOut }),
            defaults: makeDefaults(),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            ),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true }, copyTextAction: { _ in }
        )

        let success = await model.refreshLiveActivityInBackground()

        XCTAssertFalse(success)
        XCTAssertNil(model.lastUpdatedAt)
    }

    func testResetLocalDataClearsIOSSettings() throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CodexiOSSettingsKeys.hasCompletedOnboarding)
        defaults.set(true, forKey: CodexiOSSettingsKeys.previewModeEnabled)
        defaults.set(600, forKey: CodexiOSSettingsKeys.refreshIntervalSeconds)
        defaults.set("stored", forKey: "ios.summarySnoozeFingerprint")
        var clearedAPIKey = false

        try CodexiOSAppResetter.resetLocalData(
            defaults: defaults,
            clearTokens: {},
            clearPendingAuth: {},
            clearHistory: {},
            clearAPIKey: { clearedAPIKey = true },
            clearNotifications: {}
        )

        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.hasCompletedOnboarding))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.previewModeEnabled))
        XCTAssertNil(defaults.object(forKey: CodexiOSSettingsKeys.refreshIntervalSeconds))
        XCTAssertNil(defaults.object(forKey: "ios.summarySnoozeFingerprint"), "Keys of earlier versions go too.")
        XCTAssertTrue(clearedAPIKey)
    }

    func testTypedAuthExpiryRequiresSignInWithoutShowingNetworkError() async {
        let model = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: {
                .authExpired("Sign-in expired. Sign in again.")
            }),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: {
                .unavailable(
                    message: "OpenAI is rate-limiting requests. Try again soon.",
                    hasStoredCredentials: true,
                    retry: .init(retryAfter: retryAt, isTransient: true)
                )
            }),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let service = StubCodexiOSService(fetchHandler: {
            await gate.wait()
        })
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        let refresh = Task { @MainActor in await model.refresh() }
        while await service.fetchCallCount() == 0 { await Task.yield() }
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
        let service = StubCodexiOSService(fetchHandler: {
            await gate.wait()
        })
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        let refresh = Task { @MainActor in await model.refresh() }
        while await service.fetchCallCount() == 0 { await Task.yield() }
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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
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
        let reply = LiveActivityCallGate()
        let service = StubCodexiOSService(pollHandler: { _ in
            await reply.wait()
            return .pending("Still waiting.")
        })
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        await model.beginSignIn()
        let check = Task { @MainActor in await model.checkSignIn() }
        while await service.pollCallCount() == 0 { await Task.yield() }

        await model.restartSignIn()

        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertEqual(model.deviceCode, "CODE-0000")
        XCTAssertFalse(model.isSigningIn)
        await reply.release()
        await check.value
        XCTAssertTrue(model.hasPendingSignIn)
        XCTAssertFalse(model.isSigningIn)
    }

    func testOnboardingAnswersTheWidgetsRequestToConnect() async {
        let model = CodexiOSModel(
            service: makeSignedInService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        await model.handleWidgetLink(.connectSubscription)
        XCTAssertEqual(model.requestedWidgetLink, .connectSubscription)

        await model.refresh()

        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertNil(model.requestedWidgetLink)
    }

    func testCopyIsOnlyPerformedByExplicitCopyAction() async {
        let copyRecorder = CopyRecorder()
        let model = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { copyRecorder.record($0) }
        )

        await model.beginSignIn()
        XCTAssertTrue(copyRecorder.values.isEmpty)

        model.copyCode()
        XCTAssertEqual(copyRecorder.values, ["CODE-0000"])
    }

    func testFailedSafariOpenKeepsPendingSignInAndShowsManualRecovery() async {
        let copyRecorder = CopyRecorder()
        let model = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        let start = Task { @MainActor in await model.start() }
        while await liveActivity.recordedCalls().contains(.recover) == false {
            await Task.yield()
        }
        model.enablePreviewMode()
        let previewSnapshot = model.snapshot
        await recoverGate.release()
        await start.value
        var spins = 0
        while await liveActivity.recordedCalls().contains(.stop) == false, spins < 10_000 {
            spins += 1
            await Task.yield()
        }
        let pollCount = await service.pollCallCount()
        let calls = await liveActivity.recordedCalls()
        XCTAssertFalse(calls.contains(.update(showFiveHour: true)), "Sample readings must never reach a live activity")
        XCTAssertTrue(calls.contains(.stop), "Entering samples ends the recovered live activity")

        XCTAssertTrue(model.previewModeEnabled)
        XCTAssertEqual(model.snapshot, previewSnapshot)
        XCTAssertFalse(model.hasPendingSignIn)
        XCTAssertFalse(model.isLiveActivityRunning)
        XCTAssertEqual(pollCount, 0)

        await updateGate.release()
        spins = 0
        while model.isLiveActivityTransitioning, spins < 10_000 {
            spins += 1
            await Task.yield()
        }
        XCTAssertFalse(model.isLiveActivityTransitioning)
    }

    func testModelsUseOneProcessHistoryWriterByDefault() {
        let first = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        let second = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        XCTAssertTrue(first.historyStore === second.historyStore)
    }

    func testModelsUseOneProcessLiveActivityCoordinatorByDefault() {
        let first = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        let second = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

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
        let first = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            liveActivityCoordinator: coordinator,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        let second = CodexiOSModel(
            service: StubCodexiOSService(),
            defaults: makeDefaults(),
            liveActivityCoordinator: coordinator,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        let firstStart = Task { @MainActor in await first.start() }
        while await underlying.recordedCalls().filter({ $0 == .recover }).count != 1 {
            await Task.yield()
        }
        let secondStart = Task { @MainActor in await second.start() }
        while await coordinator.queuedOperationCount() == 0 {
            await Task.yield()
        }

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
        let background = CodexiOSModel(
            service: StubCodexiOSService(fetchHandler: { await backgroundGate.wait() }),
            defaults: makeDefaults(),
            liveActivityCoordinator: coordinator,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        let foreground = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: { .loaded(newer) }),
            defaults: makeDefaults(),
            liveActivityCoordinator: coordinator,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        let backgroundRefresh = Task { @MainActor in
            await background.refreshLiveActivityInBackground()
        }
        while await underlying.recordedCalls().contains(.recover) == false {
            await Task.yield()
        }
        await foreground.refresh()
        await backgroundGate.release(snapshot: older)
        _ = await backgroundRefresh.value

        let calls = await underlying.recordedCalls()
        XCTAssertEqual(calls.filter { $0 == .update(showFiveHour: true) }.count, 1)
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

    func testCancelledQueuedLiveActivityUpdateDoesNotReachActivityKitManager() async {
        let recoverGate = LiveActivityCallGate()
        let underlying = StubCodexiOSLiveActivityManager(
            state: .init(isAvailable: true, activityID: "existing"),
            recoverGate: recoverGate
        )
        let coordinator = CodexiOSLiveActivitySerialManager(manager: underlying)
        let snapshot = CodexiOSPreviewData.snapshot()

        let recover = Task { @Sendable in await coordinator.recover() }
        while await underlying.recordedCalls().contains(.recover) == false {
            await Task.yield()
        }
        let update = Task { @Sendable in
            await coordinator.update(
                snapshot: snapshot,
                showFiveHour: false,
                showUsedQuota: false,
                cadence: 300
            )
        }
        while await coordinator.queuedOperationCount() == 0 {
            await Task.yield()
        }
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
        let foreground = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: { .loaded(foregroundSnapshot) }),
            defaults: makeDefaults(),
            historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: nil)
            ),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
        let background = CodexiOSModel(
            service: StubCodexiOSService(outcomeHandler: { .loaded(backgroundSnapshot) }),
            defaults: makeDefaults(),
            historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: "running")
            ),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(fetchHandler: {
                throw CodexiOSError.requestFailed(500)
            }),
            defaults: makeDefaults(),
            liveActivityManager: liveActivity,
            backgroundRefreshScheduler: scheduler,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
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
        let model = CodexiOSModel(
            service: service,
            defaults: defaults,
            historyStore: history,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.resetApp()
        let signOutCount = await service.signOutCallCount()

        XCTAssertEqual(signOutCount, 1)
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
        let model = CodexiOSModel(
            service: StubCodexiOSService(signOutHandler: {
                throw CodexiOSError.secureStoreFailure("Keychain deletion failed.")
            }),
            defaults: defaults,
            historyStore: history,
            pushRegistrationManager: RecordingWakeRegistration(),
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )

        await model.resetApp()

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
        let model = CodexiOSModel(service: service, defaults: defaults, historyStore: history,
            liveActivityManager: StubCodexiOSLiveActivityManager(state: .init(isAvailable: true, activityID: nil)),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(), widgetPublisher: ResetTestWidgetPublisher(),
            apiMonitor: api, openURLAction: { _ in false }, copyTextAction: { _ in })
        XCTAssertTrue(model.previewModeEnabled)

        await model.resetApp()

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
        let model = makeWidgetModel(
            service: StubCodexiOSService(outcomeHandler: { refused }),
            widgets: widgets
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
        let model = makeWidgetModel(
            service: StubCodexiOSService(outcomeHandler: { .loaded(creditsOnly) }),
            widgets: widgets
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
        let model = makeWidgetModel(
            service: StubCodexiOSService(
                outcomeHandler: { refused },
                signOutHandler: { throw CodexiOSError.secureStoreFailure("Could not delete saved sign-in.") }
            ),
            widgets: widgets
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

    private func makeWidgetModel(
        service: StubCodexiOSService,
        widgets: HeldReadingWidgetPublisher
    ) -> CodexiOSModel {
        CodexiOSModel(
            service: service,
            defaults: makeDefaults(),
            historyStore: CodexUsageHistoryStore(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                    .appendingPathComponent("usage-history.json")
            ),
            liveActivityManager: StubCodexiOSLiveActivityManager(
                state: .init(isAvailable: true, activityID: nil)
            ),
            backgroundRefreshScheduler: StubBackgroundRefreshScheduler(),
            pushRegistrationManager: RecordingWakeRegistration(),
            widgetPublisher: widgets,
            apiMonitor: makeIsolatedMonitor(),
            openURLAction: { _ in true },
            copyTextAction: { _ in }
        )
    }

    private func makeIsolatedMonitor() -> OpenAIMonitorModel {
        OpenAIMonitorModel(client: OpenAIAPIClient(transport: { _ in
            XCTFail("Quota model tests must not perform provider API requests.")
            throw OpenAIAPIError.unavailable
        }), load: { nil }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in })
    }

    /// A signed-in subscription service; Live Activity tests need live readings because samples never reach an activity.
    private func makeSignedInService() -> StubCodexiOSService {
        StubCodexiOSService(
            fetchHandler: {
                CodexServiceSnapshotResponse(
                    authMode: .chatGPT,
                    snapshot: CodexiOSPreviewData.snapshot(),
                    errorMessage: nil
                )
            }
        )
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "CodexiOSModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeHistorySnapshot(
        capturedAt: Date,
        usedPercent: Double,
        email: String = "history-a@example.test",
        resetsAt: Date? = nil
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: capturedAt,
            executablePath: "Codexex iOS Tests",
            account: CodexAccount(authType: "chatgpt", email: email, planType: "pro"),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: usedPercent,
                        windowDurationMinutes: 300,
                        resetsAt: resetsAt
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: usedPercent,
                        windowDurationMinutes: 10_080,
                        resetsAt: resetsAt
                    )
                )
            ]
        )
    }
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
    private var continuation: CheckedContinuation<CodexServiceSnapshotResponse, Never>?
    private var queuedResponse: CodexServiceSnapshotResponse?

    func wait() async -> CodexServiceSnapshotResponse {
        if let queuedResponse {
            self.queuedResponse = nil
            return queuedResponse
        }
        return await withCheckedContinuation { continuation = $0 }
    }

    func release(snapshot: CodexSnapshot) {
        let response = CodexServiceSnapshotResponse(
            authMode: .chatGPT,
            snapshot: snapshot,
            errorMessage: nil
        )
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: response)
        } else {
            queuedResponse = response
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
    private var continuation: CheckedContinuation<Void, Never>?
    private var isReleased = false

    func wait() async {
        guard isReleased == false else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        isReleased = true
        continuation?.resume()
        continuation = nil
    }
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

actor StubCodexiOSLiveActivityManager: CodexiOSLiveActivityManaging {
    enum Call: Equatable, Sendable {
        case recover
        case start(showFiveHour: Bool)
        case update(showFiveHour: Bool)
        case markStale(showFiveHour: Bool)
        case redraw(showUsedQuota: Bool, afterFailure: Bool)
        case stop
    }

    private var state: CodexiOSLiveActivityRuntimeState
    private let startState: CodexiOSLiveActivityRuntimeState
    private let startDelay: Duration?
    private let recoverGate: LiveActivityCallGate?
    private let updateGate: LiveActivityCallGate?
    private let updateState: CodexiOSLiveActivityRuntimeState?
    private var calls: [Call] = []
    private var showUsedQuotaValues: [Bool] = []

    init(
        state: CodexiOSLiveActivityRuntimeState,
        startState: CodexiOSLiveActivityRuntimeState? = nil,
        startDelay: Duration? = nil,
        recoverGate: LiveActivityCallGate? = nil,
        updateGate: LiveActivityCallGate? = nil,
        updateState: CodexiOSLiveActivityRuntimeState? = nil
    ) {
        self.state = state
        self.startState = startState ?? state
        self.startDelay = startDelay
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
        showUsedQuotaValues.append(showUsedQuota)
        if let startDelay {
            try? await Task.sleep(for: startDelay)
        }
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

    func resetCalls() {
        calls = []
        showUsedQuotaValues = []
    }

    func recordedCalls() -> [Call] {
        calls
    }

    func recordedShowUsedQuota() -> [Bool] {
        showUsedQuotaValues
    }
}

actor StubCodexiOSService: CodexiOSServiceProtocol {
    typealias FetchHandler = @Sendable () async throws -> CodexServiceSnapshotResponse
    typealias OutcomeHandler = @Sendable () async throws -> CodexiOSSnapshotOutcome
    typealias BeginHandler = @Sendable () async throws -> CodexiOSDeviceAuthStart
    typealias PollHandler = @Sendable (String) async throws -> CodexiOSPollResult
    typealias SignOutHandler = @Sendable () async throws -> Void
    typealias RecoverHandler = @Sendable () async throws -> CodexiOSDeviceAuthStart?
    typealias CancelHandler = @Sendable () async throws -> Void

    private let fetchHandler: FetchHandler
    private let outcomeHandler: OutcomeHandler?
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
        fetchHandler: @escaping FetchHandler = {
            CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: nil)
        },
        outcomeHandler: OutcomeHandler? = nil,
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
        self.fetchHandler = fetchHandler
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
        if let outcomeHandler { return try await outcomeHandler() }
        let response = try await fetchHandler()
        if let snapshot = response.snapshot { return .loaded(snapshot) }
        guard response.authMode == .chatGPT else { return .signedOut }
        return .unavailable(
            message: response.errorMessage ?? "No quota data yet.",
            hasStoredCredentials: true,
            retry: .immediate
        )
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

    func next() throws -> CodexServiceSnapshotResponse {
        let result = results.isEmpty ? .failure(500) : results.removeFirst()
        switch result {
        case .success(let snapshot):
            return CodexServiceSnapshotResponse(
                authMode: .chatGPT,
                snapshot: snapshot,
                errorMessage: nil
            )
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
