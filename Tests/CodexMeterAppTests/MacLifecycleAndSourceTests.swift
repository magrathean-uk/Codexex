import Carbon
import os
import XCTest
import CodexMeterCore
import MagratheanTelemetry
@testable import CodexMeterApp

@MainActor
final class MacLifecycleAndSourceTests: XCTestCase {
    // MARK: #30 local activity follows its folder

    func testSwitchingFolderNeverShowsPreviousFoldersCoverage() async throws {
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(provider: provider)
        model.setCodexSessionsPath(LocalUsageFixtures.folderA)
        try await waitUntil { await provider.startedCount == 1 }
        await provider.finish(0, with: .available(LocalUsageFixtures.summary(tokens: 1_000)))
        try await waitUntil { model.localUsageSummary != nil }
        XCTAssertTrue(model.localUsageSettingsDetail.contains(LocalUsageFixtures.folderA))

        model.setCodexSessionsPath(LocalUsageFixtures.folderB)
        XCTAssertNil(model.localUsageSummary, "folder B starts without A's results")
        XCTAssertFalse(model.localUsageSettingsDetail.contains("1 file"))
        XCTAssertTrue(model.localUsageSettingsDetail.contains(LocalUsageFixtures.folderB))
        try await waitUntil { await provider.startedCount == 2 }
        await provider.finish(1, with: .unavailable("Folder B is unavailable."))
        try await waitUntil { model.localUsageLoadState == .unavailable("Folder B is unavailable.") }
        XCTAssertNil(model.localUsageSummary)
        XCTAssertTrue(model.localUsageSettingsDetail.contains("Folder B is unavailable."))
    }

    func testLateScanForOldFolderCannotOverwriteCurrentSelection() async throws {
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(provider: provider)
        model.setCodexSessionsPath(LocalUsageFixtures.folderA)
        try await waitUntil { await provider.startedCount == 1 }
        model.setCodexSessionsPath(LocalUsageFixtures.folderB)
        try await waitUntil { await provider.startedCount == 2 }

        await provider.finish(1, with: .available(LocalUsageFixtures.summary(tokens: 2_000)))
        try await waitUntil { model.localUsageSummary?.total.totalTokens == 2_000 }
        await provider.finish(0, with: .available(LocalUsageFixtures.summary(tokens: 1_000)))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.localUsageSummary?.total.totalTokens, 2_000)
    }

    func testRunningScanCannotWriteUnderSampleData() async throws {
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(provider: provider)
        model.setCodexSessionsPath(LocalUsageFixtures.folderA)
        try await waitUntil { await provider.startedCount == 1 }

        model.enablePreviewMode()
        let sampleTokens = model.localUsageSummary?.total.totalTokens
        await provider.finish(0, with: .available(LocalUsageFixtures.summary(tokens: 1_000)))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNotEqual(sampleTokens, 1_000)
        XCTAssertEqual(model.localUsageSummary?.total.totalTokens, sampleTokens)
    }

    func testStoppedLocalActivityDeletesItsIndexAndStartsOnlyWithAFolder() async throws {
        let suite = "MacLocalUsageTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CodexAppSettingsStore(defaults: defaults)
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(provider: provider, settingsStore: store)
        model.setCodexSessionsPath(LocalUsageFixtures.folderA)
        try await waitUntil { await provider.startedCount == 1 }
        await provider.finish(0, with: .available(LocalUsageFixtures.summary()))
        try await waitUntil { model.localUsageSummary != nil }

        model.stopReadingLocalSessions()
        XCTAssertTrue(model.isLocalUsageStopped)
        XCTAssertNil(model.localUsageSummary)
        XCTAssertEqual(model.localUsageLoadState, .idle)
        XCTAssertNil(store.codexSessionsPath)
        XCTAssertFalse(model.localUsageSettingsDetail.contains("sessions"), model.localUsageSettingsDetail)
        try await waitUntil { await provider.deletionCount == 1 }

        await model.refreshNow(manual: true)
        let relaunched = makeIsolatedModel(provider: provider, settingsStore: store)
        await relaunched.refreshNow(manual: true)
        for _ in 0..<20 { await Task.yield() }
        let scansWhileStopped = await provider.startedCount
        XCTAssertEqual(scansWhileStopped, 1)

        relaunched.setCodexSessionsPath(LocalUsageFixtures.folderB)
        XCTAssertFalse(relaunched.isLocalUsageStopped)
        try await waitUntil { await provider.startedCount == 2 }
    }

    func testScansThatATestHoldsAnswerLateAndEndWithIt() async throws {
        let provider = makeQueuedProvider()
        let scans = (0..<3).map { _ in Task { await provider.fetchLocalUsageSummary() } }
        try await waitUntil { await provider.heldCount == 3 }

        // A cancel alone releases none, because a real scan can still answer after it.
        for scan in scans { scan.cancel() }
        for _ in 0..<20 { await Task.yield() }
        let heldAfterCancel = await provider.heldCount
        XCTAssertEqual(heldAfterCancel, 3)
        await provider.finish(1, with: .unavailable("late"))
        let heldAfterOneAnswer = await provider.heldCount
        XCTAssertEqual(heldAfterOneAnswer, 2)

        // This is what the end of a test does, whether it passed, failed or threw.
        await provider.drain()
        var answers: [CodexLocalUsageFetchResult] = []
        for scan in scans { answers.append(await scan.value) }
        XCTAssertEqual(answers.filter { $0 == .unavailable("late") }.count, 1)
        XCTAssertEqual(answers.filter { $0 == IdleLocalUsageProvider.result }.count, 2)
        let later = await provider.fetchLocalUsageSummary()
        XCTAssertEqual(later, IdleLocalUsageProvider.result)
        let heldAtTheEnd = await provider.heldCount
        XCTAssertEqual(heldAtTheEnd, 0)
    }

    /// Leaves a scan held. Teardown blocks run in reverse order, so this one looks after the provider's own.
    func testTheEndOfATestReleasesTheScansItHolds() async throws {
        let created = OSAllocatedUnfairLock<QueuedLocalUsageProvider?>(initialState: nil)
        addTeardownBlock {
            let held = await created.withLock { $0 }?.heldCount
            XCTAssertEqual(held, 0)
        }
        let provider = makeQueuedProvider()
        created.withLock { $0 = provider }
        _ = Task { await provider.fetchLocalUsageSummary() }
        try await waitUntil { await provider.heldCount == 1 }
    }

    // MARK: menu bar state

    func testSampleDataIsNamedInTheTitleTooltipAndVoiceOverValue() {
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider())
        model.enablePreviewMode()
        let state = CodexStatusItemViewState(model: model)
        XCTAssertTrue(state.title.hasPrefix("Sample "), state.title)
        XCTAssertTrue(state.tooltip.hasPrefix("Sample data\n"), state.tooltip)
        XCTAssertTrue(state.accessibilityValue.hasPrefix("Sample "), state.accessibilityValue)
    }

    func testVoiceOverSaysLiveOnlyForAReading() async {
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider())
        XCTAssertTrue(CodexStatusItemViewState(model: model).accessibilityValue.hasSuffix(", No reading"))
        await model.refreshNow(manual: true)
        XCTAssertTrue(CodexStatusItemViewState(model: model).accessibilityValue.hasSuffix(", Not signed in"))

        let connected = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: IdleLocalUsageProvider())
        await connected.refreshNow(manual: true)
        XCTAssertEqual(CodexStatusItemViewState(model: connected).sourceStatus, "Live")
    }

    func testVoiceOverNamesAnAPIConnectionWithoutABalance() async {
        for (isAccepted, status) in [(false, "Not verified"), (true, "Verified")] {
            let monitor = makeIsolatedAPIMonitor(savedKey: true, isAccepted: isAccepted)
            let model = makeIsolatedModel(provider: IdleLocalUsageProvider(), apiMonitor: monitor)
            await model.refreshNow(manual: true)
            await monitor.waitForPendingRequest()
            XCTAssertEqual(CodexStatusItemViewState(model: model).sourceStatus, status)
        }
    }

    // MARK: notices and permission

    func testNoticesLeaveNotificationCentreWithTheirAccount() async throws {
        let suite = "MacNoticeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CodexAppSettingsStore(defaults: defaults)
        store.setQuotaNotificationReceipts(CodexQuotaNotificationReceipts(
            deliveredFingerprints: [.fiveHourPressure: "synthetic"], accountScope: "another-synthetic-account"))
        let delivery = PromptingNotificationDelivery()
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: IdleLocalUsageProvider(), settingsStore: store, notificationDelivery: delivery)

        await model.refreshNow(manual: true)
        XCTAssertEqual(delivery.removalCount, 1, "another account is signed in")

        model.signOut()
        try await waitUntil { model.isSigningOut == false }
        XCTAssertEqual(delivery.removalCount, 2, "signed out")

        _ = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        XCTAssertEqual(delivery.removalCount, 3, "reset")
    }

    func testLaunchAsksForNotificationPermissionOnlyWhenAlertsAreOn() async throws {
        for alertsAreOn in [true, false] {
            let suite = "MacNoticeTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = CodexAppSettingsStore(defaults: defaults)
            store.setQuotaNotificationsEnabled(alertsAreOn)
            let delivery = PromptingNotificationDelivery()
            let model = makeIsolatedModel(
                provider: IdleLocalUsageProvider(), settingsStore: store, notificationDelivery: delivery)

            await model.start()
            try await waitUntil { delivery.requests == [alertsAreOn] }
            delivery.answer(.authorized)
        }
    }

    func testActivationReadsThePermissionExceptWhileThePromptIsOpen() async throws {
        let delivery = PromptingNotificationDelivery()
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider(), notificationDelivery: delivery)
        model.setQuotaNotificationsEnabled(true)
        try await waitUntil { delivery.requests == [true] }
        XCTAssertTrue(model.isRequestingNotificationPermission)
        XCTAssertEqual(model.quotaNotificationStatusMessage, "Waiting for macOS notification permission.")

        model.refreshNotificationAuthorization()
        delivery.answer(.authorized)
        try await waitUntil { model.quotaNotificationsEnabled }
        XCTAssertFalse(model.isRequestingNotificationPermission)
        XCTAssertNil(model.quotaNotificationStatusMessage)

        model.refreshNotificationAuthorization()
        try await waitUntil { model.quotaNotificationAuthorizationState == .denied }
        XCTAssertFalse(model.quotaNotificationsEnabled)
        XCTAssertEqual(delivery.requests, [true, false])
    }

    // MARK: usage statistics

    func testTestRunsAreRecognisedSoTheyReportNothing() {
        XCTAssertTrue(CodexexTelemetry.isHostingTests)
    }

    func testSetupStatisticsNameTenMinutesAndAutomaticRefreshOff() {
        XCTAssertEqual(CodexexTelemetry.refreshLabel(600), "10m")
        XCTAssertEqual(CodexexTelemetry.refreshLabel(nil), "manual")
    }

    /// The telemetry package drops a value of the wrong form without a word, so every setup goes through its real
    /// reporter here and has to arrive whole. The requests go to a stand-in, never to the network.
    func testEverySetupValuePassesTheUsageFilter() async throws {
        let refreshes: [Int?] = CodexexTelemetry.refreshLabels.keys.sorted() + [nil]
        for (signedIn, apiKey) in [(true, true), (true, false), (false, true)] {
            for liveActivity in [true, false, nil] {
                for refresh in refreshes {
                    let data = try XCTUnwrap(CodexexTelemetry.setupData(
                        signedIn: signedIn, apiKey: apiKey, liveActivity: liveActivity, refreshSeconds: refresh))
                    let sent = try await sentSetup(data)
                    XCTAssertEqual(sent, data)
                }
            }
        }
        XCTAssertNil(CodexexTelemetry.setupData(signedIn: false, apiKey: false, liveActivity: nil, refreshSeconds: 60))
        // The filter is at work: a value with a space does not arrive.
        let filtered = try await sentSetup(["mode": "api", "refresh": "10 min"])
        XCTAssertEqual(filtered, ["mode": "api"])
    }

    /// The values of a `setup` event as the package sends them, two days after it was recorded.
    private func sentSetup(_ data: [String: UsageValue]) async throws -> [String: UsageValue] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bodies = OSAllocatedUnfairLock<[Data]>(initialState: [])
        let reporter = UsageReporter(
            configuration: .init(app: "codexex", appName: "Codexex", websiteID: "test", appVersion: "1.0",
                                 directory: directory),
            send: { request in
                bodies.withLock { $0.append(request.httpBody ?? Data()) }
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(), response)
            },
            pause: { _ in })
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        reporter.daily("setup", data, now: day)
        let count = await reporter.sendDue(now: day.addingTimeInterval(2 * 86_400), allowed: true)
        XCTAssertEqual(count, 1)
        struct Body: Decodable {
            struct Payload: Decodable {
                let name: String
                let data: [String: Value]
            }
            let payload: Payload
        }
        /// JSON as it is sent: plain text or a flag.
        struct Value: Decodable {
            let usage: UsageValue
            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                usage = if let flag = try? container.decode(Bool.self) { .bool(flag) }
                    else { .string(try container.decode(String.self)) }
            }
        }
        let body = try JSONDecoder().decode(Body.self, from: try XCTUnwrap(bodies.withLock { $0.first }))
        XCTAssertEqual(body.payload.name, "setup")
        return body.payload.data.mapValues(\.usage)
    }

    // MARK: #23 confirmed reset

    func testSuccessfulResetClearsPresentationThenTerminatesOnce() {
        var events: [String] = []
        let result = CodexAppResetter.resetAndQuit(
            disableLaunchAtLogin: { CodexLaunchAtLoginChangeResult(isEnabled: false, errorMessage: nil) },
            resetData: { .success },
            finish: { events.append("finish") },
            resume: { events.append("resume") },
            terminate: { events.append("terminate") })
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(events, ["finish", "terminate"])
    }

    func testPartialResetFailureResumesUpdatesAndDoesNotTerminate() {
        var events: [String] = []
        let result = CodexAppResetter.resetAndQuit(
            disableLaunchAtLogin: { CodexLaunchAtLoginChangeResult(isEnabled: false, errorMessage: nil) },
            resetData: { CodexAppResetResult(errors: ["Application data could not be deleted."]) },
            finish: { events.append("finish") },
            resume: { events.append("resume") },
            terminate: { events.append("terminate") })
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(events, ["resume"])
        XCTAssertTrue(result.message.contains("could not be deleted"))
    }

    func testSettingsSaysWhenTheSavedIndexCouldNotBeDeleted() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MacStopTests.\(suite)"))
        defer { defaults.removePersistentDomain(forName: "MacStopTests.\(suite)") }
        let settings = CodexAppSettingsStore(defaults: defaults)
        let service = ScriptedService(snapshot: SyntheticSnapshots.snapshot())
        let cleanStop = "Not reading. Choose a folder to start again."

        let provider = UndeletableIndexProvider(failures: 3)
        let model = makeIsolatedModel(service: service, provider: provider, suite: suite, settingsStore: settings)
        model.stopReadingLocalSessions()
        XCTAssertEqual(model.localUsageSettingsDetail, cleanStop)
        try await waitUntil { model.localUsageSettingsDetail != cleanStop }
        XCTAssertTrue(model.localUsageSettingsDetail.contains("could not be deleted"), model.localUsageSettingsDetail)
        XCTAssertTrue(model.localUsageSettingsDetail.contains("next launch"), model.localUsageSettingsDetail)

        // A check does not hide the failure, and it reads no session.
        await model.refreshNow(manual: true)
        XCTAssertTrue(model.localUsageSettingsDetail.contains("could not be deleted"))

        // Sample data hides it only while it is shown.
        model.enablePreviewMode()
        XCTAssertFalse(model.localUsageSettingsDetail.contains("could not be deleted"))
        model.disablePreviewMode(refreshAfterDisable: false)
        XCTAssertTrue(model.localUsageSettingsDetail.contains("could not be deleted"))
        // So does a reset that fails after the sign-in is gone.
        model.beginAppReset()
        _ = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        model.cancelAppReset()
        XCTAssertTrue(model.localUsageSettingsDetail.contains("could not be deleted"))

        // The next launch fails again, and the one after that deletes the index.
        for expectsFailure in [true, false] {
            let relaunched = makeIsolatedModel(service: service, provider: provider, suite: suite, settingsStore: settings)
            await relaunched.start()
            let attempts = expectsFailure ? 3 : 4
            try await waitUntil { await provider.deletions == attempts }
            try await waitUntil { (relaunched.localUsageSettingsDetail != cleanStop) == expectsFailure }
            XCTAssertTrue(relaunched.isLocalUsageStopped)
        }
        let scans = await provider.scans
        XCTAssertEqual(scans, 0)
    }

    func testAFailureDuringSampleDataIsShownAfterItUntilAFolderIsChosen() async throws {
        let provider = UndeletableIndexProvider(failures: 1)
        let model = makeIsolatedModel(provider: provider)
        model.stopReadingLocalSessions()
        model.enablePreviewMode()
        try await waitUntil { await provider.deletions == 1 }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(model.localUsageSettingsDetail.contains("could not be deleted"))
        model.disablePreviewMode(refreshAfterDisable: false)
        XCTAssertTrue(model.localUsageSettingsDetail.contains("could not be deleted"), model.localUsageSettingsDetail)

        model.setCodexSessionsPath(LocalUsageFixtures.folderA)
        XCTAssertFalse(model.localUsageSettingsDetail.contains("could not be deleted"), model.localUsageSettingsDetail)
        try await waitUntil { await provider.scans == 1 }
    }

    func testResetStopsRefreshesAndCancelResumesThem() async throws {
        let sleeps = OSAllocatedUnfairLock(initialState: [TimeInterval]())
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: provider,
            clock: CodexMenuBarClock(now: { SyntheticSnapshots.now }, sleep: { seconds in
                sleeps.withLock { $0.append(seconds) }
                try await Task.sleep(for: .seconds(3600))
            }))
        func refreshTurns() -> Int { sleeps.withLock { $0.filter { $0 == 300 }.count } }
        await model.start()
        try await waitUntil { await provider.startedCount == 1 }
        try await waitUntil { refreshTurns() == 1 }

        model.beginAppReset()
        await model.refreshNow(manual: true)
        for _ in 0..<20 { await Task.yield() }
        let scansDuringReset = await provider.startedCount
        XCTAssertEqual(scansDuringReset, 1, "nothing is updated while a reset is pending")

        model.cancelAppReset()
        try await waitUntil { await provider.startedCount == 2 }
        try await waitUntil { refreshTurns() == 2 }
        XCTAssertNotNil(model.snapshot)
    }

    func testUnfinishedResetNoLongerShowsWhatItDeleted() async throws {
        let suite = "MacResetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CodexAppSettingsStore(defaults: defaults)
        store.setRefreshIntervalSeconds(600)
        let isKeySaved = OSAllocatedUnfairLock(initialState: true)
        let monitor = OpenAIMonitorModel(
            client: OpenAIAPIClient { _ in throw OpenAIAPIError.unavailable },
            load: { isKeySaved.withLock { $0 } ? OpenAIAPICredential(key: "sk-test-fixture", kind: .regular) : nil },
            persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: IdleLocalUsageProvider(), settingsStore: store, apiMonitor: monitor)
        await model.refreshNow(manual: true)
        XCTAssertTrue(model.isSignedIn)

        model.beginAppReset()
        _ = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        store.removeAll()
        isKeySaved.withLock { $0 = false }
        model.cancelAppReset()

        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.apiMonitor.hasKey)
        XCTAssertEqual(model.refreshIntervalSeconds, 300)
    }

    /// A check still saves its reading while the person resets the app.
    func testAResetWaitsForAHistoryWriteAndNothingComesBackAfterIt() async throws {
        for step in HistoryWriteGate.Step.allCases {
            let (folder, files) = try makeHistoryFolder(holding: step)
            defer { files.release() }
            defer { try? FileManager.default.removeItem(at: folder) }
            let suite = "MacResetTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let repository = CodexHistoryRepository(store: CodexUsageHistoryStore(
                fileManager: HeldFileManager(gate: files), fileURL: folder.appendingPathComponent("usage-history.json")))
            let provider = makeQueuedProvider()
            let snapshot = currentSnapshot()
            let model = makeIsolatedModel(
                service: ScriptedService(snapshot: snapshot), provider: provider,
                settingsStore: CodexAppSettingsStore(defaults: defaults), historyRepository: repository)
            let check = Task { await model.refreshNow(manual: true) }
            try await waitUntil { files.isHolding }

            model.beginAppReset()
            var isCleared = false
            let clearing = Task {
                let failure = await model.clearHelperStateForAppReset(clearWebsiteData: {})
                isCleared = true
                return failure
            }
            // This one is waiting for the running write and must not start one of its own.
            let queued = Task { await repository.append(snapshot: snapshot) }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(isCleared, "\(step): nothing may be deleted while the write runs")
            files.release()
            let failure = await clearing.value
            XCTAssertNil(failure)
            let result = CodexAppResetter.resetLocalData(
                defaults: defaults, applicationSupportURL: folder, bundleIdentifier: nil, deleteCredential: {})
            XCTAssertEqual(result, .success)
            model.finishAppReset()

            await check.value
            let late = await queued.value
            XCTAssertTrue(late.samples.isEmpty)
            _ = await repository.load(snapshot: snapshot)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "\(step)")
            XCTAssertTrue(model.usageHistory.isEmpty)
            let deletions = await provider.deletionCount
            XCTAssertEqual(deletions, 1, "The index of the local activity is in the same folder.")
            let relaunched = await CodexUsageHistoryStore(fileURL: folder.appendingPathComponent("usage-history.json"))
                .loadAll()
            XCTAssertTrue(relaunched.isEmpty)
        }
    }

    func testAResetThatFailsBeforeItDeletesAnythingKeepsTheHistory() async throws {
        let (folder, files) = try makeHistoryFolder(holding: nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = CodexHistoryRepository(store: CodexUsageHistoryStore(
            fileManager: HeldFileManager(gate: files), fileURL: folder.appendingPathComponent("usage-history.json")))
        let snapshot = currentSnapshot()
        let model = makeIsolatedModel(
            service: LockedSignOutService(snapshot: snapshot),
            provider: makeQueuedProvider(), historyRepository: repository)
        await model.refreshNow(manual: true)
        XCTAssertEqual(model.usageHistory.count, 1)

        model.beginAppReset()
        let failure = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        XCTAssertNotNil(failure)
        let whileClosed = await repository.load(snapshot: snapshot)
        XCTAssertTrue(whileClosed.samples.isEmpty)
        model.cancelAppReset()
        try await waitUntil { model.isRefreshing == false }

        let kept = await repository.load(snapshot: snapshot)
        XCTAssertEqual(kept.samples.count, 1)
    }

    func testAReadingAskedForBeforeAResetIsNotSavedAfterIt() async throws {
        let (folder, files) = try makeHistoryFolder(holding: .folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("usage-history.json")
        let repository = CodexHistoryRepository(store: CodexUsageHistoryStore(fileManager: HeldFileManager(gate: files), fileURL: file))
        let snapshot = currentSnapshot()
        let service = SingleAnswerService(snapshot: snapshot)
        let model = makeIsolatedModel(
            service: service, provider: IdleLocalUsageProvider(), historyRepository: repository)
        // Keeps the store busy, so that the reading of the check has to wait for its turn.
        let running = Task { await repository.load(snapshot: snapshot) }
        defer { files.release() }
        try await waitUntil { files.isHolding }
        let check = Task { await model.refreshNow(manual: true) }
        try await waitUntil { service.hasAnswered }

        model.beginAppReset()
        model.cancelAppReset()
        files.release()
        _ = await running.value
        await check.value

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let later = await repository.append(snapshot: snapshot, generation: repository.generation)
        XCTAssertEqual(later.samples.count, 1, "Work asked for after the reset is saved.")
    }

    func testAClosedStoreDoesNotClearItsFile() async throws {
        let (folder, _) = try makeHistoryFolder(holding: nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("usage-history.json")
        let store = CodexUsageHistoryStore(fileURL: file)
        _ = await store.append(snapshot: SyntheticSnapshots.snapshot(), now: SyntheticSnapshots.now)

        store.close()
        try await store.clear()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        store.reopen(discardingUnsaved: false)
        try await store.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// A reading that could not be saved waits in memory. It goes with the file when a reset deletes that.
    func testAReadingInMemoryComesBackOnlyIfNothingWasDeleted() async throws {
        for wasDeleted in [false, true] {
            let (folder, _) = try makeHistoryFolder(holding: nil)
            func setPermissions(_ value: Int) throws {
                try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: value)], ofItemAtPath: folder.path)
            }
            defer {
                try? setPermissions(0o700)
                try? FileManager.default.removeItem(at: folder)
            }
            let store = CodexUsageHistoryStore(fileURL: folder.appendingPathComponent("usage-history.json"))
            let snapshot = SyntheticSnapshots.snapshot()
            _ = await store.load(now: SyntheticSnapshots.now, scope: nil)
            try setPermissions(0o500)
            let unsaved = await store.append(snapshot: snapshot, now: SyntheticSnapshots.now)
            XCTAssertEqual(unsaved.count, 1)
            try setPermissions(0o700)

            store.close()
            await store.finishRunningCall()
            store.reopen(discardingUnsaved: wasDeleted)
            let after = await store.load(now: SyntheticSnapshots.now, scope: snapshot.accountScope)
            XCTAssertEqual(after.count, wasDeleted ? 0 : 1)
        }
    }

    /// The model saves with the real time, which leaves out readings from the future.
    private func currentSnapshot() -> CodexSnapshot {
        let base = SyntheticSnapshots.snapshot()
        return CodexSnapshot(
            capturedAt: Date(), executablePath: base.executablePath, account: base.account, limits: base.limits)
    }

    private func makeHistoryFolder(holding step: HistoryWriteGate.Step?) throws -> (URL, HistoryWriteGate) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacReset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Replacing a damaged file is a write that passes through the file manager.
        if step == .write { try Data("damaged".utf8).write(to: folder.appendingPathComponent("usage-history.json")) }
        return (folder, HistoryWriteGate(holding: step))
    }

    func testFinishedResetClearsPresentationAndKeepsUpdatesStopped() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: IdleLocalUsageProvider())
        await model.refreshNow(manual: true)
        XCTAssertNotNil(model.snapshot)

        model.beginAppReset()
        model.finishAppReset()
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.hasCompletedOnboarding)
        await model.refreshNow(manual: true)
        XCTAssertNil(model.snapshot)
    }

    func testOrdinaryQuitStillOffersKeepRunningUntilAResetCompletes() {
        XCTAssertTrue(CodexAppTermination.allowsKeepRunningPrompt)
    }

    func testLogOutRestartAndShutdownSkipTheKeepRunningChoice() {
        let quit = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        XCTAssertFalse(CodexAppTermination.endsSession(quit))

        quit.setAttribute(NSAppleEventDescriptor(enumCode: OSType(kAEShutDown)), forKeyword: AEKeyword(kAEQuitReason))
        XCTAssertTrue(CodexAppTermination.endsSession(quit))
    }

    // MARK: #25 setup completes only on a confirmed connection or a deliberate sample

    func testFailedSignInStartLeavesSetupIncompleteAndResumable() async throws {
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider())
        XCTAssertFalse(model.hasCompletedOnboarding)
        model.startChatGPTSignIn()
        try await waitUntil { model.lastError != nil }
        XCTAssertFalse(model.hasCompletedOnboarding)
        XCTAssertTrue(model.canStartChatGPTSignIn, "the person can try again")
    }

    func testCancellingBeforeACodeLeavesSetupIncomplete() {
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider())
        model.cancelPendingChatGPTSignIn()
        XCTAssertFalse(model.hasCompletedOnboarding)
    }

    func testConfirmedConnectionAndSampleChoiceCompleteSetup() async {
        let connected = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: IdleLocalUsageProvider())
        await connected.refreshNow(manual: true)
        XCTAssertTrue(connected.hasCompletedOnboarding)

        let sample = makeIsolatedModel(provider: IdleLocalUsageProvider())
        sample.enablePreviewMode()
        XCTAssertTrue(sample.hasCompletedOnboarding)
    }

    func testSavedAPIKeyCountsAsFinishedSetup() {
        XCTAssertTrue(makeIsolatedModel(provider: IdleLocalUsageProvider()).needsSetup)
        let connected = makeIsolatedModel(
            provider: IdleLocalUsageProvider(), apiMonitor: makeIsolatedAPIMonitor(savedKey: true))
        XCTAssertFalse(connected.needsSetup)
    }

    func testUnresolvedStateNeverReadsLive() {
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider())
        XCTAssertNotEqual(model.designStateBadgeKind, .live)
    }

    func testConnectedSettingsNamesIdentityOnceThenPlan() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: IdleLocalUsageProvider())
        await model.refreshNow(manual: true)
        XCTAssertEqual(model.accountHeadline, "person@synthetic.invalid")
        XCTAssertEqual(model.connectedPlanText, "Plus plan")
        XCTAssertFalse(model.connectedPlanText.contains("synthetic.invalid"))
    }

    func testUnassignedReadingsChangeThePopupHeightButNotInSampleData() async throws {
        let suite = UUID().uuidString
        let history = IsolatedModelStorage.historyURL(suite: suite)
        try FileManager.default.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: history.deletingLastPathComponent()) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let unassigned = CodexUsageHistorySample(
            capturedAt: Date().addingTimeInterval(-86_400), fiveHour: nil,
            weekly: .init(usedPercent: 88, windowDurationMinutes: 10_080, resetsAt: nil))
        try encoder.encode([unassigned]).write(to: history)
        let synthetic = SyntheticSnapshots.snapshot()
        let snapshot = CodexSnapshot(
            capturedAt: Date(), executablePath: synthetic.executablePath,
            account: synthetic.account, limits: synthetic.limits)
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: snapshot), provider: makeQueuedProvider(), suite: suite)
        XCTAssertFalse(CodexPopupSizingState(model: model, maxHeight: 600).hasUnassignedHistory)

        await model.refreshNow(manual: true)
        XCTAssertEqual(model.usageHistory.map { $0.weekly?.usedPercent }, [40])
        XCTAssertTrue(CodexPopupSizingState(model: model, maxHeight: 600).hasUnassignedHistory)

        model.enablePreviewMode()
        XCTAssertFalse(CodexPopupSizingState(model: model, maxHeight: 600).hasUnassignedHistory)
    }

    // MARK: #39 diagnostics

    func testDiagnosticsNamesUsedAndLeftUnknownResetAndMeasuredZero() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot(
                fiveHourUsed: 0, fiveHourReset: nil, weeklyUsed: 40)),
            provider: IdleLocalUsageProvider())
        await model.refreshNow(manual: true)
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now.addingTimeInterval(600))

        XCTAssertTrue(report.contains("5-hour: 0% used, 100% left, reset unknown"), report)
        XCTAssertTrue(report.contains("Weekly: 40% used, 60% left, reset 2027"), report)
        XCTAssertFalse(report.contains("1970"), "no sentinel date")
        XCTAssertFalse(report.contains("0001"), "no sentinel date")
        XCTAssertTrue(report.contains("10 min ago"), report)
        for category in ["Version", "Refresh", "Sources", "Allowance", "Forecast", "Local activity"] {
            XCTAssertTrue(report.contains("\n\(category)\n"), "missing \(category)")
        }
    }

    func testDiagnosticsMarksMissingWindowUnavailableNotZero() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot(fiveHourUsed: nil)),
            provider: IdleLocalUsageProvider())
        await model.refreshNow(manual: true)
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now)
        XCTAssertTrue(report.contains("5-hour: unavailable"), report)
    }

    func testDiagnosticsOmitsLocalNamesPathsAndEmail() async throws {
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()), provider: provider)
        model.setCodexSessionsPath(LocalUsageFixtures.folderA)
        await model.refreshNow(manual: true)
        try await waitUntil { await provider.startedCount >= 1 }
        await provider.finish(0, with: .available(LocalUsageFixtures.summary()))
        try await waitUntil { model.localUsageSummary != nil }

        let report = model.diagnosticsReport(now: SyntheticSnapshots.now)
        for forbidden in [
            LocalUsageFixtures.projectName, LocalUsageFixtures.modelName, "/synthetic",
            "person@synthetic.invalid", "Synthetic Label",
        ] {
            XCTAssertFalse(report.contains(forbidden), "report leaks \(forbidden)")
        }
        XCTAssertTrue(report.contains("Sessions: 1"))
        XCTAssertTrue(report.contains("Version"))
    }

    func testDiagnosticsWithoutAnyReadingSaysUnavailableAndNone() {
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider())
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now)
        XCTAssertTrue(report.contains("Latest reading: none yet"))
        XCTAssertTrue(report.contains("No allowance reading unavailable"))
        XCTAssertTrue(report.contains("Counts: unavailable"))
    }

    func testCopyReportsSuccessAndFailureInline() {
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider())
        var copied: String?
        model.copyDiagnosticsReport(write: { copied = $0; return true })
        XCTAssertEqual(model.diagnosticsStatusMessage, "Copied to the clipboard.")
        XCTAssertFalse(model.diagnosticsCopyFailed)
        XCTAssertTrue(copied?.hasPrefix("Codexex Diagnostics") == true)

        model.copyDiagnosticsReport(write: { _ in false })
        XCTAssertTrue(model.diagnosticsCopyFailed)
        XCTAssertTrue(model.diagnosticsStatusMessage?.contains("Could not copy") == true)
    }

    func testSettingsDescriptionNamesWhatTheReportOmits() {
        let text = CodexDiagnosticsReport.scopeDescription
        for term in ["version", "refresh", "allowance", "email", "project names", "folder paths"] {
            XCTAssertTrue(text.contains(term), "description misses \(term)")
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 2, _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .seconds(0.01))
        }
        XCTFail("Timed out waiting for condition")
    }
}

/// Holds the thread that uses the history file until the test releases it.
private final class HistoryWriteGate: Sendable {
    /// Before the folder is created, or in the middle of a write.
    enum Step: CaseIterable { case folder, write }

    private let state: OSAllocatedUnfairLock<(step: Step?, isHolding: Bool)>
    private let gate = DispatchSemaphore(value: 0)
    var isHolding: Bool { state.withLock { $0.isHolding } }

    /// Holds the first call of this step. Nil holds nothing.
    init(holding step: Step?) {
        state = OSAllocatedUnfairLock(initialState: (step, false))
    }

    func release() { gate.signal() }

    func hold(_ step: Step) {
        let holds = state.withLock { state in
            guard state.step == step else { return false }
            state = (nil, true)
            return true
        }
        if holds { gate.wait() }
    }
}

private final class HeldFileManager: FileManager, @unchecked Sendable {
    private let gate: HistoryWriteGate

    init(gate: HistoryWriteGate) {
        self.gate = gate
        super.init()
    }

    override func createDirectory(
        at url: URL, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        gate.hold(.folder)
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    override func linkItem(at srcURL: URL, to dstURL: URL) throws {
        gate.hold(.write)
        try super.linkItem(at: srcURL, to: dstURL)
    }
}

/// Answers one check with a reading. It runs on the main actor, so a test that sees `hasAnswered` there
/// knows that the model has gone on to save the reading.
@MainActor
private final class SingleAnswerService: CodexServiceClient {
    private let snapshot: CodexSnapshot
    private(set) var hasAnswered = false

    init(snapshot: CodexSnapshot) { self.snapshot = snapshot }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        guard hasAnswered == false else { throw SyntheticFailure() }
        hasAnswered = true
        return CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
    }
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw SyntheticFailure() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw SyntheticFailure() }
    func signOut() async throws {}
}

private struct LockedSignOutService: CodexServiceClient {
    let snapshot: CodexSnapshot
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
    }
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw SyntheticFailure() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw SyntheticFailure() }
    func signOut() async throws { throw SyntheticFailure() }
}

/// Keeps a permission prompt open until the test answers it. A read without a prompt says that macOS blocks alerts.
@MainActor
private final class PromptingNotificationDelivery: CodexQuotaNotificationDelivering {
    private(set) var requests: [Bool] = []
    private var prompt: CheckedContinuation<CodexNotificationAuthorizationState, Never>?
    private let removals = OSAllocatedUnfairLock(initialState: 0)
    nonisolated var removalCount: Int { removals.withLock { $0 } }

    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        requests.append(requestIfNeeded)
        guard requestIfNeeded else { return .denied }
        return await withCheckedContinuation { prompt = $0 }
    }

    func answer(_ state: CodexNotificationAuthorizationState) {
        prompt?.resume(returning: state)
        prompt = nil
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] { [] }

    nonisolated func removeAllDelivered() {
        removals.withLock { $0 += 1 }
    }
}

/// Cannot delete the saved index the first few times.
private actor UndeletableIndexProvider: CodexLocalUsageProviding {
    private let failures: Int
    private(set) var deletions = 0
    private(set) var scans = 0

    init(failures: Int) { self.failures = failures }

    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult {
        scans += 1
        return .unavailable("Nothing may be read.")
    }

    func deleteLocalUsageIndex() async throws {
        deletions += 1
        if deletions <= failures { throw CocoaError(.fileWriteNoPermission) }
    }
}
