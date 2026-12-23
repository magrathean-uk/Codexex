import Foundation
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

    func testWeeklyOnlyMenuBarUsesTheOpenAILogoSlot() {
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
        XCTAssertTrue(StatusBarLabel.usesOpenAILogo(showFiveHour: false, showWeekly: true))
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

    func testWeeklyOnlyPaceMenuBarUsesTheOpenAILogoSlot() {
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
        let image = StatusBarLabel.menuBarImage(
            isRefreshing: false,
            hasError: false,
            isStale: false,
            severity: .safe
        )

        XCTAssertEqual(image.size, StatusBarLabel.imageSlotSize)
        XCTAssertFalse(image.isTemplate)
    }

    func testImageNeverEmptyAndKeepsTheSlotWithoutSeverityOrArtwork() {
        for (refreshing, error, stale) in [(true, false, false), (false, true, false), (false, false, true)] {
            let image = StatusBarLabel.menuBarImage(
                isRefreshing: refreshing,
                hasError: error,
                isStale: stale,
                severity: .risk,
                logo: nil
            )
            XCTAssertTrue(image.isTemplate, "state \(refreshing) \(error) \(stale) falls back to a template symbol")
            XCTAssertGreaterThan(image.size.width, 0)
        }
    }

    func testMissingArtworkWithoutSeverityStillGivesATemplateSymbol() {
        let image = StatusBarLabel.menuBarImage(isRefreshing: false, hasError: false, isStale: false, severity: nil, logo: nil)
        XCTAssertTrue(image.isTemplate)
        XCTAssertGreaterThan(image.size.width, 0)
    }

    func testStatusStatesKeepTheLogoInsteadOfReplacingIt() {
        let logo = NSImage(size: StatusBarLabel.imageSlotSize)
        let image = StatusBarLabel.menuBarImage(
            isRefreshing: true,
            hasError: true,
            isStale: true,
            severity: .safe,
            logo: logo
        )
        XCTAssertTrue(image === logo)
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
