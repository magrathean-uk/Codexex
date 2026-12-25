import AppKit
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

@MainActor
final class CodexPopupFitCoordinatorTests: XCTestCase {
    private final class Host {
        var isShown = false
        var state = 0
        var fits: [Bool] = []
    }

    private func makeCoordinator(_ host: Host) -> CodexPopupFitCoordinator<Int> {
        CodexPopupFitCoordinator<Int>(
            isShown: { host.isShown },
            currentState: { host.state },
            performFit: { host.fits.append($0) }
        )
    }

    func testClosedPopupIsNeverFittedByBackgroundChanges() {
        let host = Host()
        let coordinator = makeCoordinator(host)
        for step in 0..<200 {
            host.state = step
            coordinator.modelChanged()
            coordinator.contentSizeChanged()
        }
        XCTAssertEqual(coordinator.fitCount, 0)
        XCTAssertTrue(host.fits.isEmpty)
        XCTAssertEqual(coordinator.deferredCount, 400)
    }

    func testOpeningFitsOnceWithCurrentDataAndLaterUnchangedStateDoesNot() {
        let host = Host()
        let coordinator = makeCoordinator(host)
        host.state = 7
        coordinator.modelChanged()
        host.isShown = true
        coordinator.willPresent()
        XCTAssertEqual(host.fits, [true])

        coordinator.modelChanged()
        coordinator.modelChanged()
        XCTAssertEqual(coordinator.fitCount, 1, "equal sizing state is not fitted again")
    }

    func testReopeningWithUnchangedStateAfterQuietCloseDoesNotFit() {
        let host = Host()
        let coordinator = makeCoordinator(host)
        host.isShown = true
        coordinator.willPresent()
        host.isShown = false
        coordinator.willPresent()
        XCTAssertEqual(coordinator.fitCount, 1)
    }

    func testOtherSizingStateWithoutAModelChangeIsFittedOnNextOpen() {
        let host = Host()
        let coordinator = makeCoordinator(host)
        coordinator.willPresent()
        // A smaller display changes the available height; no model value changes with it.
        host.state = 1
        coordinator.willPresent()
        XCTAssertEqual(coordinator.fitCount, 2)
    }

    func testChangeWhileClosedIsFittedOnNextOpen() {
        let host = Host()
        let coordinator = makeCoordinator(host)
        host.isShown = true
        coordinator.willPresent()
        host.isShown = false
        host.state = 1
        coordinator.modelChanged()
        XCTAssertEqual(coordinator.fitCount, 1)
        host.isShown = true
        coordinator.willPresent()
        XCTAssertEqual(coordinator.fitCount, 2)
    }

    func testVisibleStateChangeAndContentSizeChangeFit() {
        let host = Host()
        let coordinator = makeCoordinator(host)
        host.isShown = true
        coordinator.willPresent()
        host.state = 2
        coordinator.modelChanged()
        XCTAssertEqual(coordinator.fitCount, 2)
        // A disclosure or wrapped error changes height without changing the sizing state.
        coordinator.contentSizeChanged()
        XCTAssertEqual(coordinator.fitCount, 3)
        XCTAssertEqual(host.fits, [true, false, false])
    }
}

@MainActor
final class CodexPopoverSizingRulesTests: XCTestCase {
    func testSixHundredPointVisibleScreenKeepsTheFiveHundredTwentyEightCap() {
        let visible = CGRect(x: 0, y: 0, width: 1_440, height: 600)
        XCTAssertEqual(CodexPopoverSizing.maxHeight(anchorFrame: nil, visibleFrame: visible), 528)
    }

    func testTighterAnchorLimitWinsAndNothingRaisesItToTheNominalMinimum() {
        let visible = CGRect(x: 0, y: 0, width: 1_440, height: 600)
        // Anchor 150 pt below the top of the visible area: 150 - 72 margin = 78 pt.
        let anchor = CGRect(x: 100, y: 430, width: 40, height: 20)
        let height = CodexPopoverSizing.maxHeight(anchorFrame: anchor, visibleFrame: visible)
        XCTAssertEqual(height, max(430 - 72, 600 - 450 - 72, 0) > 0 ? 358 : 0)
        XCTAssertLessThan(height, 360)
    }

    func testPreferredHeightIsTheSameFunctionOfRoomBelowAndAboveTheMinimum() {
        XCTAssertEqual(CodexPopoverSizing.clampedPreferredHeight(forAvailableHeight: 200), 200)
        XCTAssertEqual(CodexPopoverSizing.clampedPreferredHeight(forAvailableHeight: 359), 359)
        XCTAssertEqual(CodexPopoverSizing.clampedPreferredHeight(forAvailableHeight: 361), 361)
        XCTAssertEqual(CodexPopoverSizing.clampedPreferredHeight(forAvailableHeight: -5), 0)
    }

    func testScrollBodyIsSizedFromRealAvailableHeightAndMeasuredChrome() {
        XCTAssertEqual(CodexPopoverSizing.scrollBodyHeight(availableHeight: 528, fixedChromeHeight: 60), 468)
        XCTAssertEqual(
            CodexPopoverSizing.scrollBodyHeight(availableHeight: 200, fixedChromeHeight: 190),
            GlassTokens.popupMinimumScrollHeight
        )
        XCTAssertEqual(CodexPopoverSizing.scrollBodyHeight(availableHeight: 50, fixedChromeHeight: 190), 50)
    }

    func testSecondaryDisplayKeepsTheEdgeInset() {
        // A display to the right of and above the primary one.
        let visible = CGRect(x: 1_440, y: 300, width: 1_920, height: 1_000)
        let frame = CGRect(x: 3_300, y: 1_250, width: 360, height: 400)
        let clamped = CodexPopoverSizing.clampedFrame(frame, to: visible)
        XCTAssertEqual(clamped.maxX, visible.maxX - GlassTokens.popupScreenEdgeInset)
        XCTAssertEqual(clamped.maxY, visible.maxY - GlassTokens.popupScreenEdgeInset)

        let left = CodexPopoverSizing.clampedFrame(CGRect(x: 1_400, y: 290, width: 360, height: 400), to: visible)
        XCTAssertEqual(left.minX, visible.minX + GlassTokens.popupScreenEdgeInset)
        XCTAssertEqual(left.minY, visible.minY + GlassTokens.popupScreenEdgeInset)
    }
}

@MainActor
final class PopupAppKitButtonUpdateTests: XCTestCase {
    private func inputs(title: String = "Refresh", enabled: Bool = true, tone: PopupAppKitButton.Tone = .secondary) -> PopupAppKitButtonControl.Inputs {
        .init(title: title, systemImage: "arrow.clockwise", tone: tone, minimumWidth: 92, accessibilityIdentifier: "id", isEnabled: enabled)
    }

    func testUnchangedInputsTouchNothing() {
        let control = PopupAppKitButtonControl()
        control.apply(inputs())
        let counts = (control.imageApplyCount, control.toneApplyCount, control.intrinsicSizeInvalidationCount)
        for _ in 0..<50 { control.apply(inputs()) }
        XCTAssertEqual(control.imageApplyCount, counts.0)
        XCTAssertEqual(control.toneApplyCount, counts.1)
        XCTAssertEqual(control.intrinsicSizeInvalidationCount, counts.2)
    }

    func testOnlyTheChangedPartIsApplied() {
        let control = PopupAppKitButtonControl()
        control.apply(inputs())
        let image = control.imageApplyCount, size = control.intrinsicSizeInvalidationCount
        control.apply(inputs(enabled: false))
        XCTAssertFalse(control.isEnabled)
        XCTAssertEqual(control.imageApplyCount, image)
        XCTAssertEqual(control.intrinsicSizeInvalidationCount, size, "enabled state does not change size")

        let tones = control.toneApplyCount
        control.apply(inputs(enabled: false, tone: .primary))
        XCTAssertEqual(control.toneApplyCount, tones + 1)
        XCTAssertEqual(control.imageApplyCount, image)

        control.apply(inputs(title: "Checking…", enabled: false, tone: .primary))
        XCTAssertEqual(control.title, "Checking…")
        XCTAssertEqual(control.intrinsicSizeInvalidationCount, size + 1)
    }

    func testOnlyTheDefaultActionAnswersToReturn() {
        let control = PopupAppKitButtonControl()
        var signIn = inputs(title: "Sign In")
        control.apply(signIn)
        XCTAssertEqual(control.keyEquivalent, "")
        signIn.isDefaultAction = true
        control.apply(signIn)
        XCTAssertEqual(control.keyEquivalent, "\r")
    }
}

final class PopupAllowancePresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let zone = TimeZone(identifier: "UTC")!
    private let locale = Locale(identifier: "en_US")

    private func snapshot(fiveHour: (Double, TimeInterval?)?, weekly: (Double, TimeInterval?)?, credits: CodexCredits? = nil, weeklyMinutes: Int? = 10_080) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: now,
            executablePath: "/Applications/Codexex.app",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: "PRO"),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: "Codex", bucket: .codex,
                    primary: fiveHour.map { CodexQuotaWindow(usedPercent: $0.0, windowDurationMinutes: 300, resetsAt: $0.1.map { now.addingTimeInterval($0) }) },
                    secondary: weekly.map { CodexQuotaWindow(usedPercent: $0.0, windowDurationMinutes: weeklyMinutes, resetsAt: $0.1.map { now.addingTimeInterval($0) }) },
                    credits: credits
                )
            ]
        )
    }

    private func make(_ snapshot: CodexSnapshot, direction: CodexQuotaDisplayDirection = .used) -> PopupAllowanceSummary {
        PopupAllowanceSummary.make(snapshot: snapshot, direction: direction, now: now, timeZone: zone, locale: locale)
    }

    func testBothPeriodsAmountFirstAndNextResetIsTheEarliestFutureInstant() {
        // Weekly resets sooner than the five-hour window here.
        let summary = make(snapshot(fiveHour: (13, 5 * 3600), weekly: (70, 3600)))
        XCTAssertEqual(summary.rows.map(\.title), ["5-hour", "Weekly"])
        XCTAssertEqual(summary.rows.map(\.amountText), ["13% used", "70% used"])
        XCTAssertEqual(summary.nextReset, now.addingTimeInterval(3600))
        XCTAssertEqual(summary.nextResetLabel, "Next reset")
        XCTAssertTrue(summary.rows[0].resetText.contains("in 5 h"))
    }

    func testPassedResetIsNotTheNextReset() {
        let summary = make(snapshot(fiveHour: (13, -60), weekly: (70, 7200)))
        XCTAssertEqual(summary.nextReset, now.addingTimeInterval(7200))
        XCTAssertEqual(summary.rows[0].resetText, CodexTimeText.resetPassed)
    }

    func testUsedUpAllowanceIsMarkedUntilItsResetPasses() {
        let summary = make(snapshot(fiveHour: (100, 25 * 60), weekly: (99, 7200)), direction: .left)
        XCTAssertEqual(summary.rows.map(\.isExhausted), [true, false])

        let passed = make(snapshot(fiveHour: (100, -60), weekly: nil))
        XCTAssertEqual(passed.rows.map(\.isExhausted), [false])
    }

    func testDirectionFollowsTheDisplayMode() {
        let summary = make(snapshot(fiveHour: (13, 3600), weekly: nil), direction: .left)
        XCTAssertEqual(summary.rows.first?.amountText, "87% left")
        XCTAssertEqual(summary.rows.first?.fraction ?? 0, 0.87, accuracy: 0.0001)
    }

    func testSinglePeriodStatesHaveNoEmptyTrackOrNextResetLine() {
        let weeklyOnly = make(snapshot(fiveHour: nil, weekly: (40, 86_400)))
        XCTAssertEqual(weeklyOnly.rows.map(\.title), ["Weekly"])
        XCTAssertNil(weeklyOnly.nextResetLabel)

        let fiveHourOnly = make(snapshot(fiveHour: (10, 3600), weekly: nil))
        XCTAssertEqual(fiveHourOnly.rows.map(\.title), ["5-hour"])
    }

    func testMissingResetKeepsTheAmountAndSaysSo() {
        let summary = make(snapshot(fiveHour: (10, nil), weekly: nil))
        XCTAssertEqual(summary.rows.first?.amountText, "10% used")
        XCTAssertEqual(summary.rows.first?.resetText, CodexTimeText.resetUnavailable)
        XCTAssertNil(summary.nextReset)
    }

    func testUnknownPeriodIsShownOnceAsAllowance() {
        let summary = make(snapshot(fiveHour: nil, weekly: (30, 3600), weeklyMinutes: nil))
        XCTAssertEqual(summary.rows.map(\.title), ["Allowance"])
    }

    func testWindowOfAnotherLengthIsShownBesideASupportedOneUnderItsLength() {
        let limit = CodexLimit(
            id: "codex", rawLimitName: "Codex", bucket: .codex,
            primary: CodexQuotaWindow(usedPercent: 40, windowDurationMinutes: 10_080, resetsAt: now.addingTimeInterval(86_400)),
            secondary: CodexQuotaWindow(usedPercent: 90, windowDurationMinutes: 43_200, resetsAt: now.addingTimeInterval(7 * 86_400))
        )
        let summary = make(CodexSnapshot(
            capturedAt: now, executablePath: "/Applications/Codexex.app",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: "PRO"), limits: [limit]))

        XCTAssertEqual(summary.rows.map(\.period), [.weekly, .unknown])
        XCTAssertEqual(summary.rows.map(\.title), ["Weekly", "Monthly"])
        XCTAssertEqual(summary.rows.map(\.amountText), ["40% used", "90% used"])
    }

    func testAMonthlyOnlyAccountHasOneRowAndNoFiveHourOrWeeklyOne() {
        let month = snapshot(fiveHour: nil, weekly: (30, 3600), weeklyMinutes: 43_200)
        let summary = make(month)
        XCTAssertEqual(summary.rows.map(\.title), ["Monthly"])
        XCTAssertEqual(summary.rows.map(\.amountText), ["30% used"])
        XCTAssertNotNil(summary.nextReset)
        XCTAssertTrue(CodexQuotaNotificationPlanner.plan(
            snapshot: month, insights: nil, preferences: .enabled, receipts: .empty, now: now
        ).notifications.isEmpty)
    }

    func testNoWindowsAndNoCreditsIsEmpty() {
        let summary = make(snapshot(fiveHour: nil, weekly: nil))
        XCTAssertTrue(summary.rows.isEmpty)
        XCTAssertTrue(summary.isEmpty)
    }
}
