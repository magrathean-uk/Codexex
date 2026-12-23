import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

final class CodexLocalIntelligenceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testSummaryShowsLikelyRangeForSafeForecast() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: nil
        )

        XCTAssertEqual(summary?.severity, .safe)
        XCTAssertEqual(summary?.title, "Safe")
        XCTAssertEqual(summary?.message, "Likely 42-58% by reset.")
        XCTAssertEqual(summary?.supportingValue, "42-58%")
    }

    func testSummaryDoesNotPromoteZeroProjectionAsLikelyByReset() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .safe, lower: 0, upper: 0, current: 0),
            localUsage: nil
        )

        XCTAssertEqual(summary?.severity, .safe)
        XCTAssertEqual(summary?.title, "Safe")
        XCTAssertEqual(summary?.message, "No weekly pressure yet.")
        XCTAssertEqual(summary?.supportingValue, "Low")
    }

    func testBurnSignalRaisesSafeForecastToWatch() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: makeLocalUsage(signal: .heavySession)
        )

        XCTAssertEqual(summary?.severity, .watch)
        XCTAssertEqual(summary?.title, "Watch")
        XCTAssertEqual(summary?.message, "Likely 42-58% by reset. Heavy session detected.")
        XCTAssertEqual(summary?.supportingDetail, "Codexex used 160K tokens.")
    }

    func testPopupHeaderDoesNotClipLongLocalDetailIntoSummaryLine() {
        let summary = CodexLocalIntelligence.popupSummary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: makeLocalUsage(signal: .heavySession),
            fallback: nil
        )

        XCTAssertEqual(summary?.popupHeaderText.primary, "Likely 42-58% by reset.")
        XCTAssertEqual(summary?.popupHeaderText.secondary, "Heavy session detected.")
        XCTAssertFalse(summary?.popupHeaderText.secondary.contains("AI") ?? true)
        XCTAssertFalse(summary?.popupHeaderText.secondary.contains("tokens") ?? true)
        XCTAssertFalse(summary?.popupHeaderText.secondary.contains("...") ?? true)
    }

    func testDangerForecastKeepsDangerTitle() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .danger, lower: 92, upper: 108),
            localUsage: makeLocalUsage(signal: .toolLoop)
        )

        XCTAssertEqual(summary?.severity, .risk)
        XCTAssertEqual(summary?.title, "Danger")
        XCTAssertEqual(summary?.message, "Likely 92-108% by reset. Tool loop detected.")
    }

    func testCautionForecastWithoutCurrentCycleEvidenceDoesNotRaiseWatch() {
        let insights = makeInsights(tone: .caution, lower: 60, upper: 90, evidence: .noCurrentCycle)
        let summary = CodexLocalIntelligence.summary(insights: insights, localUsage: nil)

        XCTAssertEqual(summary?.severity, .tooEarly)
        XCTAssertNotEqual(summary?.title, "Watch")
    }

    func testLocalSignalCannotRaiseSeverityWithoutMeasuredPressure() {
        let unmeasured = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .caution, lower: 60, upper: 90, evidence: .noCurrentCycle),
            localUsage: makeLocalUsage(signal: .heavySession)
        )
        XCTAssertEqual(unmeasured?.severity, .tooEarly)

        let localOnly = CodexLocalIntelligence.summary(insights: nil, localUsage: makeLocalUsage(signal: .heavySession))
        XCTAssertEqual(localOnly?.severity, .tooEarly)
    }

    func testMeasuredFiveHourPressureOutranksCalmerLocalSummary() {
        let fallback = PopupSummaryPresentation(
            severity: .risk, title: "Risk", message: "Short-term pressure is unusually high.",
            supportingLabel: "5-hour pressure", supportingValue: "95% used", supportingDetail: nil
        )
        let summary = CodexLocalIntelligence.popupSummary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: nil,
            fallback: fallback
        )
        XCTAssertEqual(summary?.severity, .risk)
    }

    private func makeInsights(
        tone: CodexUsageForecast.Tone,
        lower: Double,
        upper: Double,
        current: Double = 40,
        evidence: CodexForecastEvidence = .currentCycle
    ) -> CodexUsageInsights {
        CodexUsageInsights(
            weeklyPace: CodexUsageForecast(
                message: "Projected \(Int(upper.rounded()))% by reset",
                tone: tone,
                confidence: .stable,
                currentPercent: current,
                projectedPercentAtReset: upper,
                paceVariancePercent: nil,
                sampleCount: 6,
                resetAt: now.addingTimeInterval(2 * 24 * 60 * 60),
                detail: "6 samples",
                likelyLowerPercent: lower,
                likelyUpperPercent: upper,
                evidence: evidence
            ),
            fiveHourPressure: CodexUsageInsightRow(
                title: "5-hour pressure",
                message: "24% used",
                detail: "resets in 2h",
                tone: .safe
            ),
            recentPeaks: CodexUsageInsightRow(
                title: "Recent peaks",
                message: "5H 24% · W 40%",
                detail: "Last 24h / 7d",
                tone: .safe
            )
        )
    }

    private func makeLocalUsage(signal: CodexLocalWasteSignalKind) -> CodexLocalUsageSummary {
        let tokens = CodexLocalTokenUsage(
            inputTokens: 150_000,
            cachedInputTokens: 90_000,
            outputTokens: 8_000,
            reasoningOutputTokens: 2_000,
            totalTokens: 160_000
        )
        let period = CodexLocalUsagePeriodSummary(entryCount: 1, tokens: tokens)
        let wasteSignal = CodexLocalWasteSignal(
            id: signal.rawValue,
            kind: signal,
            title: signal == .toolLoop ? "Tool loop" : "Heavy session",
            detail: signal == .toolLoop ? "12 shell/tool completions in one session." : "Codexex used 160K tokens."
        )
        return CodexLocalUsageSummary(
            capturedAt: now,
            dataPath: "/Users/me/.codex/sessions",
            total: period,
            today: period,
            week: period,
            sessions: [],
            projects: [],
            modelSummaries: [],
            fiveHourBlocks: [],
            wasteSignals: [wasteSignal],
            configReport: CodexLocalConfigReport(severity: .ok, issues: []),
            latestProjectName: "Codexex",
            latestModel: "gpt-5.1-codex-max",
            contextWindowPercent: nil
        )
    }
}

final class CodexForecastAndAllowanceToneTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let week: TimeInterval = 7 * 24 * 60 * 60

    func testSteadyWeeklyUseIsStableEvenWithReadingsFromTheFirstHours() {
        let forecast = CodexUsageHistoryAnalytics.forecast(
            from: steadyCycle(weeklyPace: 70, throughElapsed: 0.5),
            series: .weekly
        )

        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 70, accuracy: 0.01)
        XCTAssertEqual(forecast.likelyLowerPercent ?? -1, 62, accuracy: 0.01)
        XCTAssertEqual(forecast.likelyUpperPercent ?? -1, 78, accuracy: 0.01)
    }

    func testSteadyUseThatRunsOutIsNotVolatile() {
        let forecast = CodexUsageHistoryAnalytics.forecast(
            from: steadyCycle(weeklyPace: 140, throughElapsed: 0.95),
            series: .weekly
        )

        XCTAssertEqual(forecast.currentPercent, 100)
        XCTAssertEqual(forecast.confidence, .stable)
    }

    func testPastWeeksSeenOnlyAtTheirStartDoNotLowerTheEarlyEstimate() {
        let samples = priorWeek(1, elapsed: 0.05, used: 4)
            + priorWeek(2, elapsed: 0.95, used: 70)
            + priorWeek(3, elapsed: 0.1, used: 6)
            + priorWeek(4, elapsed: 0.95, used: 74)
            + currentWeekStart()
        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .estimatedFromHistory)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 72, accuracy: 0.001)
        XCTAssertEqual(forecast.detail, "From 2 prior cycles")
    }

    func testPastWeeksSeenOnlyAtTheirStartGiveNoEstimateUnlessUsedUp() {
        let startsOnly = priorWeek(1, elapsed: 0.05, used: 4) + priorWeek(2, elapsed: 0.1, used: 6)
        let unsupported = CodexUsageHistoryAnalytics.forecast(from: startsOnly + currentWeekStart(), series: .weekly)
        XCTAssertNil(unsupported.projectedPercentAtReset)

        let usedUp = priorWeek(1, elapsed: 0.2, used: 100) + priorWeek(2, elapsed: 0.2, used: 100)
        let settled = CodexUsageHistoryAnalytics.forecast(from: usedUp + currentWeekStart(), series: .weekly)
        XCTAssertEqual(settled.projectedPercentAtReset ?? -1, 100, accuracy: 0.001)
    }

    @MainActor
    func testOnlyAUsedUpAllowanceLeavesTheAvailableTone() throws {
        for direction in CodexQuotaDisplayDirection.allCases {
            XCTAssertEqual(try allowanceTone(usedPercent: 100, direction: direction), .exhausted)
            XCTAssertEqual(try allowanceTone(usedPercent: 99.6, direction: direction), .allowance)
            XCTAssertEqual(try allowanceTone(usedPercent: 0, direction: direction), .allowance)
            XCTAssertEqual(try allowanceTone(usedPercent: .nan, direction: direction), .allowance)
        }
    }

    /// Readings every 4% of the week, from its first hours, at one constant pace capped at 100%.
    private func steadyCycle(weeklyPace: Double, throughElapsed: Double) -> [CodexUsageHistorySample] {
        let resetAt = now.addingTimeInterval(week)
        return stride(from: 0.02, through: throughElapsed, by: 0.04).map { elapsed in
            sample(resetAt: resetAt, elapsed: elapsed, used: min(100, weeklyPace * elapsed))
        }
    }

    /// Two readings in the first hours of the week that starts at `now`.
    private func currentWeekStart() -> [CodexUsageHistorySample] {
        let resetAt = now.addingTimeInterval(week)
        return [
            sample(resetAt: resetAt, elapsed: 0.03, used: 2),
            sample(resetAt: resetAt, elapsed: 0.04, used: 3),
        ]
    }

    private func priorWeek(_ weeksAgo: Int, elapsed: Double, used: Double) -> [CodexUsageHistorySample] {
        let resetAt = now.addingTimeInterval(week * Double(1 - weeksAgo))
        return [sample(resetAt: resetAt, elapsed: elapsed, used: used)]
    }

    private func sample(resetAt: Date, elapsed: Double, used: Double) -> CodexUsageHistorySample {
        CodexUsageHistorySample(
            capturedAt: resetAt.addingTimeInterval(-week * (1 - elapsed)),
            fiveHour: nil,
            weekly: CodexUsageHistoryWindow(usedPercent: used, windowDurationMinutes: 10_080, resetsAt: resetAt)
        )
    }

    @MainActor
    private func allowanceTone(
        usedPercent: Double,
        direction: CodexQuotaDisplayDirection
    ) throws -> CodexMeterDesign.Tone {
        let window = CodexQuotaWindow(
            usedPercent: usedPercent,
            windowDurationMinutes: 10_080,
            resetsAt: now.addingTimeInterval(3_600)
        )
        let snapshot = CodexSnapshot(
            capturedAt: now,
            executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: "PRO"),
            limits: [CodexLimit(id: "codex", rawLimitName: nil, bucket: .codex, primary: nil, secondary: window)]
        )
        let summary = PopupAllowanceSummary.make(snapshot: snapshot, direction: direction, now: now)
        return PopupResetDashboardView.tone(for: try XCTUnwrap(summary.rows.first), direction: direction)
    }
}
