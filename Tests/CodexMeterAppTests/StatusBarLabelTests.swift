import AppKit
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

@MainActor
final class StatusBarLabelTests: XCTestCase {
    func testMenuBarUsedModeShowsUsedPercentages() {
        let title = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(),
            isRefreshing: false,
            hasError: false,
            displayMode: .used,
            showFiveHour: true,
            showWeekly: true,
            insights: nil
        )

        XCTAssertEqual(title, "5H 13% W 70%")
    }

    func testMenuBarRemainingModeShowsRemainingPercentages() {
        let title = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(),
            isRefreshing: false,
            hasError: false,
            displayMode: .remaining,
            showFiveHour: true,
            showWeekly: true,
            insights: nil
        )

        XCTAssertEqual(title, "5H 87% W 30%")
    }

    func testWeeklyOnlyMenuBarShowsOnlyTheWeek() {
        let title = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(),
            isRefreshing: false,
            hasError: false,
            displayMode: .remaining,
            showFiveHour: false,
            showWeekly: true,
            insights: nil
        )

        XCTAssertEqual(title, "W 30%")
    }

    func testMenuBarPaceModeShowsWeeklyProjection() {
        let title = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(),
            isRefreshing: false,
            hasError: false,
            displayMode: .pace,
            showFiveHour: true,
            showWeekly: true,
            insights: CodexUsageInsights(
                weeklyPace: CodexUsageForecast(
                    message: "Projected 89% by reset",
                    tone: .caution,
                    confidence: .volatile,
                    currentPercent: 70,
                    projectedPercentAtReset: 89,
                    paceVariancePercent: -4
                ),
                fiveHourPressure: CodexUsageInsightRow(
                    title: "5-hour pressure",
                    message: "13% used",
                    detail: nil,
                    tone: .safe
                ),
                recentPeaks: CodexUsageInsightRow(
                    title: "Recent peaks",
                    message: "5H 13% · W 70%",
                    detail: nil,
                    tone: .safe
                )
            )
        )

        XCTAssertEqual(title, "W 70%->89% proj.")
    }

    func testWeeklyOnlyPaceMenuBarShowsWeeklyProjection() {
        let title = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(),
            isRefreshing: false,
            hasError: false,
            displayMode: .pace,
            showFiveHour: false,
            showWeekly: true,
            insights: CodexUsageInsights(
                weeklyPace: CodexUsageForecast(
                    message: "Projected 89% by reset",
                    tone: .caution,
                    confidence: .volatile,
                    currentPercent: 70,
                    projectedPercentAtReset: 89,
                    paceVariancePercent: -4
                ),
                fiveHourPressure: CodexUsageInsightRow(
                    title: "5-hour pressure",
                    message: "13% used",
                    detail: nil,
                    tone: .safe
                ),
                recentPeaks: CodexUsageInsightRow(
                    title: "Recent peaks",
                    message: "5H 13% · W 70%",
                    detail: nil,
                    tone: .safe
                )
            )
        )

        XCTAssertEqual(title, "W 70%->89% proj.")
    }

    func testNormalMenuBarImageUsesSeverityDotInTheStableSlot() {
        let image = StatusBarLabel.menuBarImage(hasError: false, isStale: false, severity: .safe)

        XCTAssertEqual(image.size, StatusBarLabel.imageSlotSize)
        XCTAssertFalse(image.isTemplate)
    }

    func testGaugeTakesTheSameSlotWithoutACurrentSeverity() throws {
        for (error, stale, severity) in [
            (true, false, CodexQuotaSeverity.risk), (false, true, .risk), (false, false, nil)
        ] as [(Bool, Bool, CodexQuotaSeverity?)] {
            let image = StatusBarLabel.menuBarImage(hasError: error, isStale: stale, severity: severity)
            XCTAssertTrue(image.isTemplate, "error \(error) stale \(stale)")
            XCTAssertEqual(image.size, StatusBarLabel.imageSlotSize)
            // A symbol name that the system does not know would leave the slot empty.
            let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            let hasInk = (0..<bitmap.pixelsWide).contains { x in
                (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
            }
            XCTAssertTrue(hasInk)
        }
    }

    func testSeverityStaysDuringACheckUnlessTheReadingIsOutOfDate() async throws {
        for (hoursLater, isStale) in [(0.0, false), (4.0, true)] {
            let now = SyntheticSnapshots.now.addingTimeInterval(hoursLater * 3600)
            let probe = CheckProbe()
            try await checkTwice(at: now, probe: probe)
            XCTAssertEqual(probe.states.count, 2)
            // The work that a check starts can hold the model a little longer than the check itself.
            let deadline = Date().addingTimeInterval(2)
            while probe.model != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertNil(probe.model, "stale \(isStale): the model outlives its checks")

            let state = try XCTUnwrap(probe.states.last)
            XCTAssertTrue(state.isRefreshing)
            XCTAssertNotNil(state.severity)
            XCTAssertEqual(state.isStale, isStale)
            let image = StatusBarLabel.menuBarImage(
                hasError: state.hasError, isStale: state.isStale, severity: state.severity)
            XCTAssertEqual(image.isTemplate, isStale, "only an old reading loses its dot")
        }
    }

    /// The model lives only as long as this call and the work that it starts.
    private func checkTwice(at now: Date, probe: CheckProbe) async throws {
        let model = makeIsolatedModel(
            service: ProbedCheckService(probe: probe), provider: ImmediateLocalUsageProvider(),
            clock: CodexMenuBarClock(now: { now }, sleep: { _ in throw CancellationError() }))
        probe.model = model
        await model.refreshNow(manual: true)
        await model.refreshNow(manual: true)
        XCTAssertNotNil(probe.model)
    }

    func testUsedUpAllowanceShowsTheTimeUntilItsReset() {
        let now = SyntheticSnapshots.now
        func title(
            _ fiveHour: (Double, TimeInterval), _ weekly: (Double, TimeInterval), mode: CodexMenuBarDisplayMode = .used
        ) -> String {
            StatusBarLabel.makeTitle(
                snapshot: SyntheticSnapshots.snapshot(
                    fiveHourUsed: fiveHour.0, fiveHourReset: now.addingTimeInterval(fiveHour.1),
                    weeklyUsed: weekly.0, weeklyReset: now.addingTimeInterval(weekly.1)),
                isRefreshing: false, hasError: false, displayMode: mode, showFiveHour: true, showWeekly: true,
                insights: paceInsights(evidence: .currentCycle), now: now)
        }
        let minute = 60.0, day = 86_400.0
        XCTAssertEqual(title((100, 42 * minute + 10), (40, 2 * day)), "5H resets 42m W 40%")
        XCTAssertEqual(title((100, 30), (40, 2 * day)), "5H resets <1m W 40%")
        XCTAssertEqual(title((64, 60 * minute), (100, 3 * day), mode: .remaining), "5H 36% W resets 3d")
        XCTAssertEqual(title((64, 60 * minute), (100, 3 * day), mode: .pace), "5H 64% W resets 3d")
        XCTAssertEqual(title((100, 42 * minute), (100, 125 * minute)), "W resets 2h 05m", "work waits for the later reset")
        XCTAssertEqual(title((95, 42 * minute), (40, 2 * day)), "5H 95% W 40%")
        XCTAssertEqual(title((100, -1), (40, 2 * day)), "5H 100% W 40%", "a passed reset is not a refill")
    }

    func testCountdownIsRedrawnWhenItsTextChangesAndOnlyWhileItIsShown() {
        let now = SyntheticSnapshots.now
        func change(used: Double, reset: TimeInterval) -> TimeInterval? {
            StatusBarLabel.nextTitleChange(
                awaited: StatusBarLabel.awaitedResets(
                    snapshot: SyntheticSnapshots.snapshot(
                        fiveHourUsed: used, fiveHourReset: now.addingTimeInterval(reset), weeklyUsed: nil),
                    showFiveHour: true, showWeekly: true, now: now),
                now: now
            )?.timeIntervalSince(now)
        }
        XCTAssertEqual(change(used: 100, reset: 42 * 60 + 10), 11)
        XCTAssertEqual(change(used: 100, reset: 30), 31)
        XCTAssertNil(change(used: 100, reset: -1))
        XCTAssertNil(change(used: 95, reset: 42 * 60))
    }

    func testOnlyAShownPeriodCountsDownAlsoWhenItsLengthIsUnknown() {
        let now = SyntheticSnapshots.now
        let bothUsedUp = SyntheticSnapshots.snapshot(
            fiveHourUsed: 100, fiveHourReset: now.addingTimeInterval(42 * 60 + 10),
            weeklyUsed: 100, weeklyReset: now.addingTimeInterval(3 * 86_400 + 5))
        let unknown = CodexSnapshot(
            capturedAt: now, executablePath: "/synthetic/codex", account: bothUsedUp.account,
            limits: [CodexLimit(
                id: "codex", rawLimitName: "Codex", bucket: .codex,
                primary: CodexQuotaWindow(
                    usedPercent: 100, windowDurationMinutes: nil, resetsAt: now.addingTimeInterval(42 * 60 + 10)),
                secondary: nil)])
        for (snapshot, showFiveHour, showWeekly, title, wait) in [
            (unknown, true, true, "Quota resets 42m", 11),
            (bothUsedUp, true, false, "5H resets 42m", 11),
            (bothUsedUp, false, true, "W resets 3d", 6),
            (bothUsedUp, false, false, "Codexex", nil),
        ] as [(CodexSnapshot, Bool, Bool, String, TimeInterval?)] {
            let awaited = StatusBarLabel.awaitedResets(
                snapshot: snapshot, showFiveHour: showFiveHour, showWeekly: showWeekly, now: now)
            XCTAssertEqual(
                StatusBarLabel.makeTitle(
                    snapshot: snapshot, isRefreshing: false, hasError: false, displayMode: .used,
                    showFiveHour: showFiveHour, showWeekly: showWeekly, insights: nil, awaited: awaited, now: now),
                title)
            XCTAssertEqual(
                StatusBarLabel.nextTitleChange(awaited: awaited, now: now)?.timeIntervalSince(now), wait, title)
        }
    }

    /// Follows the timer from a used-up week to its reset. The title must be right at each second, although it is
    /// built only when the timer fires.
    func testTheTimerMissesNoChangeOfTheCountdownAndSleepsWhileItShowsDays() {
        let start = SyntheticSnapshots.now
        let snapshot = SyntheticSnapshots.snapshot(
            fiveHourUsed: 100, fiveHourReset: start.addingTimeInterval(47 * 60),
            weeklyUsed: 100, weeklyReset: start.addingTimeInterval(4 * 86_400 + 7_500))
        func awaited(_ now: Date) -> [StatusBarLabel.AwaitedReset] {
            StatusBarLabel.awaitedResets(snapshot: snapshot, showFiveHour: true, showWeekly: true, now: now)
        }
        func title(_ now: Date) -> String {
            StatusBarLabel.makeTitle(
                snapshot: snapshot, isRefreshing: false, hasError: false, displayMode: .used,
                showFiveHour: true, showWeekly: true, insights: nil, awaited: awaited(now), now: now)
        }

        var now = start
        var wakesWhileDaysAreShown = 0
        var titles: [String] = []
        while let next = StatusBarLabel.nextTitleChange(awaited: awaited(now), now: now) {
            let shown = title(now)
            titles.append(shown)
            if shown.hasSuffix("d") { wakesWhileDaysAreShown += 1 }
            XCTAssertGreaterThan(next, now)
            // The timer fires up to a second after the change, and the text stays right until then.
            let wait = next.timeIntervalSince(now)
            for part in [0.25, 0.5, 0.75] { XCTAssertEqual(title(now.addingTimeInterval(wait * part)), shown) }
            XCTAssertEqual(title(next.addingTimeInterval(-1.5)), shown)
            now = next
        }
        XCTAssertEqual(Array(titles.prefix(5)), [
            "W resets 4d", "5H 100% W resets 4d", "5H 100% W resets 3d", "5H 100% W resets 2d", "5H 100% W resets 47h",
        ])
        XCTAssertEqual(wakesWhileDaysAreShown, 4, "one for each change, not one for each hour")
        XCTAssertEqual(titles.last, "5H 100% W resets <1m")
        XCTAssertEqual(Set(titles).count, titles.count, "no wake leaves the title as it was")
        XCTAssertEqual(title(now), "5H 100% W 100%")
    }

    func testOldAPIBalanceIsDimmedByTheQuotaAgeLimit() async {
        let checkedAt = SyntheticSnapshots.now
        let monitor = OpenAIMonitorModel(
            client: OpenAIAPIClient { request in
                (Data(#"{"total_available":2.37}"#.utf8),
                 HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            load: { OpenAIAPICredential(key: "sess-test-fixture", kind: .billingSession) },
            persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in }, clock: { checkedAt })
        let model = makeIsolatedModel(provider: IdleLocalUsageProvider(), apiMonitor: monitor)
        await model.refreshNow(manual: true)
        await monitor.waitForPendingRequest()
        let deadline = checkedAt.addingTimeInterval(model.quotaFreshness.ageLimit)

        let current = CodexStatusItemViewState(model: model, now: deadline.addingTimeInterval(-1))
        XCTAssertEqual(current.title, "$2.37")
        XCTAssertFalse(current.shouldDim)
        XCTAssertEqual(current.nextTimedUpdate, deadline)

        let old = CodexStatusItemViewState(model: model, now: deadline)
        XCTAssertTrue(old.isStale)
        XCTAssertTrue(old.shouldDim)
        XCTAssertNil(old.nextTimedUpdate)
    }

    func testAccountWithoutPrepaidCreditsIsNotShownAsZeroDollars() async {
        for (reply, title) in [
            (#"{"total_available":0,"total_granted":0}"#, "No prepaid credits"),
            (#"{"total_available":0,"total_granted":5}"#, "$0.00"),
            (#"{"total_available":0}"#, "$0.00"),
        ] {
            let monitor = OpenAIMonitorModel(
                client: OpenAIAPIClient { request in
                    (Data(reply.utf8),
                     HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                },
                load: { OpenAIAPICredential(key: "sess-test-fixture", kind: .billingSession) },
                persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in })
            let model = makeIsolatedModel(provider: IdleLocalUsageProvider(), apiMonitor: monitor)
            await model.refreshNow(manual: true)
            await monitor.waitForPendingRequest()

            let state = CodexStatusItemViewState(model: model)
            XCTAssertEqual(state.title, title)
            XCTAssertEqual(state.tooltip.contains("remaining"), title == "$0.00", state.tooltip)
        }
    }

    func testSignedOutTitleIsIdentifiable() {
        let title = StatusBarLabel.makeTitle(
            snapshot: nil, isRefreshing: false, hasError: false, displayMode: .used,
            showFiveHour: false, showWeekly: false, insights: nil, isSignedOut: true
        )
        XCTAssertEqual(title, "Sign in")
    }

    func testTitleIsNeverEmptyWithBothDisplaysOffAndNoSnapshot() {
        let title = StatusBarLabel.makeTitle(
            snapshot: nil, isRefreshing: false, hasError: false, displayMode: .used,
            showFiveHour: false, showWeekly: false, insights: nil
        )
        XCTAssertEqual(title, "Codexex")
        XCTAssertEqual(StatusBarLabel.boundedTitle("  "), "Codexex")
    }

    func testPaceFollowsTheWeeklySwitch() {
        let title = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(), isRefreshing: false, hasError: false, displayMode: .pace,
            showFiveHour: true, showWeekly: false, insights: paceInsights(evidence: .currentCycle)
        )
        XCTAssertEqual(title, "5H 13%")
    }

    func testMissingCurrentWeekNeverShowsAnOldProjection() {
        let fiveHourOnly = CodexSnapshot(
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
            executablePath: "/Applications/Codexex.app",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: "PRO"),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: "Codex", bucket: .codex,
                    primary: CodexQuotaWindow(usedPercent: 13, windowDurationMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_800_007_200)),
                    secondary: nil
                )
            ]
        )
        let missingWeek = StatusBarLabel.makeTitle(
            snapshot: fiveHourOnly, isRefreshing: false, hasError: false, displayMode: .pace,
            showFiveHour: true, showWeekly: true, insights: paceInsights(evidence: .currentCycle)
        )
        XCTAssertEqual(missingWeek, "5H 13% W --")

        let oldEvidence = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(), isRefreshing: false, hasError: false, displayMode: .pace,
            showFiveHour: true, showWeekly: true, insights: paceInsights(evidence: .noCurrentCycle)
        )
        XCTAssertEqual(oldEvidence, "5H 13% W 70%")
    }

    func testTitleIsBoundedAndTabularDigitsAreRequested() {
        let long = StatusBarLabel.boundedTitle("$123,456,789,012,345,678.90 remaining")
        XCTAssertLessThanOrEqual(long.count, StatusBarLabel.maximumTitleLength)
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertNotNil(StatusBarLabel.titleAttributes()[.font])
    }

    func testTooltipCarriesPeriodsDirectionCheckTimeAndResets() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tooltip = StatusBarLabel.tooltip(
            snapshot: makeSnapshot(), direction: .left, displayMode: .remaining, insights: nil,
            lastUpdatedAt: now, isRefreshing: false, errorText: nil, isStale: true, isSignedOut: false, now: now
        )
        XCTAssertTrue(tooltip.contains("5-hour: 87% left · resets"))
        XCTAssertTrue(tooltip.contains("Weekly: 30% left · resets"))
        XCTAssertTrue(tooltip.contains("Checked"))
        XCTAssertTrue(tooltip.contains("out of date"))
    }

    func testTooltipStaysTrueWhileItIsNotRebuilt() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let texts = [0, 30 * 60, 90 * 60].map { later in
            StatusBarLabel.tooltip(
                snapshot: makeSnapshot(), direction: .used, displayMode: .used, insights: nil,
                lastUpdatedAt: now, isRefreshing: false, errorText: nil, isStale: false, isSignedOut: false,
                now: now.addingTimeInterval(later))
        }
        XCTAssertEqual(Set(texts).count, 1, texts.joined(separator: "\n"))
        XCTAssertFalse(texts[0].contains("Today"), texts[0])
    }

    func testTooltipSaysResetsOnlyForAResetStillToCome() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = CodexSnapshot(
            capturedAt: now, executablePath: "/Applications/Codexex.app",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: "PRO"),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: "Codex", bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: 13, windowDurationMinutes: 300, resetsAt: now.addingTimeInterval(-60)),
                    secondary: CodexQuotaWindow(usedPercent: 70, windowDurationMinutes: 10_080, resetsAt: nil))
            ])
        let tooltip = StatusBarLabel.tooltip(
            snapshot: snapshot, direction: .used, displayMode: .used, insights: nil,
            lastUpdatedAt: now, isRefreshing: false, errorText: nil, isStale: true, isSignedOut: false, now: now
        )
        XCTAssertTrue(tooltip.contains("5-hour: 13% used · \(CodexTimeText.resetPassed)"), tooltip)
        XCTAssertTrue(tooltip.contains("Weekly: 70% used · \(CodexTimeText.resetUnavailable)"), tooltip)
    }

    func testPaceKeepsAProjectionAboveTheAllowance() {
        let insights = paceInsights(evidence: .currentCycle, projected: 115)
        let title = StatusBarLabel.makeTitle(
            snapshot: makeSnapshot(), isRefreshing: false, hasError: false, displayMode: .pace,
            showFiveHour: true, showWeekly: true, insights: insights
        )
        XCTAssertEqual(title, "W 70%->115% proj.")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tooltip = StatusBarLabel.tooltip(
            snapshot: makeSnapshot(), direction: .used, displayMode: .pace, insights: insights,
            lastUpdatedAt: now, isRefreshing: false, errorText: nil, isStale: false, isSignedOut: false, now: now
        )
        XCTAssertTrue(tooltip.contains("115% projected at reset"), tooltip)
    }

    private func paceInsights(evidence: CodexForecastEvidence, projected: Double = 89) -> CodexUsageInsights {
        CodexUsageInsights(
            weeklyPace: CodexUsageForecast(
                message: "Projected 89% by reset",
                tone: .caution,
                confidence: .volatile,
                currentPercent: 70,
                projectedPercentAtReset: projected,
                paceVariancePercent: -4,
                evidence: evidence
            ),
            fiveHourPressure: CodexUsageInsightRow(title: "5-hour pressure", message: "13% used", detail: nil, tone: .safe),
            recentPeaks: CodexUsageInsightRow(title: "Recent peaks", message: "5H 13% · W 70%", detail: nil, tone: .safe)
        )
    }

    private func makeSnapshot() -> CodexSnapshot {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return CodexSnapshot(
            capturedAt: now,
            executablePath: "/Applications/Codexex.app",
            account: CodexAccount(
                authType: "chatGPT",
                email: "user@example.com",
                planType: "PRO"
            ),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: 13,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(2 * 60 * 60)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: 70,
                        windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(2 * 24 * 60 * 60)
                    )
                )
            ]
        )
    }
}

private struct ImmediateLocalUsageProvider: CodexLocalUsageProviding {
    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult { .unavailable("Synthetic.") }
}

/// Records the menu bar state while a check waits for its answer. The model owns the probe through its service.
@MainActor
private final class CheckProbe {
    weak var model: CodexMenuBarModel?
    private(set) var states: [CodexStatusItemViewState] = []

    func record() {
        if let model { states.append(CodexStatusItemViewState(model: model)) }
    }
}

private struct ProbedCheckService: CodexServiceClient {
    let probe: CheckProbe

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        await probe.record()
        return CodexServiceSnapshotResponse(
            authMode: .chatGPT, snapshot: SyntheticSnapshots.snapshot(), errorMessage: nil)
    }
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw SyntheticFailure() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw SyntheticFailure() }
    func signOut() async throws {}
}
