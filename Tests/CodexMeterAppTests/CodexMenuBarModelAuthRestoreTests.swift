import XCTest
import Observation
import os
@testable import CodexMeterApp
@testable import CodexMeterCore

@MainActor
final class CodexMenuBarModelAuthRestoreTests: XCTestCase {
    func testRefreshFailureDoesNotResolveAuthToSignedOut() async {
        let model = testModel(service: FailingService())

        await model.refreshNow()

        XCTAssertFalse(model.hasResolvedAuthState)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.lastError, "network down")
        XCTAssertEqual(model.authStatusMessage, "Ready.")
    }

    func testSignedOutResponseIsAccountStateInsteadOfRefreshError() async {
        let model = testModel(service: SignedOutService())

        await model.refreshNow()

        XCTAssertTrue(model.hasResolvedAuthState)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.statusCardTitle, "Sign in required")
        XCTAssertEqual(model.statusCardMessage, "Not signed in. Use the button below.")
        XCTAssertEqual(model.designStateBadgeKind, .signedOut)
    }

    func testRefreshRetriesChatGPTUntilItIsKnownToBeSignedOut() async {
        let unanswered = testModel(service: FailingService(), savedAPIKey: true)
        await unanswered.refreshNow()
        XCTAssertFalse(unanswered.refreshesAPIOnly)

        let signedOut = testModel(service: SignedOutService(), savedAPIKey: true)
        await signedOut.refreshNow()
        XCTAssertTrue(signedOut.refreshesAPIOnly)
    }

    func testFailedChatGPTCheckDoesNotHideAVerifiedAPIConnection() async {
        for (isAccepted, status) in [(true, "Verified"), (false, "No reading")] {
            let monitor = makeIsolatedAPIMonitor(savedKey: true, isAccepted: isAccepted)
            let model = makeIsolatedModel(
                service: FailingService(),
                provider: StaticLocalUsageProvider(summary: nil),
                apiMonitor: monitor
            )
            await model.refreshNow(manual: true)
            await monitor.waitForPendingRequest()

            let state = CodexStatusItemViewState(model: model)
            XCTAssertFalse(model.hasResolvedAuthState)
            XCTAssertEqual(state.sourceStatus, status)
            XCTAssertEqual(state.apiIsValidated, isAccepted)
            XCTAssertTrue(state.tooltip.contains("network down"), state.tooltip)
        }
    }

    func testVerifiedAPIConnectionWaitsForTheFirstChatGPTAnswer() async {
        let monitor = makeIsolatedAPIMonitor(savedKey: true, isAccepted: true)
        let model = makeIsolatedModel(provider: StaticLocalUsageProvider(summary: nil), apiMonitor: monitor)
        monitor.refresh()
        await monitor.waitForPendingRequest()

        XCTAssertTrue(monitor.isValidated)
        XCTAssertFalse(CodexStatusItemViewState(model: model).apiIsValidated)
    }

    func testRemovedLoginItemClearsTheApprovalInstruction() {
        let model = testModel(service: FailingService())
        model.setLaunchAtLoginEnabled(true, change: { _ in
            CodexLaunchAtLoginChangeResult(isEnabled: false, errorMessage: nil, requiresApproval: true)
        })

        model.refreshLaunchAtLoginStatus(isEnabled: false, requiresApproval: true)
        XCTAssertTrue(model.launchAtLoginNeedsApproval)
        XCTAssertNotNil(model.launchAtLoginStatusMessage)

        model.refreshLaunchAtLoginStatus(isEnabled: false, requiresApproval: false)
        XCTAssertFalse(model.launchAtLoginEnabled)
        XCTAssertFalse(model.launchAtLoginNeedsApproval)
        XCTAssertNil(model.launchAtLoginStatusMessage)
    }

    /// The app may start while macOS still waits for approval; no registration in this run has said so.
    func testAFreshModelShowsTheApprovalThatIsStillPending() {
        for (isEnabled, requiresApproval) in [(true, false), (false, false), (false, true)] {
            let model = testModel(service: FailingService())

            model.refreshLaunchAtLoginStatus(isEnabled: isEnabled, requiresApproval: requiresApproval)

            XCTAssertEqual(model.launchAtLoginEnabled, isEnabled)
            XCTAssertEqual(model.launchAtLoginNeedsApproval, requiresApproval)
            XCTAssertEqual(
                model.launchAtLoginStatusMessage,
                requiresApproval ? "Allow Codexex under Login Items in System Settings." : nil)
        }
    }

    func testActivationKeepsALaunchAtLoginFailure() {
        let model = testModel(service: FailingService())
        model.setLaunchAtLoginEnabled(true, change: { _ in
            CodexLaunchAtLoginChangeResult(isEnabled: false, errorMessage: "synthetic failure")
        })

        model.refreshLaunchAtLoginStatus(isEnabled: false, requiresApproval: false)

        XCTAssertTrue(model.launchAtLoginStatusMessage?.contains("synthetic failure") == true)
    }

    func testExpiredSignInIsExplainedUntilTheNextSignIn() async {
        let expired = "Your ChatGPT sign-in expired or was revoked. Sign in again."
        let service = SequenceSnapshotService(responses: [
            CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: expired),
            CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: "Not signed in."),
            CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: makeRiskSnapshot(), errorMessage: nil)
        ])
        let model = testModel(service: service, savedAPIKey: true)

        await model.refreshNow(manual: true)
        await model.refreshNow(manual: true)
        XCTAssertEqual(model.expiredSignInMessage, expired)
        XCTAssertEqual(model.statusCardMessage, expired)
        XCTAssertTrue(CodexStatusItemViewState(model: model).tooltip.contains(expired))

        await model.refreshNow(manual: true)
        XCTAssertNil(model.expiredSignInMessage)
    }

    func testPreviewModeWithSampleQuotaStartsOnSafeSummary() {
        let model = testModel(service: FailingService())

        model.enablePreviewMode()

        XCTAssertNotNil(model.snapshot)
        XCTAssertFalse(model.shouldShowStatusCard)
        XCTAssertEqual(model.popupSummary?.title, "Safe")
    }

    func testSnoozeSummaryNotifiesObservers() async throws {
        let suite = "Snooze.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CodexAppSettingsStore(defaults: defaults)
        let model = makeIsolatedModel(
            service: SnapshotService(snapshot: makeRiskSnapshot()),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: store
        )
        await model.refreshNow()
        XCTAssertFalse(model.isCurrentSummarySnoozed)

        let changed = expectation(description: "snooze state changed")
        withObservationTracking {
            _ = model.isCurrentSummarySnoozed
        } onChange: {
            changed.fulfill()
        }

        let before = Date()
        model.snoozeSummary(try XCTUnwrap(model.popupSummary))
        let after = Date()
        let saved = try XCTUnwrap(store.summarySnoozeExpiresAt)
        XCTAssertGreaterThanOrEqual(saved, before.addingTimeInterval(86_400 - 0.001))
        XCTAssertLessThanOrEqual(saved, after.addingTimeInterval(86_400 + 0.001))

        await fulfillment(of: [changed], timeout: 1)
        XCTAssertTrue(model.isCurrentSummarySnoozed)
    }

    func testPopupSizingFollowsSummaryVisibility() async throws {
        let model = testModel(service: SnapshotService(snapshot: makeRiskSnapshot()))
        func hasSummary() -> Bool {
            CodexPopupSizingState(model: model, maxHeight: 528).hasVisibleSummary
        }

        XCTAssertFalse(hasSummary())
        await model.refreshNow()
        XCTAssertTrue(hasSummary())
        model.snoozeSummary(try XCTUnwrap(model.popupSummary))
        XCTAssertFalse(hasSummary())
    }

    func testDiagnosticsReportRedactsEmail() async {
        let model = testModel(service: SnapshotService(snapshot: makeRiskSnapshot()))
        await model.refreshNow()

        let report = model.diagnosticsReport(now: Date(timeIntervalSince1970: 1_800_000_100))

        XCTAssertFalse(report.contains("user@example.com"))
        XCTAssertTrue(report.contains("Codexex Diagnostics"))
        XCTAssertTrue(report.contains("History readings:"))
    }

    func testDiagnosticsReportIncludesAllSessionLocalUsage() async throws {
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(
            service: SnapshotService(snapshot: makeRiskSnapshot()),
            provider: provider
        )

        await model.refreshNow()
        try await waitUntil(timeout: 1) { await provider.startedCount == 1 }

        // The quota check does not wait for the local scan, so its counts come later.
        let early = model.diagnosticsReport(now: Date(timeIntervalSince1970: 1_800_000_100))
        XCTAssertTrue(early.contains("Counts: unavailable"))
        XCTAssertFalse(early.contains("Sessions:"))

        await provider.finish(0, with: .available(makeLocalUsageSummary()))
        try await waitUntil(timeout: 1) { model.localUsageSummary?.total.totalTokens == 42_000 }

        let report = model.diagnosticsReport(now: Date(timeIntervalSince1970: 1_800_000_100))

        XCTAssertTrue(report.contains("Sessions: 1"))
        XCTAssertTrue(report.contains("Indexed tokens: 42000"))
        XCTAssertTrue(report.contains("Coverage: 1 file"))
        XCTAssertTrue(report.contains("Attribution: high"))
        XCTAssertFalse(report.contains("/Users/me"), "no folder path")
        XCTAssertFalse(report.contains("gpt-5.1-codex-max"), "no model label")
    }

    func testRefreshAppliesLocalCodexUsageSummary() async {
        let model = makeIsolatedModel(
            service: SnapshotService(snapshot: makeRiskSnapshot()),
            provider: StaticLocalUsageProvider(summary: makeLocalUsageSummary())
        )

        await model.refreshNow()
        try? await waitUntil(timeout: 1) { model.localUsageSummary != nil }

        XCTAssertEqual(model.localUsageSummary?.latestProjectName, "Codexex")
        XCTAssertEqual(model.localUsageSummary?.wasteSignals.first?.kind, .modelOverkill)
    }

    func testRefreshFailureStillAppliesLocalCodexUsageSummary() async {
        let model = makeIsolatedModel(
            service: FailingService(),
            provider: StaticLocalUsageProvider(summary: makeLocalUsageSummary())
        )

        await model.refreshNow()
        try? await waitUntil(timeout: 1) { model.localUsageSummary != nil }

        XCTAssertEqual(model.lastError, "network down")
        XCTAssertEqual(model.localUsageSummary?.total.totalTokens, 42_000)
        XCTAssertEqual(model.localUsageSummary?.sessionAutopsies.first?.totalSharePercent, 100)
    }

    func testSlowLocalUsageDoesNotBlockRemoteSnapshot() async throws {
        let provider = makeQueuedProvider()
        let model = makeIsolatedModel(
            service: SnapshotService(snapshot: makeRiskSnapshot()),
            provider: provider
        )

        await model.refreshNow()

        XCTAssertNotNil(model.snapshot)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNil(model.localUsageSummary)
        try await waitUntil(timeout: 1) { await provider.startedCount == 1 }

        await provider.finish(0, with: .available(makeLocalUsageSummary()))
        try await waitUntil(timeout: 1) { model.localUsageSummary?.total.totalTokens == 42_000 }
    }

    func testIncompleteLocalIndexingStopsAfterBoundedBurstAndResumesOnNextRefresh() async throws {
        let coverage = CodexLocalUsageCoverage(
            indexedFileCount: 1,
            selectedFileCount: 512,
            discoveredFileCount: 512,
            bytesRead: 64 * 1_024 * 1_024
        )
        let provider = CountingIncompleteLocalUsageProvider(
            summary: makeLocalUsageSummary(coverage: coverage)
        )
        let clock = CodexMenuBarClock(
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            sleep: { _ in await Task.yield() }
        )
        let model = makeIsolatedModel(
            service: SnapshotService(snapshot: makeRiskSnapshot()),
            provider: provider,
            clock: clock
        )

        await model.refreshNow()
        try await waitUntil(timeout: 1) { await provider.fetchCount == 8 }
        for _ in 0..<10 { await Task.yield() }

        let firstBurstCount = await provider.fetchCount
        XCTAssertEqual(firstBurstCount, 8)
        XCTAssertEqual(model.localUsageSummary?.coverage.label, "Indexing 1 of latest 512 files")

        await model.refreshNow(manual: true)
        try await waitUntil(timeout: 1) { await provider.fetchCount == 16 }
        for _ in 0..<10 { await Task.yield() }

        let secondBurstCount = await provider.fetchCount
        XCTAssertEqual(secondBurstCount, 16)
    }

    func testStructuredTransientFailurePreservesLastGoodSnapshot() async {
        let expected = makeRiskSnapshot()
        let service = SequenceSnapshotService(responses: [
            CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: expected, errorMessage: nil),
            CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: nil, errorMessage: "server unavailable 503")
        ])
        let model = testModel(service: service)

        await model.refreshNow()
        await model.refreshNow(manual: true)

        XCTAssertEqual(model.snapshot, expected)
        XCTAssertEqual(model.lastUpdatedAt, expected.capturedAt)
        XCTAssertEqual(model.lastError, "server unavailable 503")
        XCTAssertEqual(model.statusCardTitle, "Last check failed")
        XCTAssertTrue(model.isSignedIn)
    }

    func testTrueSignedOutResponseClearsLastGoodSnapshot() async {
        let expected = makeRiskSnapshot()
        let service = SequenceSnapshotService(responses: [
            CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: expected, errorMessage: nil),
            CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: "Not signed in.")
        ])
        let model = testModel(service: service)

        await model.refreshNow()
        await model.refreshNow(manual: true)

        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.lastUpdatedAt)
        XCTAssertNil(model.lastError)
        XCTAssertFalse(model.isSignedIn)
    }

    func testAutomaticAndManualChecksSkipQuotaDuringActiveDeviceApproval() async throws {
        let service = PendingAuthSignedOutSnapshotService()
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 10,
                timeoutSeconds: 20,
                requestTimeoutSeconds: 1
            )
        )

        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode == "CODE-123" && model.isSigningIn == false }

        await model.refreshNow()
        let automaticFetches = await service.fetchCount
        XCTAssertEqual(automaticFetches, 0, "A usable code stops the automatic check.")

        // A manual check keeps the same approval pending.
        await model.refreshNow(manual: true)
        let manualFetches = await service.fetchCount
        XCTAssertEqual(manualFetches, 0)

        XCTAssertEqual(model.authDeviceCode, "CODE-123")
        XCTAssertEqual(model.authFlowID, "flow-123456789012")
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.lastError)

        model.checkPendingChatGPTSignIn()
        try await waitUntil(timeout: 1) { await service.polledFlowIDs.isEmpty == false }
        let polledFlowIDs = await service.polledFlowIDs
        let beginCount = await service.beginCount
        XCTAssertEqual(polledFlowIDs, ["flow-123456789012"])
        XCTAssertEqual(beginCount, 1)
    }

    func testSignOutBusyStateBlocksRefreshAndDuplicateSignOut() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CodexSignOutHistory.\(suite)"))
        defer { defaults.removePersistentDomain(forName: "CodexSignOutHistory.\(suite)") }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setAutoRefreshEnabled(false)
        let snapshot = makeCurrentSnapshot(email: "a@example.invalid", used: 64, resetHours: 3)
        let scope = try XCTUnwrap(snapshot.accountScope)
        let service = SuspendedSignOutService(snapshot: snapshot)
        let model = makeIsolatedModel(
            service: service, provider: StaticLocalUsageProvider(summary: nil),
            suite: suite, settingsStore: settingsStore)
        await model.refreshNow()
        let stored = model.usageHistory
        XCTAssertEqual(stored.map(\.accountScope), [scope.rawValue], "There is a series to take away.")
        XCTAssertEqual(stored.map { $0.fiveHour?.usedPercent }, [64])
        let fetchCountBeforeSignOut = await service.fetchCount

        model.signOut()
        model.signOut()
        try await waitUntil(timeout: 1) { await service.signOutCount == 1 }
        XCTAssertTrue(model.isSigningOut)

        await model.refreshNow(manual: true)
        let fetchCountWhileSigningOut = await service.fetchCount
        XCTAssertEqual(fetchCountWhileSigningOut, fetchCountBeforeSignOut)

        await service.finishSignOut()
        try await waitUntil(timeout: 1) { model.isSigningOut == false }
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.snapshot)
        XCTAssertTrue(model.usageHistory.isEmpty, "Signing out removes the active subscription series from display.")
        XCTAssertNil(model.usageInsights)

        // Only the display is cleared. A launch that knows the account finds its reading again.
        settingsStore.setLastAccountScope(scope)
        let relaunched = makeIsolatedModel(
            service: FailingService(), provider: StaticLocalUsageProvider(summary: nil),
            suite: suite, settingsStore: settingsStore)
        await relaunched.start()
        XCTAssertEqual(relaunched.usageHistory.map(\.id), stored.map(\.id))
        XCTAssertEqual(relaunched.usageHistory.map(\.accountScope), [scope.rawValue])
    }

    func testAppResetClearsHelperAuthenticationBeforeLocalReset() async {
        let service = ResetSignOutService()
        let model = testModel(service: service)

        let failure = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        let signOutCount = await service.signOutCount

        XCTAssertNil(failure)
        XCTAssertEqual(signOutCount, 1)
    }

    func testAppResetSurfacesHelperSignOutFailure() async {
        let service = ResetSignOutService(errorMessage: "helper unavailable")
        let model = testModel(service: service)

        let failure = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        let signOutCount = await service.signOutCount

        XCTAssertEqual(signOutCount, 1)
        XCTAssertTrue(failure?.contains("helper unavailable") == true)
    }

    func testAFailedResetFreesASignInACancelAndASignOutThatItInterrupted() async throws {
        let service = DeviceAuthService(snapshot: makeRiskSnapshot(), pollResults: [])
        let model = testModel(service: service)

        model.startChatGPTSignIn()
        model.beginAppReset()
        model.cancelAppReset()
        XCTAssertFalse(model.isAuthBusy, "the start has no code yet")

        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode == "CODE-123" }
        model.cancelPendingChatGPTSignIn()
        model.beginAppReset()
        model.cancelAppReset()
        XCTAssertFalse(model.isAuthBusy)
        XCTAssertEqual(model.authDeviceCode, "CODE-123", "the cancel can be repeated")

        await model.refreshNow(manual: true)
        model.signOut()
        model.beginAppReset()
        model.cancelAppReset()
        XCTAssertFalse(model.isAuthBusy)
        model.signOut()
        try await waitUntil(timeout: 1) { model.isSigningOut == false }
        XCTAssertFalse(model.isSignedIn)
    }

    func testAutomaticAPICheckContinuesAfterTheClockIsSetBack() async {
        let time = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        let requests = OSAllocatedUnfairLock(initialState: 0)
        let monitor = OpenAIMonitorModel(
            client: OpenAIAPIClient { _ in
                requests.withLock { $0 += 1 }
                throw OpenAIAPIError.unavailable
            },
            load: { OpenAIAPICredential(key: "sk-test-fixture", kind: .regular) },
            persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in },
            clock: { time.withLock { $0 } })
        let model = makeIsolatedModel(
            service: FailingService(), provider: StaticLocalUsageProvider(summary: nil),
            clock: CodexMenuBarClock(now: { time.withLock { $0 } }, sleep: { _ in }), apiMonitor: monitor)
        await model.refreshNow()
        await monitor.waitForPendingRequest()
        let first = requests.withLock { $0 }

        time.withLock { $0 += 120 }
        await model.refreshNow()
        await monitor.waitForPendingRequest()
        XCTAssertEqual(requests.withLock { $0 }, first, "an early quota retry leaves the API alone")

        time.withLock { $0 -= 3600 }
        await model.refreshNow()
        await monitor.waitForPendingRequest()
        XCTAssertGreaterThan(requests.withLock { $0 }, first)
    }

    func testRefreshDeliversQuotaNotificationOncePerFingerprint() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setQuotaNotificationsEnabled(true)
        let delivery = RecordingQuotaNotificationDelivery()

        let model = makeIsolatedModel(
            service: SnapshotService(snapshot: makeHighPressureSnapshot()),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery,
            clock: Self.highPressureClock
        )

        await model.refreshNow()
        await model.refreshNow()

        let delivered = await delivery.deliveredNotifications()
        XCTAssertEqual(delivered.map(\.kind), [.fiveHourPressure])
        XCTAssertEqual(
            settingsStore.quotaNotificationReceipts.deliveredFingerprints[.fiveHourPressure],
            "fiveHourPressure|1800007200"
        )
    }

    func testReadingsWithoutAnAccountKeepNoticesUntilAnotherAccountIsConfirmed() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setQuotaNotificationsEnabled(true)
        let delivery = RecordingQuotaNotificationDelivery()
        let first = makeHighPressureSnapshot()
        let unscoped = makeHighPressureSnapshot(email: nil)
        let other = makeHighPressureSnapshot(email: "other@example.com")
        let model = makeIsolatedModel(
            service: SequenceSnapshotService(responses: [first, unscoped, unscoped, other].map {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: $0, errorMessage: nil)
            }),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery,
            clock: Self.highPressureClock
        )

        for _ in 0..<3 { await model.refreshNow(manual: true) }

        let delivered = await delivery.deliveredNotifications()
        XCTAssertEqual(delivered.map(\.kind), [.fiveHourPressure])
        XCTAssertEqual(delivery.removalCount, 0)
        XCTAssertEqual(settingsStore.quotaNotificationReceipts.accountScope, first.accountScope?.rawValue)

        await model.refreshNow(manual: true)
        XCTAssertEqual(delivery.removalCount, 1)
        XCTAssertEqual(settingsStore.quotaNotificationReceipts.accountScope, other.accountScope?.rawValue)
    }

    func testAnAccountWithoutNoticesStillOwnsALaterReadingWithoutAnAccount() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setQuotaNotificationsEnabled(true)
        let delivery = RecordingQuotaNotificationDelivery()
        let first = makeHighPressureSnapshot()
        let quietOther = makeHighPressureSnapshot(email: "other@example.com", isQuiet: true)
        let unscoped = makeHighPressureSnapshot(email: nil)
        let model = makeIsolatedModel(
            service: SequenceSnapshotService(responses: [first, quietOther, unscoped, first].map {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: $0, errorMessage: nil)
            }),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery,
            clock: Self.highPressureClock
        )

        for _ in 0..<2 { await model.refreshNow(manual: true) }
        XCTAssertEqual(delivery.removalCount, 1)
        XCTAssertTrue(settingsStore.quotaNotificationReceipts.deliveredFingerprints.isEmpty)
        XCTAssertEqual(settingsStore.quotaNotificationReceipts.accountScope, quietOther.accountScope?.rawValue)

        await model.refreshNow(manual: true)
        XCTAssertEqual(delivery.removalCount, 1)
        XCTAssertEqual(settingsStore.quotaNotificationReceipts.accountScope, quietOther.accountScope?.rawValue)

        await model.refreshNow(manual: true)
        let delivered = await delivery.deliveredNotifications()
        XCTAssertEqual(delivered.map(\.kind), [.fiveHourPressure, .fiveHourPressure, .fiveHourPressure])
        XCTAssertEqual(delivery.removalCount, 2, "The notice of the other account leaves when the first one returns.")
        XCTAssertEqual(settingsStore.quotaNotificationReceipts.accountScope, first.accountScope?.rawValue)
    }

    func testAccountSwitchTakesHistoryReminderAndNoticesAway() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setQuotaNotificationsEnabled(true)
        let delivery = RemindingNotificationDelivery()
        let first = makeCurrentSnapshot(email: "a@example.invalid", used: 80, resetHours: 3)
        let second = makeCurrentSnapshot(email: "b@example.invalid", used: 5, resetHours: 3)
        let model = makeIsolatedModel(
            service: SequenceSnapshotService(responses: [first, second].map {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: $0, errorMessage: nil)
            }),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery
        )

        await model.refreshNow(manual: true)
        XCTAssertEqual(model.usageHistory.map(\.accountScope), [first.accountScope?.rawValue])
        XCTAssertNotNil(delivery.pending)
        XCTAssertEqual(delivery.removalCount, 0)

        await model.refreshNow(manual: true)
        XCTAssertEqual(model.usageHistory.map(\.accountScope), [second.accountScope?.rawValue])
        XCTAssertEqual(model.usageHistory.map { $0.fiveHour?.usedPercent }, [5])
        XCTAssertNil(delivery.pending)
        XCTAssertEqual(delivery.removalCount, 1)
        XCTAssertEqual(settingsStore.quotaNotificationReceipts.accountScope, second.accountScope?.rawValue)
        XCTAssertTrue(settingsStore.quotaNotificationReceipts.deliveredFingerprints.isEmpty)
        XCTAssertEqual(settingsStore.lastAccountScope, second.accountScope)
    }

    func testSignInRemovesThePendingReminderBeforeTheFirstReadingOfTheNewAccount() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setQuotaNotificationsEnabled(true)
        let delivery = RemindingNotificationDelivery()
        let earlierRun = makeIsolatedModel(
            service: SnapshotService(
                snapshot: makeCurrentSnapshot(email: "a@example.invalid", used: 80, resetHours: 3)),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery
        )
        await earlierRun.refreshNow(manual: true)
        XCTAssertNotNil(delivery.pending)

        // The first check after this sign-in is told to wait, so it has no reading.
        let service = AccountChangeDuringAWaitService(
            retryAfter: Date().addingTimeInterval(1_800), snapshot: makeRiskSnapshot())
        let model = makeIsolatedModel(
            service: service,
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 0.02, timeoutSeconds: 1, requestTimeoutSeconds: 0.5)
        )
        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { await service.fetchCount == 1 && model.isRefreshing == false }

        XCTAssertNil(model.snapshot)
        XCTAssertNil(delivery.pending)
        XCTAssertNil(settingsStore.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon])
    }

    func testNoticesOfAnEndedWindowAreJudgedBeforeTheNextReminderIsRecorded() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setQuotaNotificationsEnabled(true)
        let delivery = RemindingNotificationDelivery()
        let snapshots = [3, 8].map { makeCurrentSnapshot(email: "a@example.invalid", used: 80, resetHours: $0) }
        let model = makeIsolatedModel(
            service: SequenceSnapshotService(responses: snapshots.map {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: $0, errorMessage: nil)
            }),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery
        )

        await model.refreshNow(manual: true)
        let earlier = try XCTUnwrap(delivery.pending?.notification.fingerprint)
        await model.refreshNow(manual: true)

        let nextReset = try XCTUnwrap(snapshots[1].codexLimit?.fiveHourWindow?.resetsAt)
        let replacement = try XCTUnwrap(delivery.pending)
        XCTAssertEqual(replacement.fireDate, nextReset.addingTimeInterval(-15 * 60))
        XCTAssertEqual(
            replacement.notification.fingerprint,
            "fiveHourResetSoon|\(Int(nextReset.timeIntervalSince1970.rounded()))")
        XCTAssertNotEqual(replacement.notification.fingerprint, earlier)
        XCTAssertEqual(
            settingsStore.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon],
            replacement.notification.fingerprint)
        XCTAssertFalse(settingsStore.quotaNotificationReceipts.isResetReminderUnconfirmed)
        XCTAssertEqual(delivery.checkedReceipts.last?.deliveredFingerprints[.fiveHourResetSoon], earlier)
    }

    func testEachNoticeHasItsOwnSwitch() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setQuotaNotificationsEnabled(true)
        let delivery = RemindingNotificationDelivery()
        let model = makeIsolatedModel(
            service: SnapshotService(
                snapshot: makeCurrentSnapshot(email: "a@example.invalid", used: 95, resetHours: 3)),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery
        )
        XCTAssertTrue(CodexQuotaNotificationKind.allCases.allSatisfy(model.isQuotaNotificationEnabled))

        model.setQuotaNotification(.fiveHourPressure, enabled: false)
        XCTAssertFalse(model.isQuotaNotificationEnabled(.fiveHourPressure))
        XCTAssertFalse(settingsStore.isQuotaNotificationEnabled(.fiveHourPressure))
        await model.refreshNow(manual: true)
        XCTAssertTrue(delivery.delivered.isEmpty)
        XCTAssertNotNil(delivery.pending)

        model.setQuotaNotification(.fiveHourResetSoon, enabled: false)
        XCTAssertNil(delivery.pending)
        model.setQuotaNotification(.fiveHourResetSoon, enabled: true)
        try await waitUntil(timeout: 1) { delivery.pending != nil }
    }

    func testFirstWorkspaceTakesTheReceiptsOfAnEarlierVersion() async throws {
        let suiteName = "CodexMenuBarModelNotifications.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        let snapshot = makeCurrentSnapshot(
            email: "a@example.invalid", used: 5, resetHours: 3, workspace: "synthetic-workspace")
        let scope = try XCTUnwrap(snapshot.accountScope)
        settingsStore.setQuotaNotificationReceipts(CodexQuotaNotificationReceipts(
            deliveredFingerprints: [.fiveHourPressure: "synthetic"], accountScope: scope.legacyRawValue))
        let delivery = RemindingNotificationDelivery()
        let model = makeIsolatedModel(
            service: SnapshotService(snapshot: snapshot),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settingsStore,
            notificationDelivery: delivery
        )

        await model.refreshNow(manual: true)

        XCTAssertEqual(delivery.removalCount, 0)
        XCTAssertEqual(settingsStore.quotaNotificationReceipts, CodexQuotaNotificationReceipts(
            deliveredFingerprints: [.fiveHourPressure: "synthetic"], accountScope: scope.rawValue))
    }

    func testLaunchWithoutAConnectionShowsTheStoredHistoryUntilNobodyIsSignedIn() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CodexOfflineLaunch.\(suite)"))
        defer { defaults.removePersistentDomain(forName: "CodexOfflineLaunch.\(suite)") }
        let settingsStore = CodexAppSettingsStore(defaults: defaults)
        settingsStore.setAutoRefreshEnabled(false)
        func launch(_ response: CodexServiceSnapshotResponse) async -> CodexMenuBarModel {
            let model = makeIsolatedModel(
                service: SequenceSnapshotService(responses: [response]),
                provider: StaticLocalUsageProvider(summary: nil), suite: suite, settingsStore: settingsStore)
            await model.start()
            return model
        }
        let offline = CodexServiceSnapshotResponse(
            authMode: .chatGPT, snapshot: nil,
            errorMessage: "No internet connection. Try again when you are online.", errorCode: .offline)
        let reading = makeCurrentSnapshot(email: "a@example.invalid", used: 40, resetHours: 3)
        _ = await launch(CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: reading, errorMessage: nil))

        let withoutConnection = await launch(offline)
        XCTAssertNil(withoutConnection.snapshot)
        XCTAssertEqual(withoutConnection.usageHistory.map { $0.fiveHour?.usedPercent }, [40])
        XCTAssertEqual(withoutConnection.statusCardMessage, offline.errorMessage)

        let signedOut = await launch(CodexServiceSnapshotResponse(
            authMode: nil, snapshot: nil, errorMessage: "Not signed in.", errorCode: .signedOut))
        XCTAssertTrue(signedOut.usageHistory.isEmpty)
        let afterwards = await launch(offline)
        XCTAssertTrue(afterwards.usageHistory.isEmpty)
    }

    func testNotificationEnableReflectsDeniedSystemPermission() async throws {
        let suiteName = "CodexNotificationPermission.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = CodexAppSettingsStore(defaults: defaults)
        let model = makeIsolatedModel(
            service: FailingService(),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: store,
            notificationDelivery: PermissionNotificationDelivery(state: .denied)
        )

        model.setQuotaNotificationsEnabled(true)
        try await waitUntil(timeout: 1) { model.quotaNotificationAuthorizationState == .denied }

        XCTAssertFalse(model.quotaNotificationsEnabled)
        XCTAssertFalse(store.snapshot().quotaNotificationsEnabled)
        XCTAssertTrue(model.quotaNotificationStatusMessage?.contains("Blocked by macOS") == true)
    }

    func testAWaitOfThePreviousAccountDoesNotHoldTheNextOneBack() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let service = AccountChangeDuringAWaitService(
            retryAfter: now.addingTimeInterval(1_800), snapshot: makeRiskSnapshot())
        let model = makeIsolatedModel(
            service: service, provider: StaticLocalUsageProvider(summary: nil),
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 0.02, timeoutSeconds: 1, requestTimeoutSeconds: 0.5),
            clock: CodexMenuBarClock(now: { now }, sleep: { _ in throw CancellationError() }))
        await model.refreshNow()
        await model.refreshNow()
        let heldBack = await service.fetchCount
        XCTAssertEqual(heldBack, 1)

        model.startChatGPTSignIn()
        // The first check of the new account has no connection.
        try await waitUntil(timeout: 1) { await service.fetchCount == 2 && model.isRefreshing == false }
        await model.refreshNow()

        let checks = await service.fetchCount
        XCTAssertEqual(checks, 3)
        XCTAssertNotNil(model.snapshot)
    }

    func testRepeatedSignInStartCreatesOnlyOneFlow() async throws {
        let service = DeviceAuthService(snapshot: makeRiskSnapshot(), pollResults: [.pending])
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 10,
                timeoutSeconds: 10,
                requestTimeoutSeconds: 1
            )
        )

        model.startChatGPTSignIn()
        model.startChatGPTSignIn()

        try await waitUntil(timeout: 1) { model.authDeviceCode != nil }
        let beginCount = await service.beginInvocationCount()
        XCTAssertEqual(beginCount, 1)
        XCTAssertFalse(model.canStartChatGPTSignIn)
    }

    func testDeviceAuthAutoPollingRefreshesSnapshotAfterApproval() async throws {
        let service = DeviceAuthService(
            snapshot: makeRiskSnapshot(),
            pollResults: [.pending, .signedIn]
        )
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 0.02,
                timeoutSeconds: 1,
                requestTimeoutSeconds: 0.5
            )
        )

        model.startChatGPTSignIn()

        try await waitUntil(timeout: 1) { model.authDeviceCode == "CODE-123" }
        try await waitUntil(timeout: 1) { model.isSignedIn && model.snapshot != nil }

        let beginCount = await service.beginCount
        let fetchCount = await service.fetchCount
        let pollCount = await service.pollCount
        XCTAssertEqual(beginCount, 1)
        XCTAssertEqual(fetchCount, 1)
        XCTAssertGreaterThanOrEqual(pollCount, 2)
        XCTAssertNil(model.authDeviceCode)
    }

    func testStartingDeviceAuthOpensVerificationURL() async throws {
        let service = DeviceAuthService(
            snapshot: makeRiskSnapshot(),
            pollResults: [.pending]
        )
        var openedURLs: [URL] = []
        let model = makeIsolatedModel(
            service: service,
            provider: StaticLocalUsageProvider(summary: nil),
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 10,
                timeoutSeconds: 10,
                requestTimeoutSeconds: 0.5
            ),
            openURL: { url in
                openedURLs.append(url)
                return true
            }
        )

        model.startChatGPTSignIn()

        try await waitUntil(timeout: 1) { openedURLs == [URL(string: "https://chatgpt.com/activate")!] }
        XCTAssertEqual(model.authDeviceCode, "CODE-123")
    }

    func testPopupSignInShowsTheCodeAndPollsWithoutOpeningTheBrowser() async throws {
        let service = DeviceAuthService(snapshot: makeRiskSnapshot(), pollResults: [.pending, .pending, .signedIn])
        var openedURLs: [URL] = []
        let model = makeIsolatedModel(
            service: service,
            provider: StaticLocalUsageProvider(summary: nil),
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 0.05,
                timeoutSeconds: 5,
                requestTimeoutSeconds: 1
            ),
            openURL: { url in
                openedURLs.append(url)
                return true
            }
        )

        model.startChatGPTSignIn(opensBrowser: false)

        try await waitUntil(timeout: 1) { model.authDeviceCode == "CODE-123" }
        try await waitUntil(timeout: 2) { model.isSignedIn }
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testUnopenedBrowserSaysHowToStartTheCheck() async throws {
        let model = makeIsolatedModel(
            service: DeviceAuthService(snapshot: makeRiskSnapshot(), pollResults: []),
            provider: StaticLocalUsageProvider(summary: nil),
            openURL: { _ in false }
        )

        model.startChatGPTSignIn()

        try await waitUntil(timeout: 1) { model.lastError?.contains("choose Check status") == true }
        XCTAssertTrue(model.canCheckPendingChatGPTSignIn)
    }

    func testOnlyASuccessfulCopySaysThatTheCodeWasCopied() async throws {
        let service = SuspendedApprovalService(snapshot: makeRiskSnapshot())
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 10, timeoutSeconds: 20, requestTimeoutSeconds: 5))
        XCTAssertFalse(model.copyAuthCode(write: { _ in true }), "There is no code yet")

        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode != nil && model.isSigningIn == false }
        let code = model.authDeviceCode
        XCTAssertTrue(model.copyAuthCode(write: { $0 == code }))
        XCTAssertEqual(model.authStatusMessage, "Code copied.")
        XCTAssertFalse(model.copyAuthCode(write: { _ in false }))
        XCTAssertEqual(model.authStatusMessage, CodexSignInApprovalOutcome.copyFailedMessage)
        XCTAssertEqual(model.authDeviceCode, code)
        XCTAssertTrue(model.copyAuthCode(write: { _ in true }), "The person can try again")
        XCTAssertEqual(model.authStatusMessage, "Code copied.")

        // While a check runs, only the result tells the button what happened.
        model.checkPendingChatGPTSignIn()
        try await waitUntil(timeout: 1) { await service.pollCount == 1 }
        let messageOfTheCheck = model.authStatusMessage
        for copied in [false, true] {
            XCTAssertEqual(model.copyAuthCode(write: { _ in copied }), copied)
            XCTAssertEqual(model.authStatusMessage, messageOfTheCheck)
            XCTAssertTrue(model.isSigningIn)
        }
        await service.approve()
        try await waitUntil(timeout: 1) { model.isSignedIn }
    }

    func testRunningApprovalCheckKeepsItsResult() async throws {
        let service = SuspendedApprovalService(snapshot: makeRiskSnapshot())
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 10,
                timeoutSeconds: 20,
                requestTimeoutSeconds: 5
            )
        )
        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode != nil }
        model.checkPendingChatGPTSignIn()
        try await waitUntil(timeout: 1) { await service.pollCount == 1 }

        model.copyAuthCode(write: { $0 == model.authDeviceCode })
        model.openAuthVerificationPage()
        model.checkPendingChatGPTSignIn()
        await service.approve()

        try await waitUntil(timeout: 1) { model.isSignedIn }
        let pollCount = await service.pollCount
        XCTAssertEqual(pollCount, 1)
    }

    func testClearingDeviceCodeStopsAutoPolling() async throws {
        let service = DeviceAuthService(
            snapshot: makeRiskSnapshot(),
            pollResults: [.pending, .pending, .pending]
        )
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 0.02,
                timeoutSeconds: 1,
                requestTimeoutSeconds: 0.5
            )
        )

        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode == "CODE-123" }
        try await waitUntil(timeout: 1) { await service.pollCount > 0 }

        model.cancelPendingChatGPTSignIn()
        // The account that was saved before is still signed in.
        try await waitUntil(timeout: 1) { model.isSignedIn }
        let pollCountAfterClear = await service.pollCount
        try await Task.sleep(for: .seconds(0.08))
        let finalPollCount = await service.pollCount
        let cancelledFlowIDs = await service.cancelledFlowIDs

        XCTAssertEqual(finalPollCount, pollCountAfterClear)
        XCTAssertEqual(cancelledFlowIDs, ["flow-123"])
        XCTAssertNil(model.authDeviceCode)
        XCTAssertNotNil(model.snapshot)
    }

    /// Account A is saved while the person signs in as B. A check by hand must leave that sign-in alone.
    func testManualRefreshLeavesAPendingReplacementSignInAlone() async throws {
        let current = makeCurrentSnapshot(email: "a@example.invalid", used: 40, resetHours: 3)
        let replacement = makeCurrentSnapshot(email: "b@example.invalid", used: 10, resetHours: 4)
        let answersForA = [
            "success": CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: current, errorMessage: nil),
            "offline": CodexServiceSnapshotResponse(
                authMode: .chatGPT, snapshot: nil, errorMessage: "No internet connection.", errorCode: .offline),
            "signed out": CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: "Not signed in.")
        ]
        for (name, answer) in answersForA {
            let time = OSAllocatedUnfairLock(initialState: Date())
            let apiRequests = OSAllocatedUnfairLock(initialState: 0)
            let monitor = OpenAIMonitorModel(
                client: OpenAIAPIClient { _ in
                    apiRequests.withLock { $0 += 1 }
                    throw OpenAIAPIError.unavailable
                },
                load: { OpenAIAPICredential(key: "sk-test-fixture", kind: .regular) },
                persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in },
                clock: { time.withLock { $0 } })
            let service = ReplacementSignInService(current: current, replacement: replacement)
            let model = makeIsolatedModel(
                service: service,
                provider: StaticLocalUsageProvider(summary: nil),
                deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                    intervalSeconds: 10, timeoutSeconds: 20, requestTimeoutSeconds: 10),
                apiMonitor: monitor)

            /// The connection to the API is read again no sooner than a minute later.
            func refreshByHand() async -> Int {
                time.withLock { $0 += 61 }
                let before = apiRequests.withLock { $0 }
                await model.refreshNow(manual: true)
                await monitor.waitForPendingRequest()
                return apiRequests.withLock { $0 } - before
            }

            _ = await refreshByHand()
            XCTAssertEqual(model.snapshot?.account.email, "a@example.invalid", name)
            await service.setAnswer(answer)
            model.startChatGPTSignIn()
            try await waitUntil(timeout: 1) { model.authDeviceCode != nil }

            // The code is shown, and no check for the approval runs yet.
            let requestsWithACode = await refreshByHand()
            XCTAssertGreaterThan(requestsWithACode, 0, name)
            XCTAssertEqual(model.authFlowID, "flow-b", name)
            XCTAssertEqual(model.authDeviceCode, "CODE-B", name)
            XCTAssertFalse(model.isSignedIn, name)

            // The check for the approval is held.
            model.checkPendingChatGPTSignIn()
            try await waitUntil(timeout: 1) { await service.polledFlowIDs.count == 1 }
            let requestsDuringTheCheck = await refreshByHand()
            XCTAssertGreaterThan(requestsDuringTheCheck, 0, name)
            XCTAssertEqual(model.authFlowID, "flow-b", name)
            XCTAssertTrue(model.isSigningIn, name)
            XCTAssertFalse(model.isRefreshing, name)
            XCTAssertNil(model.lastError, name)
            let fetchesBeforeApproval = await service.fetchCount
            XCTAssertEqual(fetchesBeforeApproval, 1, name)

            await service.approve()
            try await waitUntil(timeout: 1) { model.isSignedIn && model.isRefreshing == false }
            XCTAssertEqual(model.snapshot?.account.email, "b@example.invalid", name)
            XCTAssertEqual(model.usageHistory.map(\.accountScope), [replacement.accountScope?.rawValue], name)
            XCTAssertNil(model.authDeviceCode, name)
            let polledFlowIDs = await service.polledFlowIDs
            XCTAssertEqual(polledFlowIDs, ["flow-b"], name)
            let fetches = await service.fetchCount
            XCTAssertEqual(fetches, 2, name)
        }
    }

    func testCodeThatRanOutBringsBackTheSignInButton() async throws {
        let model = testModel(
            service: DeviceAuthService(snapshot: makeRiskSnapshot(), pollResults: []),
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 0.02,
                timeoutSeconds: 0.1,
                requestTimeoutSeconds: 1
            )
        )

        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.lastError == CodexSignInApprovalOutcome.expired.message }

        XCTAssertNil(model.authDeviceCode)
        XCTAssertTrue(model.canStartChatGPTSignIn)
    }

    func testCancelDeviceCodeFailurePreservesCodeAndAllowsRetry() async throws {
        let service = DeviceAuthService(
            snapshot: makeRiskSnapshot(),
            pollResults: [.pending],
            cancelErrorMessage: "helper unavailable"
        )
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 10,
                timeoutSeconds: 10,
                requestTimeoutSeconds: 1
            )
        )
        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode == "CODE-123" }

        model.cancelPendingChatGPTSignIn()
        try await waitUntil(timeout: 1) {
            model.isCancellingPendingSignIn == false && model.lastError != nil
        }

        XCTAssertEqual(model.authDeviceCode, "CODE-123")
        XCTAssertTrue(model.lastError?.contains("Could not cancel sign-in") == true)
        XCTAssertTrue(model.canCheckPendingChatGPTSignIn)
        let cancelCount = await service.cancelInvocationCount()
        XCTAssertEqual(cancelCount, 1)
    }

    func testRepeatedCancelDeviceCodeSendsOneHelperRequest() async throws {
        let service = DeviceAuthService(snapshot: makeRiskSnapshot(), pollResults: [.pending])
        let model = testModel(
            service: service,
            deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration(
                intervalSeconds: 10,
                timeoutSeconds: 10,
                requestTimeoutSeconds: 1
            )
        )
        model.startChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode == "CODE-123" }

        model.cancelPendingChatGPTSignIn()
        model.cancelPendingChatGPTSignIn()
        try await waitUntil(timeout: 1) { model.authDeviceCode == nil }

        let cancelCount = await service.cancelInvocationCount()
        XCTAssertEqual(cancelCount, 1)
    }

    private func testModel(
        service: any CodexServiceClient,
        deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration = .production,
        savedAPIKey: Bool = false
    ) -> CodexMenuBarModel {
        makeIsolatedModel(
            service: service,
            provider: StaticLocalUsageProvider(summary: nil),
            deviceAuthPollingConfiguration: deviceAuthPollingConfiguration,
            apiMonitor: makeIsolatedAPIMonitor(savedKey: savedAPIKey)
        )
    }

    private func makeRiskSnapshot() -> CodexSnapshot {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return CodexSnapshot(
            capturedAt: now,
            executablePath: "/Applications/Codexex.app",
            account: CodexAccount(
                authType: "chatGPT",
                email: "user@example.com",
                planType: "PLUS"
            ),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: 64,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(3 * 60 * 60)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: 64,
                        windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(2 * 24 * 60 * 60)
                    )
                )
            ]
        )
    }

    /// The history store judges readings by the real clock, so this one is taken now.
    private func makeCurrentSnapshot(
        email: String, used: Double, resetHours: Double, workspace: String? = nil
    ) -> CodexSnapshot {
        let now = Date()
        return CodexSnapshot(
            capturedAt: now,
            executablePath: "/synthetic/codex",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "PLUS", workspaceHash: workspace),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: "Codex", bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: used, windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(resetHours * 3600)),
                    secondary: CodexQuotaWindow(
                        usedPercent: 20, windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(2 * 86_400)))
            ]
        )
    }

    /// The moment of `makeHighPressureSnapshot`. Its window has to be running when a notice is decided.
    private static let highPressureClock = CodexMenuBarClock(
        now: { Date(timeIntervalSince1970: 1_800_000_000) },
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
    )

    private func makeHighPressureSnapshot(
        email: String? = "user@example.com",
        isQuiet: Bool = false
    ) -> CodexSnapshot {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return CodexSnapshot(
            capturedAt: now,
            executablePath: "/Applications/Codexex.app",
            account: CodexAccount(
                authType: "chatGPT",
                email: email,
                planType: "PLUS"
            ),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: isQuiet ? 10 : 92,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(2 * 60 * 60)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: 44,
                        windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(2 * 24 * 60 * 60)
                    )
                )
            ]
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .seconds(0.01))
        }
        XCTFail("Timed out waiting for condition")
    }
}

private actor RecordingQuotaNotificationDelivery: CodexQuotaNotificationDelivering {
    private var delivered: [CodexQuotaNotification] = []
    private let removals = OSAllocatedUnfairLock(initialState: 0)
    nonisolated var removalCount: Int { removals.withLock { $0 } }

    nonisolated func removeAllDelivered() {
        removals.withLock { $0 += 1 }
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        delivered.append(contentsOf: notifications)
        return notifications.map {
            CodexQuotaNotificationDeliveryResult(notification: $0, delivered: true)
        }
    }

    func deliveredNotifications() -> [CodexQuotaNotification] {
        delivered
    }
}

/// Holds the reset reminder as macOS does, and notes what an outdated notice was judged by.
@MainActor
private final class RemindingNotificationDelivery: CodexQuotaNotificationDelivering, CodexQuotaResetReminderScheduling {
    private(set) var delivered: [CodexQuotaNotification] = []
    private(set) var pending: CodexQuotaScheduledNotification?
    private(set) var checkedReceipts: [CodexQuotaNotificationReceipts] = []
    private let removals = OSAllocatedUnfairLock(initialState: 0)
    nonisolated var removalCount: Int { removals.withLock { $0 } }

    nonisolated func removeAllDelivered() {
        removals.withLock { $0 += 1 }
    }

    func removeOutdated(snapshot: CodexSnapshot, receipts: CodexQuotaNotificationReceipts, now: Date) async {
        checkedReceipts.append(receipts)
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        delivered += notifications
        return notifications.map { CodexQuotaNotificationDeliveryResult(notification: $0, delivered: true) }
    }

    func scheduleResetReminder(_ reminder: CodexQuotaScheduledNotification) async -> Bool {
        pending = reminder
        return true
    }

    func cancelResetReminder() { pending = nil }
    func heldResetReminderFingerprints() async -> [String] { pending.map { [$0.notification.fingerprint] } ?? [] }
}

/// The app quits while macOS handles the request for the reset reminder.
@MainActor
final class CodexInterruptedResetReminderTests: XCTestCase {
    private let reset = Date(timeIntervalSince1970: 1_800_000_000)
    /// Seconds before the reset at which the relaunched app gets its first reading; the reminder is due at 900.
    private let outside: [TimeInterval] = [3600, 901]
    private let inside: [TimeInterval] = [900, 600]
    private var suites: [String] = []

    override func tearDown() async throws {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    }

    func testRelaunchBeforeTheReminderIsDueSchedulesItOnce() async throws {
        for stage in ReminderStage.allCases {
            for seconds in outside {
                let run = try await relaunch(after: stage, secondsBeforeReset: seconds)
                await run.model.refreshNow(manual: true)

                XCTAssertEqual(run.system.pending?.fireDate, reset.addingTimeInterval(-900), "\(stage) \(seconds)")
                XCTAssertTrue(run.system.announced.isEmpty, "\(stage) \(seconds)")
                XCTAssertTrue(run.settings.quotaNotificationReceipts.isResetReminderConfirmed, "\(stage) \(seconds)")
            }
        }
    }

    func testRelaunchInsideTheLastMinutesAnnouncesOnlyAReminderThatWasNeverSet() async throws {
        for stage in ReminderStage.allCases {
            for seconds in inside {
                let run = try await relaunch(after: stage, secondsBeforeReset: seconds)
                for _ in 0..<2 { await run.model.refreshNow(manual: true) }

                XCTAssertEqual(
                    run.system.announced.map(\.kind), stage == .afterInsertion ? [] : [.fiveHourResetSoon],
                    "\(stage) \(seconds)")
                XCTAssertEqual(run.system.shown != nil, stage == .afterInsertion, "\(stage) \(seconds)")
                XCTAssertNil(run.system.pending, "\(stage) \(seconds)")
                XCTAssertTrue(run.settings.quotaNotificationReceipts.isResetReminderConfirmed, "\(stage) \(seconds)")
            }
        }
    }

    func testRelaunchTakesAwayTheReminderOfAMovedReset() async throws {
        // The system still holds the reminder of the earlier reset time; the one for the new time never arrived.
        let earlier = CodexQuotaScheduledNotification(
            notification: CodexQuotaNotification(
                id: "earlier", kind: .fiveHourResetSoon, title: "t", body: "b",
                fingerprint: "fiveHourResetSoon|\(Int(reset.timeIntervalSince1970) + 3600)"),
            fireDate: reset.addingTimeInterval(3600 - 900))
        let run = try await relaunch(after: .beforeInsertion, secondsBeforeReset: 600, alreadyPending: earlier)
        await run.model.refreshNow(manual: true)

        XCTAssertNil(run.system.pending)
        XCTAssertEqual(run.system.announced.map(\.kind), [.fiveHourResetSoon])
    }

    func testTurningTheReminderOffAfterTheRelaunchRemovesIt() async throws {
        for stage in ReminderStage.allCases {
            for seconds in outside + inside {
                let run = try await relaunch(after: stage, secondsBeforeReset: seconds)
                run.model.setQuotaNotification(.fiveHourResetSoon, enabled: false)
                XCTAssertNil(run.system.pending, "\(stage) \(seconds)")
                await run.model.refreshNow(manual: true)

                XCTAssertNil(run.system.pending, "\(stage) \(seconds)")
                XCTAssertTrue(run.system.announced.isEmpty, "\(stage) \(seconds)")
                XCTAssertNil(run.settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon])
            }
        }
    }

    func testAnotherAccountAfterTheRelaunchGetsOnlyItsOwnReminder() async throws {
        for stage in ReminderStage.allCases {
            for seconds in outside + inside {
                let isOutside = seconds > 900
                let busy = try await relaunch(after: stage, secondsBeforeReset: seconds, email: "b@example.invalid")
                await busy.model.refreshNow(manual: true)
                XCTAssertEqual(busy.system.pending != nil, isOutside, "\(stage) \(seconds)")
                XCTAssertEqual(busy.system.announced.count, isOutside ? 0 : 1, "\(stage) \(seconds)")
                XCTAssertEqual(
                    busy.settings.quotaNotificationReceipts.accountScope, busy.snapshot.accountScope?.rawValue)
                XCTAssertTrue(busy.settings.quotaNotificationReceipts.isResetReminderConfirmed)

                let quiet = try await relaunch(
                    after: stage, secondsBeforeReset: seconds, email: "b@example.invalid", used: 5)
                await quiet.model.refreshNow(manual: true)
                XCTAssertNil(quiet.system.pending, "\(stage) \(seconds)")
                XCTAssertTrue(quiet.system.announced.isEmpty, "\(stage) \(seconds)")
                XCTAssertTrue(quiet.settings.quotaNotificationReceipts.deliveredFingerprints.isEmpty)
            }
        }
    }

    func testAReplyWithoutWindowsKeepsTheReceiptOfAShownReminder() async throws {
        let settings = try makeSettings()
        let system = InterruptedReminderSystem(pending: nil)
        let creditsOnly = CodexSnapshot(
            capturedAt: reset.addingTimeInterval(-600), executablePath: "/synthetic/codex",
            account: CodexAccount(authType: "chatGPT", email: "a@example.invalid", planType: "PLUS"),
            limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex, primary: nil, secondary: nil)])
        let readings = [
            snapshot(at: reset.addingTimeInterval(-2 * 3600)), creditsOnly,
            snapshot(at: reset.addingTimeInterval(-300)), snapshot(at: reset.addingTimeInterval(-240), used: 10)
        ]
        let time = OSAllocatedUnfairLock(initialState: readings[0].capturedAt)
        let model = makeIsolatedModel(
            service: SequenceSnapshotService(responses: readings.map {
                CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: $0, errorMessage: nil)
            }),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settings,
            notificationDelivery: system,
            clock: CodexMenuBarClock(
                now: { time.withLock { $0 } }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }))

        await model.refreshNow(manual: true)
        system.advance(to: reset.addingTimeInterval(-900))
        XCTAssertNotNil(system.shown)
        for reading in readings[1...2] {
            time.withLock { $0 = reading.capturedAt }
            await model.refreshNow(manual: true)
        }

        XCTAssertTrue(system.announced.isEmpty)
        XCTAssertTrue(settings.quotaNotificationReceipts.isResetReminderConfirmed)

        // A reading that names the window and needs no reminder withdraws it, also after the reminder was due.
        time.withLock { $0 = readings[3].capturedAt }
        await model.refreshNow(manual: true)
        XCTAssertNil(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon])
    }

    /// The choice, or the other account, is already saved when the app quits, and macOS takes the request after that.
    func testLaunchRemovesAReminderThatArrivedAfterItWasForgotten() async throws {
        for isOptOut in [true, false] {
            let run = try await relaunch(
                after: .afterInsertion, secondsBeforeReset: 3600, email: isOptOut ? "a@example.invalid" : "b@example.invalid",
                used: isOptOut ? 80 : 5
            ) { settings in
                if isOptOut { settings.setQuotaNotification(.fiveHourResetSoon, enabled: false) }
                settings.setQuotaNotificationReceipts(
                    settings.quotaNotificationReceipts.removing(.fiveHourResetSoon))
            }
            XCTAssertNotNil(run.system.pending)
            await run.model.start()
            XCTAssertNil(run.system.pending, "opt-out: \(isOptOut)")
            XCTAssertTrue(run.system.announced.isEmpty)
        }
    }

    private struct Relaunch {
        let model: CodexMenuBarModel
        let system: InterruptedReminderSystem
        let settings: CodexAppSettingsStore
        let snapshot: CodexSnapshot
    }

    /// Runs one model until its request stops at `stage`, then starts another one with copies of what the
    /// settings and macOS held at that moment. The first model cannot change either of them any more.
    private func relaunch(
        after stage: ReminderStage,
        secondsBeforeReset: TimeInterval,
        email: String = "a@example.invalid",
        used: Double = 80,
        alreadyPending: CodexQuotaScheduledNotification? = nil,
        beforeQuitting change: (CodexAppSettingsStore) -> Void = { _ in }
    ) async throws -> Relaunch {
        let settings = try makeSettings()
        let system = InterruptedReminderSystem(pending: alreadyPending, stopsAt: stage)
        let first = makeModel(
            snapshot: snapshot(at: reset.addingTimeInterval(-2 * 3600)), settings: settings, system: system)
        let interrupted = Task { await first.refreshNow(manual: true) }
        for _ in 0..<500 where system.isStopped == false { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(system.isStopped)
        XCTAssertTrue(settings.quotaNotificationReceipts.isResetReminderUnconfirmed)

        change(settings)
        let copiedSettings = try makeSettings()
        copiedSettings.setQuotaNotificationReceipts(settings.quotaNotificationReceipts)
        for kind in CodexQuotaNotificationKind.allCases {
            copiedSettings.setQuotaNotification(kind, enabled: settings.isQuotaNotificationEnabled(kind))
        }
        let now = reset.addingTimeInterval(-secondsBeforeReset)
        let copiedSystem = InterruptedReminderSystem(pending: system.pending)
        copiedSystem.advance(to: now)
        system.resume()
        await interrupted.value

        let next = snapshot(at: now, email: email, used: used)
        return Relaunch(
            model: makeModel(snapshot: next, settings: copiedSettings, system: copiedSystem),
            system: copiedSystem, settings: copiedSettings, snapshot: next)
    }

    private func makeSettings() throws -> CodexAppSettingsStore {
        let suite = "InterruptedResetReminder.\(UUID().uuidString)"
        suites.append(suite)
        let settings = CodexAppSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        settings.setQuotaNotificationsEnabled(true)
        return settings
    }

    private func makeModel(
        snapshot: CodexSnapshot, settings: CodexAppSettingsStore, system: InterruptedReminderSystem
    ) -> CodexMenuBarModel {
        makeIsolatedModel(
            service: SnapshotService(snapshot: snapshot),
            provider: StaticLocalUsageProvider(summary: nil),
            settingsStore: settings,
            notificationDelivery: system,
            clock: CodexMenuBarClock(
                now: { snapshot.capturedAt }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }))
    }

    private func snapshot(at date: Date, email: String = "a@example.invalid", used: Double = 80) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: date, executablePath: "/synthetic/codex",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "PLUS"),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: "Codex", bucket: .codex,
                    primary: CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 300, resetsAt: reset),
                    secondary: CodexQuotaWindow(
                        usedPercent: 20, windowDurationMinutes: 10_080, resetsAt: reset.addingTimeInterval(2 * 86_400)))
            ])
    }
}

private extension CodexQuotaNotificationReceipts {
    var isResetReminderConfirmed: Bool {
        deliveredFingerprints[.fiveHourResetSoon] != nil && isResetReminderUnconfirmed == false
    }
}

private enum ReminderStage: CaseIterable {
    case beforeAuthorisation, beforeInsertion, afterInsertion
}

/// Holds one reminder as macOS does, and can stop inside a request.
@MainActor
private final class InterruptedReminderSystem: CodexQuotaNotificationDelivering, CodexQuotaResetReminderScheduling {
    private(set) var announced: [CodexQuotaNotification] = []
    private(set) var pending: CodexQuotaScheduledNotification?
    private(set) var shown: CodexQuotaScheduledNotification?
    private var stopsAt: ReminderStage?
    private var stopped: CheckedContinuation<Void, Never>?
    var isStopped: Bool { stopped != nil }

    init(pending: CodexQuotaScheduledNotification?, stopsAt: ReminderStage? = nil) {
        self.pending = pending
        self.stopsAt = stopsAt
    }

    func resume() {
        stopped?.resume()
        stopped = nil
    }

    func advance(to now: Date) {
        guard let due = pending, due.fireDate <= now else { return }
        shown = due
        pending = nil
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        announced += notifications
        return notifications.map { CodexQuotaNotificationDeliveryResult(notification: $0, delivered: true) }
    }

    func scheduleResetReminder(_ reminder: CodexQuotaScheduledNotification) async -> Bool {
        await stop(at: .beforeAuthorisation)
        await stop(at: .beforeInsertion)
        pending = reminder
        await stop(at: .afterInsertion)
        return true
    }

    func cancelResetReminder() { pending = nil }

    func heldResetReminderFingerprints() async -> [String] {
        [pending, shown].compactMap { $0?.notification.fingerprint }
    }

    private func stop(at stage: ReminderStage) async {
        guard stopsAt == stage else { return }
        stopsAt = nil
        await withCheckedContinuation { stopped = $0 }
    }
}

private struct PermissionNotificationDelivery: CodexQuotaNotificationDelivering {
    let state: CodexNotificationAuthorizationState

    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        state
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        notifications.map { CodexQuotaNotificationDeliveryResult(notification: $0, delivered: false) }
    }
}

private struct StaticLocalUsageProvider: CodexLocalUsageProviding {
    let summary: CodexLocalUsageSummary?

    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult {
        summary.map(CodexLocalUsageFetchResult.available)
            ?? .unavailable("Local usage unavailable in test.")
    }
}

private actor CountingIncompleteLocalUsageProvider: CodexLocalUsageProviding {
    let summary: CodexLocalUsageSummary
    private(set) var fetchCount = 0

    init(summary: CodexLocalUsageSummary) {
        self.summary = summary
    }

    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult {
        fetchCount += 1
        return .available(summary)
    }
}

private func makeLocalUsageSummary(
    coverage: CodexLocalUsageCoverage = CodexLocalUsageCoverage(
        indexedFileCount: 1,
        selectedFileCount: 1,
        discoveredFileCount: 1,
        bytesRead: 0
    )
) -> CodexLocalUsageSummary {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let tokens = CodexLocalTokenUsage(
        inputTokens: 40_000,
        cachedInputTokens: 34_000,
        outputTokens: 2_000,
        reasoningOutputTokens: 500,
        totalTokens: 42_000
    )
    let period = CodexLocalUsagePeriodSummary(entryCount: 1, tokens: tokens)
    return CodexLocalUsageSummary(
        capturedAt: now,
        dataPath: "/Users/me/.codex/sessions",
        total: period,
        sessions: [
            CodexLocalSessionSummary(
                id: "s1",
                projectPath: "/Users/me/Codexex",
                latestModel: "gpt-5.1-codex-max",
                startedAt: now.addingTimeInterval(-300),
                lastActivityAt: now,
                entryCount: 1,
                commandCount: 4,
                tokens: tokens
            )
        ],
        projects: [
            CodexLocalProjectSummary(
                id: "/Users/me/Codexex",
                displayName: "Codexex",
                path: "/Users/me/Codexex",
                latestModel: "gpt-5.1-codex-max",
                lastActivityAt: now,
                sessionCount: 1,
                commandCount: 4,
                tokens: tokens
            )
        ],
        modelSummaries: [
            CodexLocalModelSummary(model: "gpt-5.1-codex-max", entryCount: 1, tokens: tokens)
        ],
        wasteSignals: [
            CodexLocalWasteSignal(
                id: "model-overkill",
                kind: .modelOverkill,
                title: "Model overkill",
                detail: "Max spent a lot for a small output."
            )
        ],
        configReport: CodexLocalConfigReport(severity: .ok, issues: []),
        latestProjectName: "Codexex",
        latestModel: "gpt-5.1-codex-max",
        contextWindowPercent: 42,
        sessionAutopsies: [
            CodexLocalSessionAutopsy(
                id: "s1",
                projectName: "Codexex",
                model: "gpt-5.1-codex-max",
                tokens: tokens,
                totalSharePercent: 100,
                commandCount: 4,
                entryCount: 1,
                lastActivityAt: now
            )
        ],
        attributionConfidence: CodexLocalAttributionConfidence(
            level: .high,
            title: "High confidence",
            detail: "All local token rows include project, model, and session data."
        ),
        coverage: coverage
    )
}

private struct FailingService: CodexServiceClient {
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "network down"])
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        throw UnusedTestServiceCallError()
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        throw UnusedTestServiceCallError()
    }

    func signOut() async throws {
        throw UnusedTestServiceCallError()
    }
}

private struct SignedOutService: CodexServiceClient {
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(
            authMode: nil,
            snapshot: nil,
            errorMessage: "Not signed in. Use the button below."
        )
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        throw UnusedTestServiceCallError()
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        throw UnusedTestServiceCallError()
    }

    func signOut() async throws {
        throw UnusedTestServiceCallError()
    }
}

private struct SnapshotService: CodexServiceClient {
    let snapshot: CodexSnapshot

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        throw UnusedTestServiceCallError()
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        throw UnusedTestServiceCallError()
    }

    func signOut() async throws {
        throw UnusedTestServiceCallError()
    }
}

private actor SequenceSnapshotService: CodexServiceClient {
    private var responses: [CodexServiceSnapshotResponse]

    init(responses: [CodexServiceSnapshotResponse]) {
        self.responses = responses
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        guard responses.isEmpty == false else { throw UnusedTestServiceCallError() }
        return responses.removeFirst()
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw UnusedTestServiceCallError() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw UnusedTestServiceCallError() }
    func signOut() async throws { throw UnusedTestServiceCallError() }
}

private struct UnusedTestServiceCallError: Error {}

private actor PendingAuthSignedOutSnapshotService: CodexServiceClient {
    private(set) var fetchCount = 0
    private(set) var beginCount = 0
    private(set) var polledFlowIDs: [String] = []

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        fetchCount += 1
        return CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: "Not signed in.")
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        beginCount += 1
        return CodexDeviceAuthStart(
            flowID: "flow-123456789012",
            verificationURL: URL(string: "https://chatgpt.com/activate")!,
            userCode: "CODE-123"
        )
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        polledFlowIDs.append(flowID)
        return CodexDeviceAuthPollResult(status: .pending)
    }

    func signOut() async throws {}
}

private actor SuspendedApprovalService: CodexServiceClient {
    private let snapshot: CodexSnapshot
    private var approval: CheckedContinuation<CodexDeviceAuthPollResult, Never>?
    private(set) var pollCount = 0

    init(snapshot: CodexSnapshot) {
        self.snapshot = snapshot
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        CodexDeviceAuthStart(
            flowID: "flow-123",
            verificationURL: URL(string: "https://chatgpt.com/activate")!,
            userCode: "CODE-123"
        )
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        pollCount += 1
        return await withCheckedContinuation { approval = $0 }
    }

    func approve() {
        approval?.resume(returning: CodexDeviceAuthPollResult(status: .signedIn))
        approval = nil
    }

    func signOut() async throws {}
}

/// One account is saved. The approval of another one waits until the test gives it, and its reading follows.
private actor ReplacementSignInService: CodexServiceClient {
    private var answer: CodexServiceSnapshotResponse
    private let replacement: CodexSnapshot
    private var approval: CheckedContinuation<CodexDeviceAuthPollResult, Never>?
    private(set) var fetchCount = 0
    private(set) var polledFlowIDs: [String] = []

    init(current: CodexSnapshot, replacement: CodexSnapshot) {
        answer = CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: current, errorMessage: nil)
        self.replacement = replacement
    }

    func setAnswer(_ answer: CodexServiceSnapshotResponse) {
        self.answer = answer
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        fetchCount += 1
        return answer
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        CodexDeviceAuthStart(
            flowID: "flow-b",
            verificationURL: URL(string: "https://chatgpt.com/activate")!,
            userCode: "CODE-B"
        )
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        polledFlowIDs.append(flowID)
        return await withCheckedContinuation { approval = $0 }
    }

    func approve() {
        answer = CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: replacement, errorMessage: nil)
        approval?.resume(returning: CodexDeviceAuthPollResult(status: .signedIn))
        approval = nil
    }

    func signOut() async throws {}
}

private actor SuspendedSignOutService: CodexServiceClient {
    private let snapshot: CodexSnapshot
    private var signOutContinuation: CheckedContinuation<Void, Never>?
    private(set) var fetchCount = 0
    private(set) var signOutCount = 0

    init(snapshot: CodexSnapshot) {
        self.snapshot = snapshot
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        fetchCount += 1
        return CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw UnusedTestServiceCallError() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw UnusedTestServiceCallError() }

    func signOut() async throws {
        signOutCount += 1
        await withCheckedContinuation { continuation in
            signOutContinuation = continuation
        }
    }

    func finishSignOut() {
        signOutContinuation?.resume()
        signOutContinuation = nil
    }
}

private actor ResetSignOutService: CodexServiceClient {
    private let errorMessage: String?
    private(set) var signOutCount = 0

    init(errorMessage: String? = nil) {
        self.errorMessage = errorMessage
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        throw UnusedTestServiceCallError()
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        throw UnusedTestServiceCallError()
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        throw UnusedTestServiceCallError()
    }

    func signOut() async throws {
        signOutCount += 1
        if let errorMessage {
            throw NSError(
                domain: "ResetSignOutService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: errorMessage]
            )
        }
    }
}

/// OpenAI asks the first account to wait. The second one is offline at first, and then gets a reading.
private actor AccountChangeDuringAWaitService: CodexServiceClient {
    private let retryAfter: Date
    private let snapshot: CodexSnapshot
    private(set) var fetchCount = 0

    init(retryAfter: Date, snapshot: CodexSnapshot) {
        self.retryAfter = retryAfter
        self.snapshot = snapshot
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        fetchCount += 1
        switch fetchCount {
        case 1:
            return CodexServiceSnapshotResponse(
                authMode: .chatGPT, snapshot: nil, errorMessage: "Try again shortly.", errorCode: .rateLimited,
                retryAfter: retryAfter)
        case 2:
            return CodexServiceSnapshotResponse(
                authMode: .chatGPT, snapshot: nil, errorMessage: "No internet connection.", errorCode: .offline)
        default:
            return CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
        }
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        CodexDeviceAuthStart(
            flowID: "flow-b", verificationURL: URL(string: "https://chatgpt.com/activate")!, userCode: "CODE-B")
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        CodexDeviceAuthPollResult(status: .signedIn)
    }

    func signOut() async throws {}
}

private actor DeviceAuthService: CodexServiceClient {
    private let snapshot: CodexSnapshot
    private var pollResults: [CodexDeviceAuthPollStatus]
    private let cancelErrorMessage: String?
    private(set) var beginCount = 0
    private(set) var pollCount = 0
    private(set) var fetchCount = 0
    private(set) var cancelledFlowIDs: [String] = []

    init(
        snapshot: CodexSnapshot,
        pollResults: [CodexDeviceAuthPollStatus],
        cancelErrorMessage: String? = nil
    ) {
        self.snapshot = snapshot
        self.pollResults = pollResults
        self.cancelErrorMessage = cancelErrorMessage
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        fetchCount += 1
        return CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        beginCount += 1
        return CodexDeviceAuthStart(
            flowID: "flow-123",
            verificationURL: URL(string: "https://chatgpt.com/activate")!,
            userCode: "CODE-123"
        )
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        pollCount += 1
        let status = pollResults.isEmpty ? CodexDeviceAuthPollStatus.pending : pollResults.removeFirst()
        return CodexDeviceAuthPollResult(status: status)
    }

    func cancelChatGPTSignIn(flowID: String) async throws {
        cancelledFlowIDs.append(flowID)
        if let cancelErrorMessage {
            throw NSError(
                domain: "DeviceAuthService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: cancelErrorMessage]
            )
        }
    }

    func signOut() async throws {}

    func beginInvocationCount() -> Int {
        beginCount
    }

    func cancelInvocationCount() -> Int {
        cancelledFlowIDs.count
    }
}
