import XCTest
import CodexMeterCore
@testable import CodexMeterApp

@MainActor
final class MacLifecycleAndSourceTests: XCTestCase {
    // MARK: #30 local activity follows its folder

    func testSwitchingFolderNeverShowsPreviousFoldersCoverage() async throws {
        let provider = QueuedLocalUsageProvider()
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
        let provider = QueuedLocalUsageProvider()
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

    func testResetStopsRefreshesAndCancelResumesThem() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: QueuedLocalUsageProvider())
        model.beginAppReset()
        await model.refreshNow(manual: true)
        XCTAssertNil(model.snapshot, "no display update while a reset is pending")

        model.cancelAppReset()
        await model.refreshNow(manual: true)
        XCTAssertNotNil(model.snapshot)
    }

    func testFinishedResetClearsPresentationAndKeepsUpdatesStopped() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: QueuedLocalUsageProvider())
        await model.refreshNow(manual: true)
        XCTAssertNotNil(model.snapshot)

        model.beginAppReset()
        model.finishAppReset()
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.hasCompletedOnboarding)
        XCTAssertTrue(model.isAppResetInProgress)
        await model.refreshNow(manual: true)
        XCTAssertNil(model.snapshot)
    }

    func testOrdinaryQuitStillOffersKeepRunningUntilAResetCompletes() {
        XCTAssertTrue(CodexAppTermination.allowsKeepRunningPrompt)
    }

    // MARK: #25 setup completes only on a confirmed connection or a deliberate sample

    func testFailedSignInStartLeavesSetupIncompleteAndResumable() async throws {
        let model = makeIsolatedModel(provider: QueuedLocalUsageProvider())
        XCTAssertFalse(model.hasCompletedOnboarding)
        model.startChatGPTSignIn()
        try await waitUntil { model.lastError != nil }
        XCTAssertFalse(model.hasCompletedOnboarding)
        XCTAssertTrue(model.canStartChatGPTSignIn, "the person can try again")
    }

    func testCancellingBeforeACodeLeavesSetupIncomplete() {
        let model = makeIsolatedModel(provider: QueuedLocalUsageProvider())
        model.cancelPendingChatGPTSignIn()
        XCTAssertFalse(model.hasCompletedOnboarding)
    }

    func testConfirmedConnectionAndSampleChoiceCompleteSetup() async {
        let connected = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: QueuedLocalUsageProvider())
        await connected.refreshNow(manual: true)
        XCTAssertTrue(connected.hasCompletedOnboarding)

        let sample = makeIsolatedModel(provider: QueuedLocalUsageProvider())
        sample.enablePreviewMode()
        XCTAssertTrue(sample.hasCompletedOnboarding)
    }

    func testUnresolvedStateNeverReadsLive() {
        let model = makeIsolatedModel(provider: QueuedLocalUsageProvider())
        XCTAssertNotEqual(model.designStateBadgeKind, .live)
    }

    func testConnectedSettingsNamesIdentityOnceThenPlan() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: QueuedLocalUsageProvider())
        await model.refreshNow(manual: true)
        XCTAssertEqual(model.accountHeadline, "person@synthetic.invalid")
        XCTAssertEqual(model.connectedPlanText, "PLUS plan")
        XCTAssertFalse(model.connectedPlanText.contains("synthetic.invalid"))
    }

    // MARK: #39 diagnostics

    func testDiagnosticsNamesUsedAndLeftUnknownResetAndMeasuredZero() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot(
                fiveHourUsed: 0, fiveHourReset: nil, weeklyUsed: 40)),
            provider: QueuedLocalUsageProvider())
        await model.refreshNow(manual: true)
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now.addingTimeInterval(600))

        XCTAssertTrue(report.contains("5-hour: 0% used, 100% left, reset unknown"), report)
        XCTAssertTrue(report.contains("Weekly: 40% used, 60% left, reset 2027"), report)
        XCTAssertFalse(report.contains("1970"), "no sentinel date")
        XCTAssertFalse(report.contains("0001"), "no sentinel date")
        XCTAssertTrue(report.contains("10 min ago"), report)
        for category in CodexDiagnosticsReport.categories {
            XCTAssertTrue(report.contains("\n\(category)\n"), "missing \(category)")
        }
    }

    func testDiagnosticsMarksMissingWindowUnavailableNotZero() async {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot(fiveHourUsed: nil)),
            provider: QueuedLocalUsageProvider())
        await model.refreshNow(manual: true)
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now)
        XCTAssertTrue(report.contains("5-hour: unavailable"), report)
    }

    func testDiagnosticsOmitsLocalNamesPathsAndEmail() async throws {
        let provider = QueuedLocalUsageProvider()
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
        let model = makeIsolatedModel(provider: QueuedLocalUsageProvider())
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now)
        XCTAssertTrue(report.contains("Latest reading: none yet"))
        XCTAssertTrue(report.contains("No allowance reading unavailable"))
        XCTAssertTrue(report.contains("Counts: unavailable"))
    }

    func testCopyReportsSuccessAndFailureInline() {
        let model = makeIsolatedModel(provider: QueuedLocalUsageProvider())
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
