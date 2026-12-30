import XCTest
import AppKit
@testable import CodexMeterApp

@MainActor
final class CodexPopoverSizingTests: XCTestCase {
    func testHeightRoundsFittingHeightUpAndClampsToMaxHeight() {
        for (fittingHeight, height) in [(900.2, 640), (512.2, 513)] as [(CGFloat, CGFloat)] {
            XCTAssertEqual(
                CodexPopoverSizing.height(fittingHeight: fittingHeight, maxHeight: 640),
                height,
                "fitting height \(fittingHeight)"
            )
        }
    }

    func testClampedPreferredHeightRespectsPopupMaxHeight() {
        XCTAssertEqual(
            CodexPopoverSizing.clampedPreferredHeight(forAvailableHeight: 4_000),
            GlassTokens.popupMaxHeight
        )
    }
}
