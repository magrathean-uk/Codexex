import XCTest
@testable import CodexMeterCore

final class CodexServiceContractsTests: XCTestCase {
    func testSnapshotResponseDecodesEveryField() throws {
        // Dates are seconds since 2001, the form that the XPC service sends.
        let payload = #"""
        {"authMode":"chatGPT","snapshot":{"capturedAt":821692800.5,"executablePath":"Codexex",
        "account":{"authType":"chatGPT","email":"person@example.invalid","planType":"PRO",
        "workspaceHash":"79c248d4c686d49ce955eed69f7e7e48"},
        "limits":[{"id":"codex","rawLimitName":null,"bucket":"codex",
        "primary":{"usedPercent":13.5,"windowDurationMinutes":300,"resetsAt":821696400.0},
        "secondary":{"usedPercent":70.0,"windowDurationMinutes":10080,"resetsAt":821782800.0},
        "credits":{"hasCredits":true,"unlimited":false,"balance":"12.50"},"usageBlock":"spendLimit"}]},
        "errorMessage":null,"errorCode":null}
        """#
        let response = try decodedReply(payload)

        XCTAssertEqual(response, CodexServiceSnapshotResponse(
            authMode: .chatGPT,
            snapshot: CodexSnapshot(
                capturedAt: Date(timeIntervalSince1970: 1_800_000_000.5),
                executablePath: "Codexex",
                account: CodexAccount(
                    authType: "chatGPT", email: "person@example.invalid", planType: "PRO",
                    workspaceHash: CodexAccountScope.workspaceHash(accountID: "workspace-a")
                ),
                limits: [CodexLimit(
                    id: "codex", rawLimitName: nil, bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: 13.5, windowDurationMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_800_003_600)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: 70, windowDurationMinutes: 10_080, resetsAt: Date(timeIntervalSince1970: 1_800_090_000)
                    ),
                    credits: CodexCredits(hasCredits: true, unlimited: false, balance: "12.50"),
                    usageBlock: .spendLimit
                )]
            ),
            errorMessage: nil
        ))
    }

    func testFailedReplyKeepsItsCodeAndToleratesANewOne() throws {
        let known = try decodedReply(#"{"authMode":"chatGPT","errorMessage":"Try again shortly.","errorCode":"rateLimited"}"#)
        XCTAssertEqual(known.errorCode, .rateLimited)
        XCTAssertEqual(known.errorMessage, "Try again shortly.")
        XCTAssertEqual(try decodedReply(#"{"errorMessage":"No.","errorCode":"somethingNew"}"#).errorCode, .other)
        XCTAssertNil(try decodedReply(#"{"errorMessage":"No."}"#).errorCode)
    }

    func testAReplyMayNameATimeForTheNextCheck() throws {
        let sent = CodexServiceSnapshotResponse(
            authMode: .chatGPT, snapshot: nil, errorMessage: "Try again shortly.", errorCode: .rateLimited,
            retryAfter: Date(timeIntervalSince1970: 1_800_001_800))
        XCTAssertEqual(try JSONDecoder().decode(CodexServiceSnapshotResponse.self, from: JSONEncoder().encode(sent)), sent)
        // A reply of an earlier service has no such field.
        XCTAssertNil(try decodedReply(#"{"authMode":"chatGPT","errorMessage":"Try again.","errorCode":"rateLimited"}"#).retryAfter)
    }

    private func decodedReply(_ payload: String) throws -> CodexServiceSnapshotResponse {
        try JSONDecoder().decode(CodexServiceSnapshotResponse.self, from: Data(payload.utf8))
    }
}
