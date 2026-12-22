import XCTest
@testable import CodexMeterCore

final class CodexSensitiveRedactorTests: XCTestCase {
    func testRedactsAuthMaterialAndKeepsOperationalContext() {
        let raw = """
        user test@example.com failed Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhY2N0IjoiMSJ9.signature1234567890 \
        access_token=tok_live_123456789 code_verifier=verifierSecret123 device_auth_id=deviceSecret \
        https://auth.openai.com/oauth/token?code=authCode&account_id=acc_1234567890 ABCD-1234 \
        session eyJ_example_header.eyJ_example_payload.example_signature
        """

        let redacted = CodexSensitiveRedactor.redacted(raw)

        XCTAssertFalse(redacted.contains("test@example.com"))
        XCTAssertFalse(redacted.contains("eyJ"))
        XCTAssertFalse(redacted.contains("signature1234567890"))
        XCTAssertFalse(redacted.contains("tok_live_123456789"))
        XCTAssertFalse(redacted.contains("verifierSecret123"))
        XCTAssertFalse(redacted.contains("deviceSecret"))
        XCTAssertFalse(redacted.contains("authCode"))
        XCTAssertFalse(redacted.contains("acc_1234567890"))
        XCTAssertFalse(redacted.contains("ABCD-1234"))
        XCTAssertTrue(redacted.contains("/oauth/token"))
        XCTAssertTrue(redacted.contains("<email>"))
        XCTAssertTrue(redacted.contains("<redacted>"))
        XCTAssertTrue(redacted.contains("Bearer <redacted>"))
        XCTAssertTrue(redacted.contains("session <jwt>"))
    }

    func testRedactsAbsolutePathsAndKeepsTheRestOfTheMessage() {
        let redacted = CodexSensitiveRedactor.redacted(
            "failed to open /Users/person/Library/Application Support/Codexex/Helper/auth.json: denied. "
                + "Checked: /Users/person/a, file:///Users/person/b and https://example.invalid/help"
        )

        XCTAssertEqual(
            redacted,
            "failed to open <path>: denied. Checked: <path>, <path> and https://example.invalid/help"
        )
    }

    func testKeepsSentencePunctuationAfterAnAbsolutePath() {
        XCTAssertEqual(CodexSensitiveRedactor.redacted("failed (/Users/person/x)"), "failed (<path>)")
        XCTAssertEqual(CodexSensitiveRedactor.redacted("failed (see /Users/person/x.)"), "failed (see <path>.)")
        XCTAssertEqual(
            CodexSensitiveRedactor.redacted("Could not open /Users/person/notes(1).txt. Try again."),
            "Could not open <path>. Try again."
        )
    }

    func testRedactsAFolderWithASpaceBeforeATrailingSlash() {
        XCTAssertEqual(
            CodexSensitiveRedactor.redacted("failed to open /Users/person/Library/Application Support/: denied"),
            "failed to open <path>: denied"
        )
        XCTAssertEqual(CodexSensitiveRedactor.redacted("Checked: /Volumes/Example Disk/"), "Checked: <path>")
    }

    func testRedactsAPathWithAnApostropheInAName() {
        XCTAssertEqual(
            CodexSensitiveRedactor.redacted(
                "Checked: /Volumes/Person's Disk/Codexex.app/Contents/Helpers/codexex-helper, /Users/person/O'Example"
            ),
            "Checked: <path>, <path>"
        )
        XCTAssertEqual(
            CodexSensitiveRedactor.redacted("can't move '/Users/person/a' and '/Users/person/b'"),
            "can't move '<path>' and '<path>'"
        )
    }
}
