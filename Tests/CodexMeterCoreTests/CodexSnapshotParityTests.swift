import XCTest
@testable import CodexMeterCore

final class CodexSnapshotParityTests: XCTestCase {
    func testSnapshotBuilderKeepsAccountAndBothWindows() throws {
        let primary = CodexRawQuotaWindow(
            usedPercent: 44,
            windowDurationMinutes: 300,
            resetsAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let secondary = CodexRawQuotaWindow(
            usedPercent: 12,
            windowDurationMinutes: 10_080,
            resetsAt: Date(timeIntervalSince1970: 1_800_050_000)
        )

        let snapshot = CodexQuotaSnapshotBuilder.snapshot(
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
            executablePath: "/App/Helper",
            account: CodexAccount(authType: "chatgpt", email: "user@example.com", planType: "pro"),
            rawLimits: [
                CodexRawQuotaLimit(
                    id: "codex-5h",
                    rawLimitName: "Codex",
                    primary: primary,
                    secondary: secondary,
                    credits: nil
                )
            ]
        )

        XCTAssertEqual(snapshot.account.email, "user@example.com")
        XCTAssertEqual(snapshot.capturedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(snapshot.limits.map(\.id), ["codex-5h"])

        let codexLimit = try XCTUnwrap(snapshot.limits.first)
        XCTAssertEqual(codexLimit.bucket, .codex)
        XCTAssertEqual(
            codexLimit.primary,
            CodexQuotaWindow(
                usedPercent: 44,
                windowDurationMinutes: 300,
                resetsAt: Date(timeIntervalSince1970: 1_800_000_000)
            )
        )
        XCTAssertEqual(
            codexLimit.secondary,
            CodexQuotaWindow(
                usedPercent: 12,
                windowDurationMinutes: 10_080,
                resetsAt: Date(timeIntervalSince1970: 1_800_050_000)
            )
        )
    }
}
