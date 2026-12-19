import XCTest
import CodexMeterCore
@testable import CodexMeterApp

final class CodexLocalUsageTextTests: XCTestCase {
    func testHeaderSummaryNamesMeasuredCountsOnly() {
        XCTAssertEqual(CodexLocalUsageText.headerSummary(sessions: 0, projects: 0), "0 sessions · 0 projects")
        XCTAssertEqual(CodexLocalUsageText.headerSummary(sessions: 1, projects: 1), "1 session · 1 project")
        XCTAssertEqual(CodexLocalUsageText.headerSummary(sessions: 1_204, projects: 2), "1,204 sessions · 2 projects")
        XCTAssertFalse(CodexLocalUsageText.headerSummary(sessions: 3, projects: 2).contains("user"))
    }

    func testCompactTokensKeepSignificantDigitsAcrossUnitBoundaries() {
        XCTAssertEqual(CodexLocalUsageText.compactTokens(0), "0")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(999), "999")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(1_000), "1K")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(12_345), "12.3K")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(123_456), "123K")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(999_999), "999.999K")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(1_000_000), "1M")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(1_490_000), "1.49M")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(999_999_999), "999.999M")
        XCTAssertEqual(CodexLocalUsageText.compactTokens(2_500_000_000), "2.5B")
        XCTAssertFalse(CodexLocalUsageText.compactTokens(999_999).contains("1000"))
    }

    func testExactCountUsesGrouping() {
        XCTAssertEqual(CodexLocalUsageText.exact(1_490_000), "1,490,000")
    }

    func testCoverageLabelsAreGrammatical() {
        let one = CodexLocalUsageCoverage(indexedFileCount: 1, selectedFileCount: 1, discoveredFileCount: 1, bytesRead: 0)
        XCTAssertEqual(one.label, "1 file")
        let partial = CodexLocalUsageCoverage(indexedFileCount: 1, selectedFileCount: 1, discoveredFileCount: 3, bytesRead: 0)
        XCTAssertEqual(partial.label, "Latest 1 of 3 files")
        let indexing = CodexLocalUsageCoverage(indexedFileCount: 0, selectedFileCount: 1, discoveredFileCount: 3, bytesRead: 0)
        XCTAssertEqual(indexing.label, "Indexing 0 of latest 1 file")
    }
}
