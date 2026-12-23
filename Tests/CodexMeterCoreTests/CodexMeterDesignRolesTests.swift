import SwiftUI
import XCTest
@testable import CodexMeterCore

final class CodexMeterDesignRolesTests: XCTestCase {
    @MainActor
    func testMeterIsSixPointsAndClampsReadings() {
        XCTAssertEqual(CodexMeterDesign.meterHeight, 6)
        XCTAssertEqual(CodexMeterBar.clamped(-0.5), 0)
        XCTAssertEqual(CodexMeterBar.clamped(1.7), 1)
        XCTAssertEqual(CodexMeterBar.clamped(0.42), 0.42)
        XCTAssertEqual(CodexMeterBar.clamped(.nan), 0)
        XCTAssertEqual(CodexMeterBar.clamped(.infinity), 0)
    }

    func testEveryToneHasADistinctRole() {
        XCTAssertEqual(CodexMeterDesign.Tone.allCases.count, 4)
        XCTAssertEqual(Set(CodexMeterDesign.Tone.allCases.map(\.rawValue)).count, 4)
        XCTAssertNotEqual(CodexMeterDesign.Tone.allowance.color, CodexMeterDesign.Tone.attention.color)
        XCTAssertNotEqual(CodexMeterDesign.Tone.attention.color, CodexMeterDesign.Tone.exhausted.color)
        XCTAssertNotEqual(CodexMeterDesign.Tone.allowance.color, CodexMeterDesign.Tone.unconfirmed.color)
    }

    func testAllowanceToneIsExhaustedOnlyWhenNothingIsLeftOfTheCurrentWindow() {
        typealias Tone = CodexMeterDesign.Tone
        for used in [0, 50, 99.9] {
            XCTAssertEqual(Tone.allowance(usedPercent: used), .allowance)
        }
        XCTAssertEqual(Tone.allowance(usedPercent: 100), .exhausted)
        XCTAssertEqual(Tone.allowance(usedPercent: 130), .exhausted)
        XCTAssertEqual(Tone.allowance(usedPercent: 100, resetPassed: true), .allowance)
        XCTAssertEqual(Tone.allowance(usedPercent: nil), .allowance)
        XCTAssertEqual(Tone.allowance(usedPercent: .nan), .allowance)
    }

    func testHistorySeriesKeepStableDistinctIdentity() {
        XCTAssertEqual(CodexMeterDesign.Series.allCases.map(\.rawValue), ["weekly", "fiveHour"])
        XCTAssertNotEqual(CodexMeterDesign.Series.weekly.color, CodexMeterDesign.Series.fiveHour.color)
        XCTAssertEqual(CodexMeterDesign.Series.weekly.color, CodexMeterDesign.Series.weekly.color)
    }

    func testReducedMotionRemovesTheValueTransition() {
        XCTAssertNil(CodexMeterDesign.animateValue(reduceMotion: true))
        XCTAssertNotNil(CodexMeterDesign.animateValue(reduceMotion: false))
    }
}
