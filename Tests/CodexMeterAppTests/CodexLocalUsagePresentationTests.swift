import XCTest
import CodexMeterCore
@testable import CodexMeterApp

final class CodexLocalUsagePresentationTests: XCTestCase {
    func testStatesAreDistinctAndFailuresOfferOneFolderAction() {
        let complete = resolve(summary(sessions: 2, coverage: coverage(1, 1, 1)), .available)
        let recent = resolve(summary(sessions: 2, coverage: coverage(1, 5, 9)), .available)
        let indexing = resolve(summary(sessions: 2, coverage: coverage(0, 5, 9)), .available)
        let empty = resolve(summary(sessions: 0, coverage: coverage(0, 0, 0)), .available)
        let loading = resolve(nil, .loading)
        let unavailable = resolve(nil, .unavailable("Folder is unavailable."))
        let idle = resolve(nil, .idle)

        XCTAssertEqual(complete.state, .complete)
        XCTAssertEqual(recent.state, .recent)
        XCTAssertEqual(indexing.state, .recent)
        XCTAssertEqual(empty.state, .noSessions(filesFound: false))
        XCTAssertEqual(loading.state, .loading)
        XCTAssertEqual(unavailable.state, .unavailable("Folder is unavailable."))
        XCTAssertEqual(idle.state, .notChecked)

        XCTAssertEqual(Set([complete, recent, empty, loading, unavailable].map(\.scopeText)).count, 5)
        XCTAssertTrue(unavailable.showsFolderAction)
        XCTAssertTrue(empty.showsFolderAction)
        XCTAssertFalse(complete.showsFolderAction)
        XCTAssertFalse(loading.showsFolderAction)
        XCTAssertFalse(empty.showsSummary)
    }

    func testSessionFilesWithoutTokenUsageAreNotReportedAsMissing() {
        let presentation = resolve(summary(sessions: 0, coverage: coverage(2, 2, 2)), .available)

        XCTAssertEqual(presentation.state, .noSessions(filesFound: true))
        XCTAssertEqual(presentation.scopeText, "No token usage")
        XCTAssertEqual(presentation.message, "Session files were found, but none of them reports token usage.")
        XCTAssertFalse(presentation.showsFolderAction)
        XCTAssertFalse(presentation.showsSummary)
    }

    func testAFolderThatCouldNotBeListedIsNotShownAsAllSessions() {
        let partial = CodexLocalUsageCoverage(
            indexedFileCount: 1, selectedFileCount: 1, discoveredFileCount: 1, bytesRead: 1, hasUnlistedFolder: true
        )
        let presentation = resolve(summary(sessions: 1, coverage: partial), .available)

        XCTAssertEqual(presentation.state, .recent)
        XCTAssertEqual(presentation.scopeText, "Recent sessions")
        XCTAssertTrue(presentation.showsSummary)
    }

    func testUnavailableWithoutSummaryShowsNoCoverage() {
        let presentation = resolve(nil, .unavailable("Folder is unavailable."))
        XCTAssertFalse(presentation.showsSummary)
        XCTAssertEqual(presentation.message, "Folder is unavailable.")
    }

    private func resolve(_ summary: CodexLocalUsageSummary?, _ state: CodexLocalUsageLoadState) -> CodexLocalUsagePresentation {
        .resolve(summary: summary, loadState: state)
    }

    private func coverage(_ indexed: Int, _ selected: Int, _ discovered: Int) -> CodexLocalUsageCoverage {
        CodexLocalUsageCoverage(indexedFileCount: indexed, selectedFileCount: selected, discoveredFileCount: discovered, bytesRead: 1)
    }

    private func summary(sessions: Int, coverage: CodexLocalUsageCoverage) -> CodexLocalUsageSummary {
        LocalUsageFixtures.summary(sessionCount: sessions, tokens: 10, coverage: coverage)
    }
}
