import XCTest
import CodexMeterCore
@testable import Codexex

final class CodexiOSBackgroundRefreshTests: XCTestCase {
    func testEarliestBackgroundRefreshHonorsSystemFriendlyMinimum() {
        let now = Date(timeIntervalSince1970: 1_000)

        XCTAssertEqual(
            CodexiOSBackgroundRefreshPolicy.earliestBeginDate(now: now, cadence: 300),
            now.addingTimeInterval(15 * 60)
        )
    }

    func testEarliestBackgroundRefreshPreservesLongerCadence() {
        let now = Date(timeIntervalSince1970: 1_000)

        XCTAssertEqual(
            CodexiOSBackgroundRefreshPolicy.earliestBeginDate(now: now, cadence: 3_600),
            now.addingTimeInterval(3_600)
        )
    }

    func testFrequentWakesDoNotPostponeAPendingBackgroundCheck() {
        let requested = Date(timeIntervalSince1970: 10_000)

        for pending in [requested.addingTimeInterval(-3_600), requested, nil] {
            XCTAssertTrue(CodexiOSBackgroundRefreshPolicy.keepsPending(earliestBeginDate: pending, insteadOf: requested))
        }
        XCTAssertFalse(CodexiOSBackgroundRefreshPolicy.keepsPending(
            earliestBeginDate: requested.addingTimeInterval(1), insteadOf: requested
        ))
    }

    func testLiveActivityStaysFreshPastEarliestBackgroundRefresh() {
        let now = Date(timeIntervalSince1970: 1_000)
        let cadence: TimeInterval = 300

        XCTAssertGreaterThan(
            CodexLiveActivityPresentation.staleDate(capturedAt: now, cadence: cadence),
            CodexiOSBackgroundRefreshPolicy.earliestBeginDate(now: now, cadence: cadence)
        )
    }

    func testFailedCheckKeepsTheLiveActivityReadingAndMarksItOld() throws {
        let readAt = Date(timeIntervalSince1970: 1_800_000_000)
        let reading = CodexLiveActivityAttributes.ContentState(
            weeklyPercentLeft: 75,
            weeklyUsedFraction: 0.25,
            weeklyResetAt: readAt.addingTimeInterval(86_400),
            fiveHourPercentLeft: nil,
            fiveHourResetAt: nil,
            isStale: false,
            lastUpdatedAt: readAt
        )

        let failed = reading.redrawn(
            showsUsedQuota: false, discreet: false, failedCheckStartedAt: readAt.addingTimeInterval(60)
        )
        XCTAssertTrue(failed.isStale)
        XCTAssertEqual(failed.weeklyUsedFraction, reading.weeklyUsedFraction)
        XCTAssertEqual(failed.weeklyResetAt, reading.weeklyResetAt)
        XCTAssertEqual(failed.lastUpdatedAt, readAt)

        let display = CodexLiveActivityDisplay(
            state: failed, isStale: failed.isStale, now: readAt.addingTimeInterval(120)
        )
        XCTAssertEqual(display.rows.first?.amountText, "75%")
        let checkedText = try XCTUnwrap(display.checkedText)
        XCTAssertEqual(display.staleText, "Update needed · \(checkedText)")

        // A settings change must not make the old reading look live again.
        XCTAssertTrue(failed.redrawn(showsUsedQuota: true, discreet: true).isStale)
        // A failure that began before the reading says nothing about it.
        XCTAssertFalse(reading.redrawn(
            showsUsedQuota: false, discreet: false, failedCheckStartedAt: readAt.addingTimeInterval(-60)
        ).isStale)
    }
}
