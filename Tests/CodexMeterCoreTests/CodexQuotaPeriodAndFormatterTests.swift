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

    func testTagsDecideThePeriodAndPositionOnlyWhenBothWindowsAreUntagged() {
        // `entries` lists the used percentages in the order five-hour, weekly, unknown.
        let cases: [(name: String, primary: CodexQuotaWindow?, secondary: CodexQuotaWindow?,
                     fallback: CodexUntaggedQuotaWindowFallback?,
                     fiveHour: Double?, weekly: Double?, unknown: Double?, entries: [Double])] = [
            ("tagged primary only", window(10, 300), nil, nil, 10, nil, nil, [10]),
            ("tagged secondary only", nil, window(20, 10_080), nil, nil, 20, nil, [20]),
            ("reversed tagged pair", window(40, 10_080), window(5, 300), nil, 5, 40, nil, [5, 40]),
            ("rejected partner", window(0, nil), nil, .disabled, nil, nil, 0, [0]),
            ("untagged pair", window(1, nil), window(2, nil), nil, 1, 2, nil, [1, 2]),
            ("two windows of another length", window(60, 43_200), window(5, 1_440), nil, nil, nil, 60, [60])
        ]
        for row in cases {
            let periods = limit(primary: row.primary, secondary: row.secondary, fallback: row.fallback).resolvedPeriods
            XCTAssertEqual(periods.fiveHour?.usedPercent, row.fiveHour, row.name)
            XCTAssertEqual(periods.weekly?.usedPercent, row.weekly, row.name)
            XCTAssertEqual(periods.unknown?.usedPercent, row.unknown, row.name)
            XCTAssertEqual(periods.entries.map { $0.window.usedPercent }, row.entries, row.name)
        }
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

    /// A half point has to survive publication: divided by 100 and multiplied back, 14.5 reads 14% used
    /// and 55.5 reads 44% left.
    func testActivityKeepsTheReportedPercentageThroughStorageAndRedraw() throws {
        let cases: [(used: Double, usedText: String, leftText: String)] = [
            (14.4, "14%", "86%"), (14.5, "15%", "86%"), (14.6, "15%", "85%"),
            (28.4, "28%", "72%"), (28.5, "29%", "72%"), (28.6, "29%", "71%"),
            (54.4, "54%", "46%"), (54.5, "55%", "46%"), (54.6, "55%", "45%"),
            (55.4, "55%", "45%"), (55.5, "56%", "45%"), (55.6, "56%", "44%"),
            (56.4, "56%", "44%"), (56.5, "57%", "44%"), (56.6, "57%", "43%"),
            (57.4, "57%", "43%"), (57.5, "58%", "43%"), (57.6, "58%", "42%"),
            (0, "0%", "100%"), (100, "100%", "0%")
        ]
        for (used, usedText, leftText) in cases {
            // The other period holds another value, so a mix-up of the two would show.
            for (fiveHour, weekly) in [(used, 7.0), (7.0, used)] {
                let l = limit(primary: window(fiveHour, 300), secondary: window(weekly, 10_080))
                let built = try XCTUnwrap(CodexLiveActivityPresentation.state(snapshot: snapshot(l), showFiveHour: true))
                let stored = try JSONDecoder().decode(CodexLiveActivityAttributes.ContentState.self, from: JSONEncoder().encode(built))
                XCTAssertEqual(stored, built)
                XCTAssertEqual(stored.fiveHourUsedPercent, fiveHour)
                XCTAssertEqual(stored.weeklyUsedPercent, weekly)
                // A failed check marks the reading as old; its amount stays the same.
                let failed = Date(timeIntervalSince1970: 1_999_999_500)
                for (showsUsed, text, other) in [(true, "\(usedText) used", "7% used"), (false, "\(leftText) left", "93% left")] {
                    let redrawn = stored.redrawn(showsUsedQuota: showsUsed, discreet: false, failedCheckStartedAt: failed)
                    XCTAssertTrue(redrawn.isStale)
                    XCTAssertEqual(amounts(redrawn), fiveHour == used ? [text, other] : [other, text], "\(used)")
                }
            }
        }
    }

    func testAFailedCheckMarksAnActivityReadingFromAheadOfTheClock() {
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        func isMarked(ahead: TimeInterval, failed: Date?) -> Bool {
            let state = CodexLiveActivityAttributes.ContentState(
                weeklyPercentLeft: 68, weeklyUsedFraction: 0.32, weeklyResetAt: nil,
                fiveHourPercentLeft: nil, fiveHourResetAt: nil, isStale: false,
                lastUpdatedAt: clock.addingTimeInterval(ahead)
            )
            return state.redrawn(showsUsedQuota: false, discreet: false, failedCheckStartedAt: failed, now: clock).isStale
        }

        XCTAssertTrue(isMarked(ahead: 7_200, failed: clock), "The clock was set back after this reading.")
        XCTAssertFalse(isMarked(ahead: 60, failed: clock), "A newer reading within the tolerance stays current.")
        XCTAssertFalse(isMarked(ahead: 7_200, failed: nil), "No check has failed.")
    }

    func testActivityOfAnEarlierVersionFallsBackToItsFractions() throws {
        let json = #"{"weeklyPercentLeft":68,"weeklyUsedFraction":0.32,"fiveHourPercentLeft":75,"fiveHourUsedFraction":0.254,"isStale":false}"#
        let state = try JSONDecoder().decode(CodexLiveActivityAttributes.ContentState.self, from: Data(json.utf8))
        XCTAssertNil(state.weeklyReportedUsedPercent)
        XCTAssertNil(state.fiveHourReportedUsedPercent)
        XCTAssertEqual(amounts(state), ["75% left", "68% left"])
        XCTAssertEqual(amounts(state.redrawn(showsUsedQuota: true, discreet: false)), ["25% used", "32% used"])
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
