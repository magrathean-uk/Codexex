import XCTest
@testable import CodexMeterCore

final class CodexSignInApprovalTests: XCTestCase {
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
