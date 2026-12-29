import Foundation
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

final class CodexSummarySnoozeTests: XCTestCase {
    func testSnoozeMatchesSameAlertBeforeExpiryEvenWhenNumbersChange() {
        let summary = makeSummary(projected: "91% by reset")
        let laterSummary = makeSummary(projected: "96% by reset")
        let fingerprint = CodexSummarySnooze.fingerprint(for: summary)
        let expiresAt = Date(timeIntervalSince1970: 1_800_000_000)
        let now = expiresAt.addingTimeInterval(-60)

        XCTAssertTrue(CodexSummarySnooze.isSnoozed(
            summary: summary,
            storedFingerprint: fingerprint,
            expiresAt: expiresAt,
            now: now
        ))
        XCTAssertTrue(CodexSummarySnooze.isSnoozed(
            summary: laterSummary,
            storedFingerprint: fingerprint,
            expiresAt: expiresAt,
            now: now
        ))
    }

    func testSnoozeExpiresAtReset() {
        let summary = makeSummary(projected: "91% by reset")
        let fingerprint = CodexSummarySnooze.fingerprint(for: summary)
        let expiresAt = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertFalse(CodexSummarySnooze.isSnoozed(
            summary: summary,
            storedFingerprint: fingerprint,
            expiresAt: expiresAt,
            now: expiresAt
        ))
    }

    func testExpiryUsesTwentyFourHours() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fiveHourReset = now.addingTimeInterval(90 * 60)
        let weeklyReset = now.addingTimeInterval(3 * 24 * 60 * 60)
        let expiry = CodexSummarySnooze.expiryDate(now: now)
        XCTAssertEqual(expiry, now.addingTimeInterval(24 * 60 * 60))

        let summary = makeSummary(projected: "91% by reset")
        let fingerprint = CodexSummarySnooze.fingerprint(for: summary)
        for date in [fiveHourReset, expiry.addingTimeInterval(-1), expiry, weeklyReset] {
            XCTAssertEqual(CodexSummarySnooze.isSnoozed(
                summary: summary, storedFingerprint: fingerprint, expiresAt: expiry, now: date
            ), date < expiry)
        }
    }

    private func makeSummary(projected: String) -> PopupSummaryPresentation {
        PopupSummaryPresentation(
            severity: .watch,
            title: "Watch",
            message: "Usage is rising faster than planned.",
            supportingLabel: "Current weekly",
            supportingValue: "48% used",
            supportingDetail: projected
        )
    }
}
