import XCTest
@testable import CodexMeterApp

@MainActor
final class CodexLocalUsageCardPolicyTests: XCTestCase {
    func testHeaderShowsContextPressureElseTheConfidencePill() {
        for (contextWindowPercent, confidenceTitle, expected) in [
            (nil, "Unknown confidence", .confidence("Unknown confidence")),
            (72, "High confidence", .context("Context 72%")),
        ] as [(Double?, String, CodexLocalUsageHeaderAccessory)] {
            let accessory = CodexLocalUsageHeaderAccessory.resolve(
                contextWindowPercent: contextWindowPercent,
                attributionConfidenceTitle: confidenceTitle
            )

            XCTAssertEqual(accessory, expected, confidenceTitle)
        }
    }
}
