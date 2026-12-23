import XCTest
import AppKit
@testable import CodexMeterApp

@MainActor
final class CodexPopoverSizingTests: XCTestCase {
    func testHeightClampsToMaxHeight() {
        XCTAssertEqual(
            CodexPopoverSizing.height(fittingHeight: 900.2, maxHeight: 640),
            640
        )
    }

    func testHeightRoundsFittingHeightUp() {
        XCTAssertEqual(
            CodexPopoverSizing.height(fittingHeight: 512.2, maxHeight: 640),
            513
        )
    }

    func testMaxHeightUsesSafeScreenBounds() {
        let maxHeight = CodexPopoverSizing.maxHeight(anchorFrame: nil, screen: nil)

        XCTAssertLessThanOrEqual(maxHeight, GlassTokens.popupMaxHeight)
    }

    func testClampedPreferredHeightKeepsSmallAvailableHeight() {
        XCTAssertEqual(
            CodexPopoverSizing.clampedPreferredHeight(forAvailableHeight: 300),
            300
        )
    }

    func testClampedPreferredHeightRespectsPopupMaxHeight() {
        XCTAssertEqual(
            CodexPopoverSizing.clampedPreferredHeight(forAvailableHeight: 4_000),
            GlassTokens.popupMaxHeight
        )
    }

    func testCompactPopupSizingContractStaysBelowMenuBarReferenceLimit() {
        XCTAssertLessThan(GlassTokens.popupWidth, 400)
        XCTAssertEqual(
            CodexPopoverSizing.height(fittingHeight: 539.2, maxHeight: GlassTokens.popupMaxHeight),
            540
        )
        XCTAssertEqual(
            CodexPopoverSizing.height(fittingHeight: 700, maxHeight: GlassTokens.popupMaxHeight),
            GlassTokens.popupMaxHeight
        )
    }

    func testGlassTokensMatchCompactMenuBarReferenceDesign() {
        XCTAssertEqual(GlassTokens.popupWidth, 360)
        XCTAssertEqual(GlassTokens.popupMaxHeight, 560)
        XCTAssertEqual(GlassTokens.pagePadding, 9)
        XCTAssertEqual(GlassTokens.popupScreenMargin, 72)
        XCTAssertEqual(GlassTokens.contentSpacing, 7)
        XCTAssertEqual(GlassTokens.cardPadding, 14)
        // The macOS 27 design uses the system's continuous 12 pt group corners.
        XCTAssertEqual(GlassTokens.cardRadius, 12)
        XCTAssertEqual(GlassTokens.summaryBannerMinHeight, 0)
        XCTAssertEqual(GlassTokens.historyGraphHeight, 48)
    }
}
