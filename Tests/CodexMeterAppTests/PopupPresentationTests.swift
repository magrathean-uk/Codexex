import Foundation
import AppKit
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

final class PopupPresentationTests: XCTestCase {
    func testAllowanceSummaryShowsZeroUnlimitedAndOrdinaryCredits() {
        let cases = [
            (CodexCredits(hasCredits: true, unlimited: false, balance: "0"), "0.00"),
            (CodexCredits(hasCredits: true, unlimited: true, balance: nil), "Unlimited"),
            (CodexCredits(hasCredits: true, unlimited: false, balance: "12.50"), "12.50")
        ]
        for (credits, text) in cases {
            let snapshot = makeSnapshot(credits: credits)
            let summary = PopupAllowanceSummary.make(
                snapshot: snapshot, direction: .used, now: snapshot.capturedAt)

            XCTAssertEqual(summary.credits?.displayText, text)
        }
    }

    func testSummaryUsesTooEarlySeverityForLearningForecast() {
        let summary = PopupPresentation.summary(
            snapshot: makeSnapshot(),
            insights: CodexUsageInsights(
                weeklyPace: CodexUsageForecast(
                    message: "Learning this cycle",
                    tone: .caution,
                    confidence: .learning,
                    currentPercent: 10,
                    projectedPercentAtReset: nil,
                    paceVariancePercent: nil,
                    sampleCount: 2,
                    resetAt: Date(timeIntervalSince1970: 1_800_000_000),
                    detail: "Need 1 more samples"
                ),
                fiveHourPressure: CodexUsageInsightRow(
                    title: "5-hour pressure",
                    message: "18% used",
                    detail: "resets in 4h",
                    tone: .safe
                ),
                recentPeaks: CodexUsageInsightRow(
                    title: "Recent peaks",
                    message: "5H 18% · W 22%",
                    detail: "Last 24h / 7d",
                    tone: .safe
                )
            ),
            showFiveHour: true
        )

        XCTAssertEqual(summary?.severity, .tooEarly)
        XCTAssertEqual(summary?.title, "Too early")
    }

    func testSummaryEscalatesToFiveHourPressureWhenWeeklyLooksSafe() {
        let summary = PopupPresentation.summary(
            snapshot: makeSnapshot(),
            insights: CodexUsageInsights(
                weeklyPace: CodexUsageForecast(
                    message: "Projected 62% by reset",
                    tone: .safe,
                    confidence: .stable,
                    currentPercent: 41,
                    projectedPercentAtReset: 62,
                    paceVariancePercent: -4,
                    sampleCount: 6,
                    resetAt: Date(timeIntervalSince1970: 1_800_000_000),
                    detail: "4% under pace · 6 samples"
                ),
                fiveHourPressure: CodexUsageInsightRow(
                    title: "5-hour pressure",
                    message: "88% used",
                    detail: "resets in 2h",
                    tone: .danger
                ),
                recentPeaks: CodexUsageInsightRow(
                    title: "Recent peaks",
                    message: "5H 88% · W 63%",
                    detail: "Last 24h / 7d",
                    tone: .danger
                )
            ),
            showFiveHour: true
        )

        XCTAssertEqual(summary?.severity, .risk)
        XCTAssertEqual(summary?.supportingLabel, "5-hour pressure")
    }

    func testSummaryIgnoresFiveHourPressureWhenHidden() {
        let summary = PopupPresentation.summary(
            snapshot: makeSnapshot(),
            insights: makeFiveHourPressureInsights(),
            showFiveHour: false
        )

        XCTAssertEqual(summary?.severity, .safe)
        XCTAssertEqual(summary?.message, "You are on track for this cycle.")
        XCTAssertEqual(summary?.supportingLabel, "Weekly forecast")
    }

    func testSummaryRestoresFiveHourPressureWhenEnabled() {
        let summary = PopupPresentation.summary(
            snapshot: makeSnapshot(),
            insights: makeFiveHourPressureInsights(),
            showFiveHour: true
        )

        XCTAssertEqual(summary?.severity, .risk)
        XCTAssertEqual(summary?.message, "Short-term pressure is unusually high.")
        XCTAssertEqual(summary?.supportingLabel, "5-hour pressure")
    }

    func testSummaryUsesCompactForecastInsteadOfRepeatingCurrentUsage() {
        let summary = PopupPresentation.summary(
            snapshot: makeSnapshot(),
            insights: CodexUsageInsights(
                weeklyPace: CodexUsageForecast(
                    message: "Projected 89% by reset",
                    tone: .caution,
                    confidence: .volatile,
                    currentPercent: 70,
                    projectedPercentAtReset: 89,
                    paceVariancePercent: -4,
                    sampleCount: 1_281,
                    resetAt: Date(timeIntervalSince1970: 1_800_000_000),
                    detail: "4% under pace · 1281 samples",
                    likelyLowerPercent: 71,
                    likelyUpperPercent: 107
                ),
                fiveHourPressure: CodexUsageInsightRow(
                    title: "5-hour pressure",
                    message: "13% used",
                    detail: "resets in 2h",
                    tone: .safe
                ),
                recentPeaks: CodexUsageInsightRow(
                    title: "Recent peaks",
                    message: "5H 13% · W 70%",
                    detail: "Last 24h / 7d",
                    tone: .safe
                )
            ),
            showFiveHour: true
        )

        XCTAssertEqual(summary?.supportingLabel, "Weekly forecast")
        XCTAssertEqual(summary?.supportingValue, "Volatile")
        XCTAssertEqual(summary?.supportingDetail, "89% projected by reset · likely 71-107%")
    }

    func testHistorySeriesHideAndRestoreFiveHour() {
        let hidden = PopupPresentation.visibleHistorySeries(showFiveHour: false).map(historySeriesName)
        let shown = PopupPresentation.visibleHistorySeries(showFiveHour: true).map(historySeriesName)

        XCTAssertEqual(hidden, ["Weekly"])
        XCTAssertEqual(shown, ["5H", "Weekly"])
    }

    func testHistoryGraphAccessibilityValueSummarizesVisibleSeriesData() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let chart = CodexHistoryChart(
            domain: CodexUsageHistoryAnalytics.trailingDomain(now: now, calendar: calendar),
            fiveHourPoints: [
                makeHistoryPoint(id: "5h-old", date: now.addingTimeInterval(-86_400), usedPercent: 44),
                makeHistoryPoint(id: "5h-peak", date: now, usedPercent: 72)
            ],
            weeklyPoints: [
                makeHistoryPoint(id: "w-old", date: now.addingTimeInterval(-86_400), usedPercent: 38),
                makeHistoryPoint(id: "w-peak", date: now, usedPercent: 83)
            ],
            latestFiveHour: makeHistoryPoint(id: "5h-latest", date: now, usedPercent: 61),
            latestWeekly: makeHistoryPoint(id: "w-latest", date: now, usedPercent: 47)
        )

        // The period covers all 30 days, not only the days that fit on the drawn axis.
        XCTAssertEqual(
            PopupUsageHistoryAccessibility.graphAccessibilityValue(
                chart: chart,
                calendar: calendar,
                locale: Locale(identifier: "en_GB")
            ),
            "17 Dec to 15 Jan. 5-hour latest 61 percent, peak 72 percent. Weekly latest 47 percent, peak 83 percent."
        )
    }

    func testHistoryGraphSpeechKeepsTheLimitsOfTheLegend() {
        let now = Date(timeIntervalSince1970: 1_768_478_400) // 2026-01-15 12:00 UTC
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func speech(latest: Double?, peak: Double) -> String {
            let chart = CodexHistoryChart(
                domain: CodexUsageHistoryAnalytics.trailingDomain(now: now, calendar: calendar),
                fiveHourPoints: [],
                weeklyPoints: [makeHistoryPoint(id: "peak", date: now.addingTimeInterval(-86_400), usedPercent: peak)],
                latestFiveHour: nil,
                latestWeekly: latest.map { makeHistoryPoint(id: "latest", date: now, usedPercent: $0) }
            )
            return PopupUsageHistoryAccessibility.graphAccessibilityValue(
                chart: chart, calendar: calendar, locale: Locale(identifier: "en_GB"))
        }

        for (latest, peak, expected) in [
            (0, 0, "Weekly latest 0 percent, peak 0 percent"),
            (0.4, 99.6, "Weekly latest less than 1 percent, peak more than 99 percent"),
            (12, 100, "Weekly latest 12 percent, peak 100 percent"),
        ] as [(Double, Double, String)] {
            XCTAssertEqual(speech(latest: latest, peak: peak), "17 Dec to 15 Jan. \(expected).")
        }
        XCTAssertEqual(speech(latest: nil, peak: 40), "17 Dec to 15 Jan. No usage data.")
    }

    private func makeSnapshot(credits: CodexCredits? = nil) -> CodexSnapshot {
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
                        usedPercent: 12,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(4 * 60 * 60)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: 41,
                        windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(24 * 60 * 60)
                    ),
                    credits: credits
                )
            ]
        )
    }

    private func makeFiveHourPressureInsights() -> CodexUsageInsights {
        CodexUsageInsights(
            weeklyPace: CodexUsageForecast(
                message: "Projected 62% by reset",
                tone: .safe,
                confidence: .stable,
                currentPercent: 41,
                projectedPercentAtReset: 62,
                paceVariancePercent: -4,
                sampleCount: 6,
                resetAt: Date(timeIntervalSince1970: 1_800_000_000),
                detail: "4% under pace · 6 samples"
            ),
            fiveHourPressure: CodexUsageInsightRow(
                title: "5-hour pressure",
                message: "88% used",
                detail: "resets in 2h",
                tone: .danger
            ),
            recentPeaks: CodexUsageInsightRow(
                title: "Recent peaks",
                message: "5H 88% · W 63%",
                detail: "Last 24h / 7d",
                tone: .danger
            )
        )
    }

    private func historySeriesName(_ series: CodexUsageHistorySeries) -> String {
        switch series {
        case .fiveHour: "5H"
        case .weekly: "Weekly"
        }
    }

    private func makeHistoryPoint(id: String, date: Date, usedPercent: Double) -> CodexUsageHistoryPoint {
        CodexUsageHistoryPoint(
            id: id,
            date: date,
            usedPercent: usedPercent,
            resetsAt: nil,
            windowDurationMinutes: nil
        )
    }
}
