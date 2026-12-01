import XCTest
import CodexMeterCore
@testable import Codexex

final class CodexiOSPresentationTests: XCTestCase {
    func testHiddenFiveHourAlwaysUsesWeeklyHeadline() throws {
        let limit = makeLimit(fiveHourUsed: 96, weeklyUsed: 28)

        let headline = try XCTUnwrap(
            CodexiOSQuotaPresentation.headline(for: limit, showFiveHour: false)
        )

        XCTAssertEqual(headline.title, "Weekly")
        XCTAssertEqual(headline.window.usedPercent, 28)
    }

    func testVisibleFiveHourCanDriveHeadline() throws {
        let limit = makeLimit(fiveHourUsed: 96, weeklyUsed: 28)

        let headline = try XCTUnwrap(
            CodexiOSQuotaPresentation.headline(for: limit, showFiveHour: true)
        )

        XCTAssertEqual(headline.title, "5H")
        XCTAssertEqual(headline.window.usedPercent, 96)
    }

    func testHeadlinePercentageIsNotRepeatedInMatchingRow() throws {
        let limit = makeLimit(fiveHourUsed: 96, weeklyUsed: 28)
        let headline = try XCTUnwrap(
            CodexiOSQuotaPresentation.headline(for: limit, showFiveHour: true)
        )
        let fiveHour = try XCTUnwrap(CodexiOSQuotaPresentation.fiveHourWindow(for: limit))
        let weekly = try XCTUnwrap(CodexiOSQuotaPresentation.weeklyWindow(for: limit))

        XCTAssertFalse(
            CodexiOSQuotaPresentation.shouldShowRowPercentage(for: fiveHour, headline: headline)
        )
        XCTAssertTrue(
            CodexiOSQuotaPresentation.shouldShowRowPercentage(for: weekly, headline: headline)
        )
    }

    func testMissingWeeklyDoesNotLeakHiddenFiveHour() {
        let limit = CodexLimit(
            id: "codex",
            rawLimitName: "Codex",
            bucket: .codex,
            primary: CodexQuotaWindow(
                usedPercent: 80,
                windowDurationMinutes: 300,
                resetsAt: nil
            ),
            secondary: nil
        )

        XCTAssertNil(CodexiOSQuotaPresentation.weeklyWindow(for: limit))
        XCTAssertNil(CodexiOSQuotaPresentation.headline(for: limit, showFiveHour: false))
        XCTAssertEqual(
            CodexiOSQuotaPresentation.headline(for: limit, showFiveHour: true)?.title,
            "5H"
        )
    }

    func testAllowanceSummaryKeepsPeriodAmountAndResetInOrder() {
        XCTAssertEqual(
            CodexiOSResetDashboardView.periodSummary(
                name: "5-hour", percentage: "4% left", reset: "Reset time unavailable"
            ),
            "5-hour allowance, 4% left, Reset time unavailable"
        )
        XCTAssertEqual(
            CodexiOSResetDashboardView.periodSummary(
                name: "Weekly", percentage: "28% used", reset: "Resets Friday at 10:00 · in 2 days"
            ),
            "Weekly allowance, 28% used, Resets Friday at 10:00 · in 2 days"
        )
    }

    func testAllowancePercentageRespectsUsedPreferenceForEachWindow() throws {
        let limit = makeLimit(fiveHourUsed: 96, weeklyUsed: 28)
        let fiveHour = try XCTUnwrap(CodexiOSQuotaPresentation.fiveHourWindow(for: limit))
        let weekly = try XCTUnwrap(CodexiOSQuotaPresentation.weeklyWindow(for: limit))
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: fiveHour, showUsed: false), "4% left")
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: weekly, showUsed: false), "72% left")
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: fiveHour, showUsed: true), "96% used")
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: weekly, showUsed: true), "28% used")
    }

    func testUnknownResetHasExplicitText() {
        XCTAssertEqual(
            CodexiOSResetDashboardView.resetText(for: nil, now: Date()),
            "Reset time unavailable"
        )
    }

    private func makeLimit(fiveHourUsed: Double, weeklyUsed: Double) -> CodexLimit {
        CodexLimit(
            id: "codex",
            rawLimitName: "Codex",
            bucket: .codex,
            primary: CodexQuotaWindow(
                usedPercent: fiveHourUsed,
                windowDurationMinutes: 300,
                resetsAt: nil
            ),
            secondary: CodexQuotaWindow(
                usedPercent: weeklyUsed,
                windowDurationMinutes: 10_080,
                resetsAt: nil
            )
        )
    }
}
