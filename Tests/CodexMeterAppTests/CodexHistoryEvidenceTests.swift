import XCTest
import CodexMeterCore
@testable import CodexMeterApp

final class CodexHistoryEvidenceTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    // Noon UTC on a synthetic day.
    private let now = Date(timeIntervalSince1970: 1_799_971_200 + 12 * 3_600)

    private func sample(
        daysAgo: Double,
        weekly: Double?,
        fiveHour: Double? = nil,
        weeklyReset: Date? = nil,
        namesWeeklyReset: Bool = true,
        scope: String? = nil
    ) -> CodexUsageHistorySample {
        let date = now.addingTimeInterval(-daysAgo * 86_400)
        return CodexUsageHistorySample(
            capturedAt: date,
            fiveHour: fiveHour.map {
                CodexUsageHistoryWindow(usedPercent: $0, windowDurationMinutes: 300, resetsAt: date.addingTimeInterval(3_600))
            },
            weekly: weekly.map {
                CodexUsageHistoryWindow(
                    usedPercent: $0,
                    windowDurationMinutes: 10_080,
                    resetsAt: namesWeeklyReset ? weeklyReset ?? date.addingTimeInterval(4 * 86_400) : nil
                )
            },
            accountScope: scope
        )
    }

    private func snapshot(
        weeklyUsed: Double?,
        weeklyReset: Date?,
        email: String = "a@example.test",
        fiveHourUsed: Double = 10,
        namesFiveHourReset: Bool = true,
        checkedAt: Date? = nil
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: checkedAt ?? now,
            executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "pro"),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: nil, bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: fiveHourUsed, windowDurationMinutes: 300,
                        resetsAt: namesFiveHourReset ? now.addingTimeInterval(3_600) : nil
                    ),
                    secondary: weeklyUsed.map {
                        CodexQuotaWindow(usedPercent: $0, windowDurationMinutes: 10_080, resetsAt: weeklyReset)
                    }
                )
            ]
        )
    }

    // MARK: #32 evidence

    func testMissingProjectionOrCurrentValueIsNeverNoPressure() {
        let missingBoth = CodexUsageForecast(
            message: "Need reset data", tone: .caution, confidence: .tooEarly,
            currentPercent: nil, projectedPercentAtReset: nil, paceVariancePercent: nil
        )
        let missingProjection = CodexUsageForecast(
            message: "Learning", tone: .caution, confidence: .learning,
            currentPercent: 0, projectedPercentAtReset: nil, paceVariancePercent: nil
        )
        let missingCurrent = CodexUsageForecast(
            message: "x", tone: .safe, confidence: .stable,
            currentPercent: nil, projectedPercentAtReset: 0, paceVariancePercent: nil
        )
        let measuredZero = CodexUsageForecast(
            message: "Projected 0% by reset", tone: .safe, confidence: .stable,
            currentPercent: 0, projectedPercentAtReset: 0, paceVariancePercent: 0
        )

        XCTAssertFalse(missingBoth.isMeasuredZeroPressure)
        XCTAssertFalse(missingProjection.isMeasuredZeroPressure)
        XCTAssertFalse(missingCurrent.isMeasuredZeroPressure)
        XCTAssertTrue(measuredZero.isMeasuredZeroPressure)

        let shown = PopupPresentation.historyForecast(measuredZero, availability: .supportedEstimate, now: now)
        XCTAssertEqual(shown.headline, "No pressure")
        for forecast in [missingBoth, missingProjection, missingCurrent] {
            let presentation = PopupPresentation.historyForecast(forecast, availability: .learning, now: now)
            XCTAssertNotEqual(presentation.headline, "No pressure")
        }
    }

    func testUnusedWeekFromRealReadingsShowsNoPressure() {
        let samples = (0...3).map { sample(daysAgo: Double($0) / 24, weekly: 0, weeklyReset: now.addingTimeInterval(4 * 86_400)) }
        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertTrue(forecast.isMeasuredZeroPressure)
        XCTAssertEqual(
            PopupPresentation.historyForecast(forecast, availability: .supportedEstimate, now: now).headline,
            "No pressure"
        )
    }

    func testPassedResetsEndThePressureAndTheForecastWithoutANewReading() {
        let weeklyReset = now.addingTimeInterval(2 * 86_400)
        let samples = (0...3).map { sample(daysAgo: Double($0) / 4, weekly: 30, weeklyReset: weeklyReset) }
        var state = CodexDashboardState()
        state.applySnapshot(
            snapshot(weeklyUsed: 30, weeklyReset: weeklyReset, fiveHourUsed: 95),
            historyState: CodexHistoryRepositoryState(samples: samples, forecastSamples: samples, insights: nil)
        )
        func severity(at moment: Date) -> CodexQuotaSeverity? {
            state.refreshInsights(now: moment)
            return PopupPresentation.summary(
                snapshot: state.snapshot,
                insights: state.usageInsights,
                showFiveHour: true
            )?.severity
        }

        XCTAssertEqual(severity(at: now.addingTimeInterval(1_800)), .risk)
        // The 5-hour window has reset; the week still runs.
        XCTAssertEqual(severity(at: now.addingTimeInterval(3_601)), .safe)
        XCTAssertNotNil(state.usageInsights?.weeklyPace.projectedPercentAtReset)
        // The week has reset as well.
        XCTAssertEqual(severity(at: weeklyReset.addingTimeInterval(1)), .tooEarly)
        XCTAssertNil(state.usageInsights?.weeklyPace.projectedPercentAtReset)
    }

    func testOldCycleDoesNotDriveCurrentWeeklyPace() throws {
        // Three readings in an earlier cycle that already ended; the snapshot has a new reset.
        let oldReset = now.addingTimeInterval(-86_400)
        let history = (4...6).map { sample(daysAgo: Double($0), weekly: 80, weeklyReset: oldReset) }
        let currentReset = now.addingTimeInterval(5 * 86_400)

        let insights = try XCTUnwrap(CodexUsageHistoryAnalytics.insights(
            snapshot: snapshot(weeklyUsed: 2, weeklyReset: currentReset),
            samples: history,
            now: now
        ))

        XCTAssertEqual(insights.weeklyPace.evidence, .noCurrentCycle)
        XCTAssertNil(insights.weeklyPace.projectedPercentAtReset)
        XCTAssertEqual(insights.weeklyPace.confidence, .tooEarly)
        let summary = PopupPresentation.summary(
            snapshot: snapshot(weeklyUsed: 2, weeklyReset: currentReset),
            insights: insights,
            showFiveHour: false
        )
        XCTAssertEqual(summary?.severity, .tooEarly, "an old cycle must not set the status dot")
    }

    func testAMovedWeeklyResetLeavesTheOldReadingsOutOfForecastAndNotice() throws {
        let oldReset = now.addingTimeInterval(3 * 86_400)
        let newReset = now.addingTimeInterval(7 * 86_400)
        let history = [(1.0, 80.0), (0.5, 90.0), (0.25, 95.0)].map {
            sample(daysAgo: $0.0, weekly: $0.1, weeklyReset: oldReset)
        }
        func result(
            used: Double, reset: Date, samples: [CodexUsageHistorySample]
        ) throws -> (pace: CodexUsageForecast, notices: [CodexQuotaNotificationKind]) {
            let reading = snapshot(weeklyUsed: used, weeklyReset: reset, email: "a@example.invalid")
            let insights = try XCTUnwrap(CodexUsageHistoryAnalytics.insights(snapshot: reading, samples: samples, now: now))
            let plan = CodexQuotaNotificationPlanner.plan(
                snapshot: reading, insights: insights, preferences: .enabled, receipts: .empty, now: now
            )
            return (insights.weeklyPace, plan.notifications.map(\.kind))
        }

        // Before the reset these readings do raise the notice.
        XCTAssertEqual(try result(used: 95, reset: oldReset, samples: history).notices, [.weeklyForecastRisk])

        // Without and with a stored reading of the restarted week.
        for samples in [history, history + [sample(daysAgo: 0, weekly: 3, weeklyReset: newReset)]] {
            let after = try result(used: 3, reset: newReset, samples: samples)
            XCTAssertNil(after.pace.projectedPercentAtReset)
            XCTAssertNotEqual(after.pace.tone, .danger)
            XCTAssertEqual(after.pace.resetAt, newReset)
            XCTAssertTrue(after.notices.isEmpty)
        }
    }

    func testFullSnapshotMarksTheWeekUsedUpWithoutAMatchingHistoryReading() throws {
        let reset = now.addingTimeInterval(4 * 86_400)
        let oldCycle = (4...6).map { sample(daysAgo: Double($0), weekly: 80, weeklyReset: now.addingTimeInterval(-86_400)) }
        let behind = [sample(daysAgo: 0.5, weekly: 95, weeklyReset: reset)]
        let histories: [[CodexUsageHistorySample]] = [[], oldCycle, behind]
        func pace(used: Double, reset: Date?, history: [CodexUsageHistorySample]) throws -> CodexUsageForecast {
            try XCTUnwrap(CodexUsageHistoryAnalytics.insights(
                snapshot: snapshot(weeklyUsed: used, weeklyReset: reset), samples: history, now: now
            )).weeklyPace
        }

        for history in histories {
            let full = try pace(used: 100, reset: reset, history: history)
            XCTAssertTrue(full.isUsedUp)
            XCTAssertEqual(full.message, "Used up until reset")
            XCTAssertEqual(full.tone, .danger)
            XCTAssertEqual(full.resetAt, reset)
            XCTAssertFalse(try pace(used: 99, reset: reset, history: history).isUsedUp)
        }
        // A reset that has passed or is unknown says nothing about the present week.
        for reset in [now.addingTimeInterval(-60), nil] {
            XCTAssertFalse(try pace(used: 100, reset: reset, history: []).isUsedUp)
        }
    }

    func testAbsentWeeklyWindowOrResetYieldsNoProjection() throws {
        let history = (1...4).map { sample(daysAgo: Double($0), weekly: 70, weeklyReset: now.addingTimeInterval(86_400)) }
        for snap in [snapshot(weeklyUsed: nil, weeklyReset: nil), snapshot(weeklyUsed: 5, weeklyReset: nil)] {
            let pace = try XCTUnwrap(CodexUsageHistoryAnalytics.insights(snapshot: snap, samples: history, now: now)).weeklyPace
            XCTAssertNil(pace.projectedPercentAtReset)
            XCTAssertFalse(pace.isMeasuredZeroPressure)
        }
    }

    func testOtherAccountsSamplesAreIgnored() throws {
        let reset = now.addingTimeInterval(86_400)
        let own = CodexAccountScope(account: CodexAccount(authType: "chatGPT", email: "a@example.test", planType: "pro"))!.rawValue
        let others = (1...4).map { sample(daysAgo: Double($0) / 4, weekly: 90, weeklyReset: reset, scope: "other") }
        let pace = try XCTUnwrap(CodexUsageHistoryAnalytics.insights(
            snapshot: snapshot(weeklyUsed: 3, weeklyReset: reset), samples: others, now: now
        )).weeklyPace
        XCTAssertNil(pace.projectedPercentAtReset)
        XCTAssertNotEqual(own, "other")
    }

    func testAvailabilityStatesAreDistinct() {
        let supported = CodexUsageForecast(
            message: "Projected 60% by reset", tone: .safe, confidence: .stable,
            currentPercent: 30, projectedPercentAtReset: 60, paceVariancePercent: 0
        )
        let early = CodexUsageForecast(
            message: "Early estimate", tone: .safe, confidence: .estimatedFromHistory,
            currentPercent: 5, projectedPercentAtReset: 50, paceVariancePercent: nil
        )
        let learning = CodexUsageForecast(
            message: "Learning", tone: .caution, confidence: .learning,
            currentPercent: 5, projectedPercentAtReset: nil, paceVariancePercent: nil
        )
        let stale = CodexUsageForecast(
            message: "Need reset data", tone: .caution, confidence: .tooEarly,
            currentPercent: nil, projectedPercentAtReset: nil, paceVariancePercent: nil, evidence: .noCurrentCycle
        )

        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 0, forecast: nil, failure: nil), .firstUse)
        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 0, forecast: nil, failure: "disk"), .unavailable)
        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 9, forecast: supported, failure: "disk"), .unavailable)
        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 9, forecast: supported, failure: nil), .supportedEstimate)
        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 2, forecast: early, failure: nil), .olderEstimate)
        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 9, forecast: stale, failure: nil), .olderEstimate)
        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 2, forecast: learning, failure: nil), .learning)
        XCTAssertTrue(CodexHistoryAvailability.firstUse.explanation.contains("builds"))
        XCTAssertTrue(CodexHistoryAvailability.unavailable.explanation.contains("Current quota is unaffected"))
    }

    func testFailedLoadReportsUnavailableInsteadOfFirstUse() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("evidence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("usage-history.json")
        let scope = CodexAccountScope(rawValue: "scope-a")

        let firstUse = await CodexUsageHistoryStore(fileURL: url).loadResult(now: now, scope: scope)
        XCTAssertNil(firstUse.failure)
        XCTAssertTrue(firstUse.samples.isEmpty)

        try Data("not json".utf8).write(to: url)
        let failed = await CodexUsageHistoryStore(fileURL: url).loadResult(now: now, scope: scope)
        XCTAssertNotNil(failed.failure)
        XCTAssertTrue(failed.samples.isEmpty)
        XCTAssertEqual(CodexHistoryAvailability.resolve(sampleCount: 0, forecast: nil, failure: failed.failure), .unavailable)
    }

    @MainActor
    func testDiagnosticsNamesTheHistoryFailureInsteadOfACount() async throws {
        let suite = "history-failure-\(UUID().uuidString)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(suite).json")
        defer {
            for suffix in ["", ".damaged"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
        }
        try Data("not json".utf8).write(to: url)
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: SyntheticSnapshots.snapshot()),
            provider: QueuedLocalUsageProvider(),
            suite: suite
        )

        await model.refreshNow(manual: true)
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now)

        XCTAssertTrue(report.contains("  History: unavailable. The usage history file was damaged."), report)
        XCTAssertFalse(report.contains("History readings:"), report)
        XCTAssertFalse(report.contains(url.lastPathComponent), report)
    }

    @MainActor
    func testDiagnosticsNamesAMonthlyWindow() async {
        let limit = CodexLimit(
            id: "codex", rawLimitName: "Codex", bucket: .codex,
            primary: CodexQuotaWindow(usedPercent: 40, windowDurationMinutes: 10_080, resetsAt: nil),
            secondary: CodexQuotaWindow(usedPercent: 90, windowDurationMinutes: 43_200, resetsAt: nil)
        )
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: CodexSnapshot(
                capturedAt: SyntheticSnapshots.now, executablePath: "",
                account: CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: "PRO"),
                limits: [limit])),
            provider: QueuedLocalUsageProvider()
        )

        await model.refreshNow(manual: true)
        let report = model.diagnosticsReport(now: SyntheticSnapshots.now)

        XCTAssertTrue(report.contains("  Monthly: 90% used, 10% left"), report)
        XCTAssertFalse(report.contains("Unknown period"), report)
    }

    func testEstimateNamesRangeAndResetTimeNotTheMethod() {
        let reset = now.addingTimeInterval(2 * 86_400)
        let forecast = CodexUsageForecast(
            message: "Projected 68% by reset", tone: .safe, confidence: .machineLearned,
            currentPercent: 40, projectedPercentAtReset: 68, paceVariancePercent: 3,
            resetAt: reset, likelyLowerPercent: 60, likelyUpperPercent: 75
        )
        let sentence = forecast.likelyUseSentence(now: now, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(sentence?.hasPrefix("likely 60-75% used by reset ") == true, sentence ?? "nil")
        XCTAssertFalse(CodexForecastConfidence.machineLearned.label.contains("ML"))

        let over = CodexUsageForecast(
            message: "Projected 115% by reset", tone: .danger, confidence: .stable,
            currentPercent: 90, projectedPercentAtReset: 115, paceVariancePercent: 20,
            resetAt: reset, likelyLowerPercent: 110, likelyUpperPercent: 120
        )
        XCTAssertTrue(over.likelyUseSentence(now: now)?.contains("110-120%") == true)
        let presentation = PopupPresentation.historyForecast(over, availability: .supportedEstimate, now: now)
        XCTAssertEqual(presentation.headline, "Projected 115% by reset")
        XCTAssertTrue(CodexQuotaPercentFormatter.projectedText(projectedUsedPercent: 115).contains("115%"))
    }

    // MARK: #31 geometry

    func testIrregularDaysKeepRealSpacingAndAlignAcrossSeries() {
        let samples = [
            sample(daysAgo: 29, weekly: 20, fiveHour: 10),
            sample(daysAgo: 28, weekly: 25, fiveHour: nil),
            sample(daysAgo: 0, weekly: 60, fiveHour: 30)
        ]
        let view = CodexHistoryViewCache().view(.init(samples: samples, mode: .dailyPeaks, showFiveHour: true, now: now, calendar: calendar))
        let geometry = HistoryPlotGeometry(domain: view.chart.domain, size: CGSize(width: 300, height: 40))

        let weeklyX = view.chart.weeklyPoints.map { geometry.x(for: $0.date) }
        XCTAssertEqual(weeklyX.count, 3)
        XCTAssertGreaterThan(weeklyX[2] - weeklyX[1], (weeklyX[1] - weeklyX[0]) * 20)

        // The 5-hour series misses day 2 but its other days sit exactly under the weekly points.
        let fiveHourX = view.chart.fiveHourPoints.map { geometry.x(for: $0.date) }
        XCTAssertEqual(fiveHourX, [weeklyX[0], weeklyX[2]])

        let runs = HistoryPlotGeometry.connectedRuns(view.chart.weeklyPoints)
        XCTAssertEqual(runs.map(\.count), [2, 1], "the unobserved stretch breaks the line")
    }

    func testLonePointStaysVisibleAndZeroHasNoBarHeight() {
        let view = CodexHistoryViewCache().view(.init(
            samples: [sample(daysAgo: 3, weekly: 0, fiveHour: 0)],
            mode: .dailyPeaks, showFiveHour: true, now: now, calendar: calendar
        ))
        XCTAssertEqual(HistoryPlotGeometry.connectedRuns(view.chart.weeklyPoints).map(\.count), [1])
        let geometry = HistoryPlotGeometry(domain: view.chart.domain, size: CGSize(width: 200, height: 40))
        let zero = geometry.barRect(usedPercent: 0, date: view.chart.fiveHourPoints[0].date)
        XCTAssertEqual(zero.height, 0)
        XCTAssertEqual(zero.maxY, geometry.plot.maxY)
        XCTAssertGreaterThan(geometry.barRect(usedPercent: 0.4, date: view.chart.fiveHourPoints[0].date).height, 0)
    }

    func testMonthlyStatisticsAndPlottedPointsShareOneInterval() {
        let samples = [
            sample(daysAgo: 31, weekly: 99),
            sample(daysAgo: 29, weekly: 40),
            sample(daysAgo: 1, weekly: 70)
        ]
        let view = CodexHistoryViewCache().view(.init(samples: samples, mode: .monthly, showFiveHour: false, now: now, calendar: calendar))
        XCTAssertEqual(view.chart.weeklyPoints.count, 2)
        XCTAssertEqual(view.monthly?.dayCount, 2)
        XCTAssertEqual(view.monthly?.peakPercent, 70)
        XCTAssertEqual(view.chart.weeklyPeak, 70)
        XCTAssertEqual(view.chart.domain, CodexUsageHistoryAnalytics.trailingDomain(now: now, calendar: calendar))
    }

    func testPeaksAndMonthShareTheSelectedPeriodAndTicksAreDates() {
        let cache = CodexHistoryViewCache()
        let samples = [sample(daysAgo: 2, weekly: 10)]
        let peaks = cache.view(.init(samples: samples, mode: .dailyPeaks, showFiveHour: false, now: now, calendar: calendar))
        let month = cache.view(.init(samples: samples, mode: .monthly, showFiveHour: false, now: now, calendar: calendar))
        XCTAssertEqual(peaks.chart.domain, month.chart.domain)
        let compact = peaks.chart.domain.ticks(maxCount: 3, calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))
        let detailed = peaks.chart.domain.ticks(maxCount: 6, calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))
        XCTAssertLessThanOrEqual(compact.count, 3)
        XCTAssertGreaterThan(detailed.count, compact.count)
        XCTAssertTrue(compact.allSatisfy { $0.label.contains(where: \.isNumber) })
        XCTAssertEqual(compact.last?.date, calendar.startOfDay(for: now))
    }

    func testLegendSeparatesLatestAndDailyPeak() {
        let latest = CodexUsageHistoryPoint(id: "l", date: now, usedPercent: 47, resetsAt: nil, windowDurationMinutes: nil)
        XCTAssertEqual(PopupPresentation.historySeriesLegend(latest: latest, peak: 83), "latest 47% used · daily peak 83%")
        XCTAssertEqual(PopupPresentation.historySeriesLegend(latest: latest, peak: 47), "latest 47% used")
        XCTAssertNil(PopupPresentation.historySeriesLegend(latest: nil, peak: nil))
    }

    func testLatestIsTheNewestReadingNotTheHighestOfItsDay() {
        // Both windows reset during the same day.
        let samples = [
            sample(daysAgo: 0.2, weekly: 88, fiveHour: 92, weeklyReset: now.addingTimeInterval(-3_600)),
            sample(daysAgo: 0, weekly: 3, fiveHour: 5, weeklyReset: now.addingTimeInterval(7 * 86_400 - 3_600))
        ]
        let cache = CodexHistoryViewCache()
        let chart = cache.view(.init(samples: samples, mode: .dailyPeaks, showFiveHour: true, now: now, calendar: calendar)).chart

        XCTAssertEqual(
            PopupPresentation.historySeriesLegend(latest: chart.latestFiveHour, peak: chart.fiveHourPeak),
            "latest 5% used · daily peak 92%"
        )
        XCTAssertEqual(
            PopupPresentation.historySeriesLegend(latest: chart.latestWeekly, peak: chart.weeklyPeak),
            "latest 3% used · daily peak 88%"
        )
        XCTAssertEqual(chart.latestWeekly?.date, now)

        let month = cache.view(.init(samples: samples, mode: .monthly, showFiveHour: true, now: now, calendar: calendar)).chart
        XCTAssertEqual(month.latestWeekly?.usedPercent, 3)

        let old = cache.view(.init(
            samples: [sample(daysAgo: 31, weekly: 50, fiveHour: 50)],
            mode: .dailyPeaks, showFiveHour: true, now: now, calendar: calendar
        )).chart
        XCTAssertNil(old.latestWeekly, "a reading outside the 30 days is not the latest one of this chart")
        XCTAssertNil(old.latestFiveHour)
    }

    func testCycleChartUsesActualCycleDatesAndIgnoresEndedCycles() {
        let reset = now.addingTimeInterval(3 * 86_400)
        let samples = (0..<3).map { sample(daysAgo: Double(3 - $0), weekly: Double(10 * ($0 + 1)), weeklyReset: reset) }
        let cache = CodexHistoryViewCache()
        let active = cache.view(.init(samples: samples, mode: .cycle, showFiveHour: false, expectedResetAt: reset, now: now, calendar: calendar))
        XCTAssertEqual(active.chart.domain.end, reset)
        XCTAssertEqual(active.chart.domain.start, reset.addingTimeInterval(-7 * 86_400))
        XCTAssertEqual(active.chart.weeklyPoints.count, 3)
        XCTAssertEqual(active.chart.latestWeekly?.usedPercent, 30)

        let ended = cache.view(.init(samples: samples, mode: .cycle, showFiveHour: false, expectedResetAt: reset, now: reset.addingTimeInterval(60), calendar: calendar))
        XCTAssertTrue(ended.chart.weeklyPoints.isEmpty)
        XCTAssertEqual(ended.weeklyForecast.evidence, .noCurrentCycle)
    }

    // MARK: #183 the current reading

    /// Three quiet readings of this week, then one of 100% that lies `ahead` seconds after `now`.
    private func quietWeek(ahead: TimeInterval, reset: Date, scope: String? = nil) -> [CodexUsageHistorySample] {
        [3.0, 2, 1].map { sample(daysAgo: $0 / 24, weekly: 0, fiveHour: 1, weeklyReset: reset, scope: scope) }
            + [sample(daysAgo: -ahead / 86_400, weekly: 100, fiveHour: 90, weeklyReset: reset, scope: scope)]
    }

    func testAReadingAheadOfTheClockWaitsInDashboardAndNotice() throws {
        let reset = now.addingTimeInterval(4 * 86_400)
        let emails = ["a@example.invalid", "b@example.invalid"]
        let scopes = try emails.map { email in
            try XCTUnwrap(CodexAccountScope(account: CodexAccount(authType: "chatGPT", email: email, planType: "pro"))).rawValue
        }

        for ahead in [-1.0, 0, 1, 300, 301] {
            // Only the first account has a reading of 100%.
            let samples = quietWeek(ahead: ahead, reset: reset, scope: scopes[0])
                + quietWeek(ahead: ahead, reset: reset, scope: scopes[1]).dropLast()
            for (email, scope) in zip(emails, scopes) {
                var state = CodexDashboardState()
                func check(at checkedAt: Date, isFull: Bool, _ moment: String) throws {
                    let reading = snapshot(weeklyUsed: 0, weeklyReset: reset, email: email, checkedAt: checkedAt)
                    state.applySnapshot(
                        reading,
                        historyState: CodexHistoryRepositoryState(samples: samples, forecastSamples: samples, insights: nil)
                    )
                    state.refreshInsights(now: checkedAt)
                    let insights = try XCTUnwrap(state.usageInsights)
                    let notices = CodexQuotaNotificationPlanner.plan(
                        snapshot: reading, insights: insights, preferences: .enabled, receipts: .empty, now: checkedAt
                    ).notifications.map(\.kind)
                    XCTAssertEqual(insights.weeklyPace.isUsedUp, isFull, "\(moment) \(email) \(ahead)")
                    XCTAssertEqual(insights.weeklyPace.isMeasuredZeroPressure, !isFull, "\(moment) \(email) \(ahead)")
                    XCTAssertEqual(notices, isFull ? [.weeklyForecastRisk] : [], "\(moment) \(email) \(ahead)")
                }

                try check(at: now, isFull: scope == scopes[0] && ahead <= 0, "now")
                XCTAssertEqual(state.usageHistory, samples, "a reading that waits stays stored")
                // The next check comes when the clock has caught up with every reading.
                try check(at: now.addingTimeInterval(max(ahead, 0)), isFull: scope == scopes[0], "later")
            }
        }
    }

    func testAReadingAheadOfTheClockWaitsInTheChartUntilTheClockCatchesUp() {
        let reset = now.addingTimeInterval(4 * 86_400)
        for ahead in [-1.0, 0, 1, 300, 301] {
            let cache = CodexHistoryViewCache()
            let samples = quietWeek(ahead: ahead, reset: reset)
            func view(_ samples: [CodexUsageHistorySample], scope: String, at moment: Date) -> CodexHistoryViewModel {
                cache.view(.init(
                    samples: samples, accountScope: scope, mode: .cycle, showFiveHour: true,
                    expectedResetAt: reset, hasCurrentReading: true, now: moment, calendar: calendar
                ))
            }
            let caughtUp = now.addingTimeInterval(max(ahead, 0))

            let first = view(samples, scope: "a", at: now)
            XCTAssertEqual(first.weeklyForecast.isUsedUp, ahead <= 0, "\(ahead)")
            XCTAssertEqual(first.chart.weeklyPeak, ahead <= 0 ? 100 : 0, "\(ahead)")
            XCTAssertEqual(first.chart.weeklyPoints.count, ahead <= 0 ? 4 : 3, "\(ahead)")
            XCTAssertEqual(first.chart.latestWeekly?.usedPercent, ahead <= 0 ? 100 : 0, "\(ahead)")
            // The samples stay the same and only the clock moves on.
            let later = view(samples, scope: "a", at: caughtUp)
            XCTAssertTrue(later.weeklyForecast.isUsedUp, "\(ahead)")
            XCTAssertEqual(later.chart.weeklyPoints.count, 4, "\(ahead)")
            XCTAssertEqual(later.chart.latestFiveHour?.usedPercent, 90, "\(ahead)")
            XCTAssertEqual(cache.preparationCount, 1, "\(ahead)")
            // The other account has no such reading.
            XCTAssertTrue(view(Array(samples.dropLast()), scope: "b", at: caughtUp).weeklyForecast.isMeasuredZeroPressure)
        }
    }

    func testTheChartCatchesUpWithAReadingOfOneWindowAlone() {
        let reset = now.addingTimeInterval(4 * 86_400)
        let quiet = quietWeek(ahead: 0, reset: reset).dropLast()
        let weeklyAlone = sample(daysAgo: -120 / 86_400, weekly: 60, weeklyReset: reset)
        let fiveHourAlone = sample(daysAgo: -120 / 86_400, weekly: nil, fiveHour: 70)
        func latest(_ added: CodexUsageHistorySample) -> [[Double?]] {
            let cache = CodexHistoryViewCache()
            return [0.0, 120].map { seconds in
                let chart = cache.view(.init(
                    samples: quiet + [added], mode: .dailyPeaks, showFiveHour: true,
                    expectedResetAt: reset, hasCurrentReading: true,
                    now: now.addingTimeInterval(seconds), calendar: calendar
                )).chart
                return [chart.latestWeekly?.usedPercent, chart.latestFiveHour?.usedPercent]
            }
        }

        XCTAssertEqual(latest(weeklyAlone), [[0, 1], [60, 1]])
        XCTAssertEqual(latest(fiveHourAlone), [[0, 1], [0, 70]])
    }

    func testAReadingAheadOfTheClockDoesNotHideThatTheWeekEnds() {
        let reset = now.addingTimeInterval(60)
        let next = reset.addingTimeInterval(7 * 86_400)
        let samples = [3.0, 2, 1].map { sample(daysAgo: $0, weekly: 40, weeklyReset: reset) }
            + [sample(daysAgo: -300 / 86_400, weekly: 1, weeklyReset: next)]
        let cache = CodexHistoryViewCache()
        func forecast(after seconds: TimeInterval) -> CodexUsageForecast {
            cache.view(.init(
                samples: samples, mode: .cycle, showFiveHour: false, now: now.addingTimeInterval(seconds), calendar: calendar
            )).weeklyForecast
        }

        XCTAssertEqual(forecast(after: 0).resetAt, reset)
        XCTAssertEqual(forecast(after: 60).evidence, .noCurrentCycle)
        XCTAssertEqual(forecast(after: 300).resetAt, next)
    }

    func testFiveHourTextAgreesWithTheMeters() throws {
        let weeklyReset = now.addingTimeInterval(4 * 86_400)
        for (used, expected) in [(0.4, "<1% used"), (99, "99% used"), (99.6, ">99% used"), (100, "100% used")] {
            for namesReset in [true, false] {
                let reading = snapshot(
                    weeklyUsed: 5, weeklyReset: weeklyReset, fiveHourUsed: used, namesFiveHourReset: namesReset
                )
                let insights = try XCTUnwrap(CodexUsageHistoryAnalytics.insights(snapshot: reading, samples: [], now: now))
                let meter = PopupAllowanceSummary.make(snapshot: reading, direction: .used, now: now).rows.first?.amountText
                XCTAssertEqual(insights.fiveHourPressure.message, expected)
                XCTAssertEqual(meter, expected)

                // From 99% on, with an hour left, the 5-hour window outranks the calmer week.
                guard namesReset, used >= 99 else { continue }
                let summary = CodexLocalIntelligence.popupSummary(
                    insights: insights,
                    localUsage: nil,
                    fallback: PopupPresentation.summary(snapshot: reading, insights: insights, showFiveHour: true)
                )
                XCTAssertEqual(summary?.kind, .fiveHour)
                XCTAssertEqual(summary?.supportingValue, meter)
            }
        }
    }

    func testAnEarlierResetIsNotLentToAReadingWithoutOne() throws {
        let reset = now.addingTimeInterval(4 * 86_400)
        for (used, claim) in [(0.0, "No pressure"), (100, "Used up until reset")] {
            let earlier = [3.0, 2, 1].map { sample(daysAgo: $0 / 24, weekly: used, weeklyReset: reset) }
            let withoutReset = earlier + [sample(daysAgo: 0, weekly: used, namesWeeklyReset: false)]
            let cache = CodexHistoryViewCache()
            func view(
                _ samples: [CodexUsageHistorySample], scope: String = "a", reset: Date?, checked: Bool
            ) -> CodexHistoryViewModel {
                cache.view(.init(
                    samples: samples, accountScope: scope, mode: .cycle, showFiveHour: false,
                    expectedResetAt: reset, hasCurrentReading: checked, now: now, calendar: calendar
                ))
            }
            func headline(_ model: CodexHistoryViewModel) -> String {
                PopupPresentation.historyForecast(
                    model.weeklyForecast, availability: model.availability(failure: nil), now: now
                ).headline
            }

            // The claim is right for a reading that names its reset, and before the first check of a launch.
            XCTAssertEqual(headline(view(earlier, reset: reset, checked: true)), claim)
            XCTAssertEqual(headline(view(earlier, reset: nil, checked: false)), claim)

            let unsupported = [
                view(withoutReset, reset: nil, checked: true),
                view(withoutReset, reset: nil, checked: false),
                // The check has no reset and its reading was not stored.
                view(earlier, reset: nil, checked: true),
                // The newest reading has no weekly window at all.
                view(earlier + [sample(daysAgo: 0, weekly: nil, fiveHour: 10)], reset: nil, checked: false)
            ]
            for model in unsupported {
                XCTAssertNotEqual(headline(model), claim)
                XCTAssertNil(model.weeklyForecast.projectedPercentAtReset)
                XCTAssertNil(model.weeklyForecast.likelyUseSentence(now: now))
                XCTAssertFalse(model.weeklyForecast.isMeasured)
                XCTAssertTrue(model.chart.weeklyPoints.isEmpty)
            }
            let dashboard = try XCTUnwrap(CodexUsageHistoryAnalytics.insights(
                snapshot: snapshot(weeklyUsed: used, weeklyReset: nil), samples: withoutReset, now: now
            ))
            XCTAssertNil(dashboard.weeklyPace.projectedPercentAtReset, "the card and the dashboard agree")

            // Nor does the end of an earlier week say that the reset of this reading has passed.
            let ended = [3.0, 2].map { sample(daysAgo: $0, weekly: used, weeklyReset: now.addingTimeInterval(-3_600)) }
            XCTAssertEqual(view(ended, reset: nil, checked: true).weeklyForecast.message, "Need reset data")
            XCTAssertEqual(view(ended, reset: nil, checked: false).weeklyForecast.message, "Reset passed · check again")

            // Another account with a reset of its own keeps its claim.
            XCTAssertEqual(headline(view(earlier, scope: "b", reset: reset, checked: true)), claim)
        }
    }

    // MARK: #33 preparation

    func testPreparationRunsOncePerHistoryChange() {
        let cache = CodexHistoryViewCache()
        let reset = now.addingTimeInterval(86_400)
        var samples = (1...5).map { sample(daysAgo: Double($0), weekly: Double($0 * 5), fiveHour: 5, weeklyReset: reset) }
        func inputs(
            mode: CodexHistoryViewMode = .dailyPeaks,
            scope: String? = "a",
            reset: Date? = nil,
            calendar: Calendar? = nil
        ) -> CodexHistoryViewCache.Inputs {
            .init(samples: samples, accountScope: scope, mode: mode, showFiveHour: true, expectedResetAt: reset, now: now, calendar: calendar ?? self.calendar)
        }

        let first = cache.view(inputs())
        XCTAssertEqual(cache.preparationCount, 1)
        XCTAssertEqual(cache.derivationCount, 1)

        // Repeated body evaluations with nothing changed reuse everything.
        XCTAssertEqual(cache.view(inputs()), first)
        XCTAssertEqual(cache.preparationCount, 1)
        XCTAssertEqual(cache.derivationCount, 1)

        // A different mode derives that mode only; samples are not re-sorted.
        let month = cache.view(inputs(mode: .monthly))
        XCTAssertEqual(cache.preparationCount, 1)
        XCTAssertEqual(cache.derivationCount, 2)
        XCTAssertNotEqual(month.mode, first.mode)

        // A different reset re-derives (forecast evidence changes) without re-sorting.
        let mismatched = cache.view(inputs(reset: reset.addingTimeInterval(86_400)))
        XCTAssertEqual(cache.preparationCount, 1)
        XCTAssertEqual(cache.derivationCount, 3)
        XCTAssertEqual(mismatched.weeklyForecast.evidence, .noCurrentCycle)
        XCTAssertNotEqual(mismatched.weeklyForecast, first.weeklyForecast)

        // Account, time zone and new samples invalidate the prepared observations.
        _ = cache.view(inputs(scope: "b"))
        XCTAssertEqual(cache.preparationCount, 2)
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        _ = cache.view(inputs(scope: "b", calendar: tokyo))
        XCTAssertEqual(cache.preparationCount, 3)
        var gregorianToBuddhist = Calendar(identifier: .buddhist)
        gregorianToBuddhist.timeZone = tokyo.timeZone
        _ = cache.view(inputs(scope: "b", calendar: gregorianToBuddhist))
        XCTAssertEqual(cache.preparationCount, 4)
        samples.append(sample(daysAgo: 0, weekly: 40, weeklyReset: reset))
        let appended = cache.view(inputs(scope: "b", calendar: gregorianToBuddhist))
        XCTAssertEqual(cache.preparationCount, 5)
        XCTAssertEqual(appended.sampleCount, 6)
    }

    func testPreparedObservationsAreSortedAndMatchTheUncachedForecast() {
        let reset = now.addingTimeInterval(86_400)
        let shuffled = [3, 1, 5, 2, 4].map { sample(daysAgo: Double($0) / 4, weekly: Double(60 - $0 * 5), weeklyReset: reset) }
        let prepared = CodexUsageHistoryAnalytics.prepare(samples: shuffled)
        XCTAssertEqual(prepared.weekly.map(\.date), prepared.weekly.map(\.date).sorted())
        XCTAssertEqual(
            CodexUsageHistoryAnalytics.forecast(prepared: prepared, series: .weekly),
            CodexUsageHistoryAnalytics.forecast(from: shuffled, series: .weekly)
        )
    }

    func testInsightsCountTheirEvaluations() {
        let before = CodexUsageHistoryAnalytics.diagnostics.insightEvaluationCount
        _ = CodexUsageHistoryAnalytics.insights(snapshot: snapshot(weeklyUsed: 1, weeklyReset: now.addingTimeInterval(3_600)), samples: [], now: now)
        XCTAssertEqual(CodexUsageHistoryAnalytics.diagnostics.insightEvaluationCount, before + 1)
    }
}
