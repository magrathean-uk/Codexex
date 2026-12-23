import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

final class CodexAuthFlowTests: XCTestCase {
    func testBeginFailureTurnsRateLimitIntoShortCooldown() {
        let outcome = CodexAuthFlow.beginFailure(
            NSError(domain: "Test", code: 429, userInfo: [NSLocalizedDescriptionKey: "HTTP 429"]),
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )

        XCTAssertEqual(outcome.message, "OpenAI is rate-limiting sign-in right now. Wait 10 seconds and try again.")
        XCTAssertEqual(outcome.retryNotBefore, Date(timeIntervalSince1970: 1_800_000_010))
    }

    func testSnapshotResponseKeepsPendingDeviceCodeWhenAuthModeUnknown() {
        let response = CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: nil)

        XCTAssertTrue(CodexAuthFlow.shouldPreservePendingDeviceCode(response: response, hasPendingDeviceCode: true))
        XCTAssertFalse(CodexAuthFlow.shouldPreservePendingDeviceCode(response: response, hasPendingDeviceCode: false))
    }

    func testSignedOutMessageFallsBackToSignInCopy() {
        let response = CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: nil)

        XCTAssertEqual(
            CodexAuthFlow.signedOutMessage(for: response),
            "Not signed in. Use the button below."
        )
    }

    func testExpiredSignInIsRecognisedByItsCode() {
        func event(_ code: CodexServiceErrorCode?, _ message: String) -> CodexAuthSessionEvent {
            CodexAuthFlow.signedOutEvent(for: CodexServiceSnapshotResponse(
                authMode: nil, snapshot: nil, errorMessage: message, errorCode: code))
        }
        XCTAssertEqual(event(.signInExpired, "Reworded."), .signInExpired("Reworded."))
        XCTAssertEqual(event(.signedOut, "Not signed in."), .signedOut("Not signed in."))
        let earlierHelper = "Your ChatGPT sign-in expired or was revoked. Sign in again."
        XCTAssertEqual(event(nil, earlierHelper), .signInExpired(earlierHelper))
    }

    func testPollingFailureClassificationKeepsTransientFlowAndClearsTerminalFlow() {
        XCTAssertFalse(CodexAuthFlow.isTerminalPollingFailure("device auth temporarily failed with status 503"))
        XCTAssertFalse(CodexAuthFlow.isTerminalPollingFailure("network connection was lost"))
        XCTAssertTrue(CodexAuthFlow.isTerminalPollingFailure("Sign-in code expired. Start again."))
        XCTAssertTrue(CodexAuthFlow.isTerminalPollingFailure("token endpoint returned status 400. Start again."))
    }
}
