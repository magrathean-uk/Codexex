import XCTest
@testable import CodexMeterCore

final class CodexSignInApprovalTests: XCTestCase {
    func testActionTitlesAreSharedAndNameTheBrowser() {
        XCTAssertEqual(CodexSignInApprovalAction.openBrowser.title, "Open browser")
        XCTAssertEqual(CodexSignInApprovalAction.checkStatus.title, "Check status")
        XCTAssertFalse(CodexSignInApprovalOutcome.browserUnavailable.message.contains("Safari"))
    }

    func testEachOutcomeOffersAClearNextStep() {
        XCTAssertEqual(CodexSignInApprovalOutcome.waiting.nextAction, .checkStatus)
        XCTAssertEqual(CodexSignInApprovalOutcome.timedOut.nextAction, .startAgain)
        XCTAssertEqual(CodexSignInApprovalOutcome.expired.nextAction, .startAgain)
        XCTAssertEqual(CodexSignInApprovalOutcome.browserUnavailable.nextAction, .openBrowser)
        XCTAssertEqual(CodexSignInApprovalOutcome.codeCopied.message, "Code copied.")
    }

    func testTerminalFailuresNeedANewCode() {
        XCTAssertTrue(CodexSignInApprovalOutcome.isTerminalFailure("Code expired"))
        XCTAssertTrue(CodexSignInApprovalOutcome.isTerminalFailure("Please start again"))
        XCTAssertTrue(CodexSignInApprovalOutcome.isTerminalFailure("Invalid flow"))
        XCTAssertTrue(CodexSignInApprovalOutcome.isTerminalFailure("Sign-in code expired. Start again."))
        XCTAssertTrue(CodexSignInApprovalOutcome.isTerminalFailure(CodexSignInApprovalOutcome.expired.message))
        XCTAssertFalse(CodexSignInApprovalOutcome.isTerminalFailure("network down"))
        XCTAssertFalse(CodexSignInApprovalOutcome.isTerminalFailure("connection failed: certificate has expired"))
    }
}
