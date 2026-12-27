import XCTest
@testable import CodexMeterCore

final class CodexQuotaPeriodAndFormatterTests: XCTestCase {
    private func window(_ used: Double, _ minutes: Int?) -> CodexQuotaWindow {
        CodexQuotaWindow(usedPercent: used, windowDurationMinutes: minutes, resetsAt: Date(timeIntervalSince1970: 2_000_000_000))
    }

    private func limit(
        primary: CodexQuotaWindow?,
        secondary: CodexQuotaWindow?,
        credits: CodexCredits? = nil,
        fallback: CodexUntaggedQuotaWindowFallback? = nil
    ) -> CodexLimit {
        CodexLimit(id: "codex", rawLimitName: nil, bucket: .codex, primary: primary, secondary: secondary,
                   credits: credits, untaggedWindowFallback: fallback)
    }

    private func snapshot(_ limit: CodexLimit) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: Date(timeIntervalSince1970: 1_999_999_000),
            executablePath: "synthetic",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil),
            limits: [limit]
        )
    }

    /// Five-hour amount first, then weekly.
    private func amounts(_ state: CodexLiveActivityAttributes.ContentState) -> [String] {
        CodexLiveActivityDisplay(state: state, isStale: false, now: Date(timeIntervalSince1970: 1_999_999_000))
            .rows.compactMap(\.amountWithDirection)
    }

    // MARK: Periods

    func testTaggedPrimaryOnlyAndSecondaryOnly() {
        let a = limit(primary: window(10, 300), secondary: nil).resolvedPeriods
        XCTAssertEqual(a.fiveHour?.usedPercent, 10)
        XCTAssertNil(a.weekly); XCTAssertNil(a.unknown)
        let b = limit(primary: nil, secondary: window(20, 10_080)).resolvedPeriods
        XCTAssertEqual(b.weekly?.usedPercent, 20)
        XCTAssertNil(b.fiveHour); XCTAssertNil(b.unknown)
    }

    func testReversedTaggedPairAgreesWithTags() {
        let periods = limit(primary: window(40, 10_080), secondary: window(5, 300)).resolvedPeriods
        XCTAssertEqual(periods.weekly?.usedPercent, 40)
        XCTAssertEqual(periods.fiveHour?.usedPercent, 5)
        XCTAssertEqual(periods.entries.count, 2)
    }

    func testRejectedPartnerLeavesAmbiguousReadingUnknown() {
        let periods = limit(primary: window(0, nil), secondary: nil, fallback: .disabled).resolvedPeriods
        XCTAssertNil(periods.fiveHour)
        XCTAssertNil(periods.weekly)
        XCTAssertEqual(periods.unknown?.usedPercent, 0)
    }

    func testAmbiguousReadingNeverYieldsTwoCycles() {
        for l in [limit(primary: window(23, nil), secondary: nil),
                  limit(primary: nil, secondary: window(23, nil)),
                  limit(primary: window(23, nil), secondary: window(30, 300))] {
            let entries = l.resolvedPeriods.entries
            XCTAssertEqual(entries.filter { $0.window.usedPercent == 23 }.count, 1)
            XCTAssertEqual(entries.filter { $0.window.usedPercent == 23 }.first?.period, .unknown)
        }
    }

    func testPairedUntaggedKeepsPositionalEvidence() {
        let periods = limit(primary: window(1, nil), secondary: window(2, nil)).resolvedPeriods
        XCTAssertEqual(periods.fiveHour?.usedPercent, 1)
        XCTAssertEqual(periods.weekly?.usedPercent, 2)
        XCTAssertNil(periods.unknown)
    }

    func testWindowOfAnotherLengthIsKeptUnderItsRealLength() {
        for l in [limit(primary: window(60, 43_200), secondary: nil),
                  limit(primary: window(60, 43_200), secondary: window(10, 10_080)),
                  limit(primary: window(10, 300), secondary: window(60, 43_200))] {
            let periods = l.resolvedPeriods
            XCTAssertEqual(periods.unknown?.usedPercent, 60)
            XCTAssertEqual(periods.unknown?.windowText, "30 day window")
            XCTAssertNotEqual(periods.fiveHour?.usedPercent, 60)
            XCTAssertNotEqual(periods.weekly?.usedPercent, 60)
        }
    }

    func testAMonthIsNamedAndOtherLengthsKeepTheirLength() {
        for (minutes, name) in [(43_200, "Monthly"), (44_640, "Monthly"), (1_440, "1 day window"), (20_160, "14 day window")] {
            XCTAssertEqual(window(60, minutes).otherPeriodName, name)
        }
        XCTAssertNil(window(60, nil).otherPeriodName)
    }

    func testFirstOfTwoWindowsOfAnotherLengthIsKept() {
        let periods = limit(primary: window(60, 43_200), secondary: window(5, 1_440)).resolvedPeriods
        XCTAssertEqual(periods.entries.map { $0.window.usedPercent }, [60])
    }

    func testDuplicateTagsAndAmbiguousReadingsKeepTheirPrecedence() {
        let first = window(0, 300)
        let second = window(99.6, 300)
        XCTAssertEqual(limit(primary: first, secondary: second).resolvedPeriods.fiveHour, first)
        let untagged = window(0, nil)
        let monthly = window(22, 43_200)
        for pair in [(untagged, monthly), (monthly, untagged)] {
            let periods = limit(primary: pair.0, secondary: pair.1, fallback: .positional).resolvedPeriods
            XCTAssertNil(periods.fiveHour)
            XCTAssertNil(periods.weekly)
            XCTAssertEqual(periods.unknown, untagged)
            XCTAssertFalse(periods.isEmpty)
        }
        let disabled = limit(primary: untagged, secondary: window(60, nil), fallback: .disabled)
        XCTAssertEqual(disabled.resolvedPeriods.entries.map(\.window), [untagged])
        XCTAssertTrue(limit(primary: nil, secondary: nil).resolvedPeriods.isEmpty)
    }

    func testUnconfirmedWeeklyDoesNotDriveActivityButCreditsRemain() {
        let credits = CodexCredits(hasCredits: true, unlimited: false, balance: "5")
        let l = limit(primary: window(0, nil), secondary: nil, credits: credits, fallback: .disabled)
        XCTAssertNil(l.weeklyWindow)
        XCTAssertNil(CodexLiveActivityPresentation.state(snapshot: snapshot(l), showFiveHour: true))
        XCTAssertEqual(l.unknownPeriodWindow?.usedPercent, 0)
        XCTAssertEqual(l.credits, credits)
        XCTAssertNil(MonitoringWidgetSnapshot(snapshot: snapshot(l)).weeklyPercentLeft)
    }

    func testConfirmedWeeklyDrivesActivityWithPrecision() {
        let l = limit(primary: window(12.5, 300), secondary: window(99.6, 10_080))
        let state = CodexLiveActivityPresentation.state(snapshot: snapshot(l), showFiveHour: true, showUsedQuota: true)
        XCTAssertEqual(state.map(amounts), ["13% used", ">99% used"])
        let left = CodexLiveActivityPresentation.state(snapshot: snapshot(l), showFiveHour: true)
        XCTAssertEqual(left.map(amounts), ["88% left", "<1% left"])
    }

    func testOlderLiveActivityStateStillDecodes() throws {
        let json = #"{"weeklyPercentLeft":40,"weeklyUsedFraction":0.6,"fiveHourPercentLeft":88,"isStale":false}"#
        let state = try JSONDecoder().decode(CodexLiveActivityAttributes.ContentState.self, from: Data(json.utf8))
        XCTAssertEqual(amounts(state), ["88% left", "40% left"])
        XCTAssertFalse(state.displaysUsedQuota)
    }

    // MARK: Credits

    func testOnlyAPlainNumberIsReadAsACreditsBalance() {
        func credits(_ balance: String?) -> CodexCredits { .init(hasCredits: true, unlimited: false, balance: balance) }
        XCTAssertEqual(credits(" 12.50 ").balanceAmount, Decimal(string: "12.5"))
        XCTAssertEqual(credits("-0.5").balanceAmount, Decimal(string: "-0.5"))
        for balance in ["1,234.50", "12.50 USD", "1e", "NaN", "Infinity", "", "invalid"] {
            XCTAssertNil(credits(balance).balanceAmount, balance)
        }
        XCTAssertNil(credits(nil).balanceAmount)
        XCTAssertEqual(credits("1,234.50").displayText, "1,234.50")
        XCTAssertEqual(credits("12.50 USD").displayText, "12.50 USD")
    }

    // MARK: Formatter

    func testFormatterConsistentForUsedAndLeft() {
        let cases: [(Double, String, String)] = [
            (0, "0%", "100%"),
            (0.4, "<1%", ">99%"),
            (12.5, "13%", "88%"),
            (50, "50%", "50%"),
            (99.6, ">99%", "<1%"),
            (100, "100%", "0%")
        ]
        for (used, usedText, leftText) in cases {
            XCTAssertEqual(CodexQuotaPercentFormatter.text(usedPercent: used, direction: .used), usedText, "used \(used)")
            XCTAssertEqual(CodexQuotaPercentFormatter.text(usedPercent: used, direction: .left), leftText, "left \(used)")
            XCTAssertEqual(window(used, 300).usedPercentText, usedText)
            XCTAssertEqual(window(used, 300).percentText(.left), leftText)
        }
    }

    func testRoundingNeverSubtractsRoundedIntegers() {
        XCTAssertEqual(CodexQuotaPercentFormatter.wholePercent(usedPercent: 12.5, direction: .used), 13)
        XCTAssertEqual(CodexQuotaPercentFormatter.wholePercent(usedPercent: 12.5, direction: .left), 88)
    }

    func testUnknownIsDistinctFromZero() {
        XCTAssertEqual(CodexQuotaPercentFormatter.text(usedPercent: nil, direction: .left), "Unknown")
        XCTAssertNotEqual(CodexQuotaPercentFormatter.text(usedPercent: nil, direction: .used),
                          CodexQuotaPercentFormatter.text(usedPercent: 0, direction: .used))
        XCTAssertNil(CodexQuotaPercentFormatter.value(usedPercent: .nan, direction: .left))
    }

    func testProjectedIsLabelledAndDistinctFromLatest() {
        let projected = CodexQuotaPercentFormatter.projectedText(projectedUsedPercent: 70)
        XCTAssertTrue(projected.contains("projected"))
        XCTAssertNotEqual(projected, CodexQuotaPercentFormatter.labeledText(usedPercent: 70, direction: .used))
    }

    func testWidgetSnapshotKeepsPrecisionAndDecodesOlderData() throws {
        let l = limit(primary: nil, secondary: window(99.6, 10_080))
        let widget = MonitoringWidgetSnapshot(snapshot: snapshot(l))
        XCTAssertEqual(widget.weeklyUsedPercent, 99.6)
        let old = #"{"version":1,"weeklyPercentLeft":40,"quotaUpdatedAt":0,"quotaStale":false,"apiStale":false,"isPreview":false}"#
        let decoded = try JSONDecoder().decode(MonitoringWidgetSnapshot.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.weeklyPercentLeft, 40)
    }
}
