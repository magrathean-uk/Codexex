import XCTest
@testable import CodexMeterApp

@MainActor
final class StatusMenuPreviewTests: XCTestCase {
    func testMenuNamesSampleDataSoItIsNotMistakenForALiveRefresh() {
        XCTAssertEqual(CodexStatusItemController.refreshMenuTitle(previewEnabled: false), "Refresh now")
        XCTAssertNotEqual(CodexStatusItemController.refreshMenuTitle(previewEnabled: true), "Refresh now")
        XCTAssertTrue(CodexStatusItemController.refreshMenuTitle(previewEnabled: true).contains("sample"))
        XCTAssertTrue(CodexStatusItemController.leaveSampleDataTitle.localizedCaseInsensitiveContains("sample data"))
    }
}
