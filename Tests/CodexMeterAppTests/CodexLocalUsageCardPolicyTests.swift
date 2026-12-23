import XCTest
@testable import CodexMeterApp

@MainActor
final class CodexLocalUsageCardPolicyTests: XCTestCase {
    func testConfidencePillShowsWithoutAContextReading() {
        let accessory = CodexLocalUsageHeaderAccessory.resolve(
            contextWindowPercent: nil,
            attributionConfidenceTitle: "Unknown confidence"
        )

        XCTAssertEqual(accessory, .confidence("Unknown confidence"))
    }

    func testContextPressureWinsOverConfidencePill() {
        let accessory = CodexLocalUsageHeaderAccessory.resolve(
            contextWindowPercent: 72,
            attributionConfidenceTitle: "High confidence"
        )

        XCTAssertEqual(accessory, .context("Context 72%"))
    }
}
