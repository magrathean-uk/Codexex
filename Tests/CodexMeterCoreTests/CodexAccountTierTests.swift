import XCTest
@testable import CodexMeterCore

final class CodexAccountTierTests: XCTestCase {
    func testPlusIsDisplayed() {
        let account = CodexAccount(authType: "chatGPT", email: "plus@example.com", planType: " plus ")

        XCTAssertEqual(account.tier, .plus)
        XCTAssertEqual(account.displayPlan, "PLUS")
    }

    func testProIsDisplayed() {
        let account = CodexAccount(authType: "chatGPT", email: "pro@example.com", planType: "Pro")

        XCTAssertEqual(account.tier, .pro)
        XCTAssertEqual(account.displayPlan, "PRO")
    }

    func testBusinessVariantsAreDisplayed() {
        for planType in ["Business", "Team", "self_serve_business_usage_based", "Enterprise"] {
            let account = CodexAccount(authType: "chatGPT", email: nil, planType: planType)

            XCTAssertEqual(account.tier, .business, planType)
        }
    }

    func testSnapshotShowsReportedFiveHourWindowRegardlessOfPlan() {
        let limit = CodexLimit(
            id: "codex",
            rawLimitName: nil,
            bucket: .codex,
            primary: CodexQuotaWindow(usedPercent: 20, windowDurationMinutes: 300, resetsAt: nil),
            secondary: nil
        )

        for planType in ["PLUS", "PRO", "Business", "unknown"] {
            let snapshot = CodexSnapshot(
                capturedAt: .distantPast,
                executablePath: "test",
                account: CodexAccount(authType: "chatGPT", email: nil, planType: planType),
                limits: [limit]
            )
            XCTAssertTrue(snapshot.showsFiveHourLimit, planType)
        }
    }

    func testSnapshotDoesNotInventFiveHourWindowWhenOnlyWeeklyIsReported() {
        let weekly = CodexLimit(
            id: "codex",
            rawLimitName: nil,
            bucket: .codex,
            primary: CodexQuotaWindow(usedPercent: 20, windowDurationMinutes: 10_080, resetsAt: nil),
            secondary: nil
        )

        for planType in ["PLUS", "PRO", "Business", "unknown"] {
            let snapshot = CodexSnapshot(
                capturedAt: .distantPast,
                executablePath: "test",
                account: CodexAccount(authType: "chatGPT", email: nil, planType: planType),
                limits: [weekly]
            )
            XCTAssertFalse(snapshot.showsFiveHourLimit, planType)
        }
    }

    func testTaggedSingleWindowIsNotMislabelledAsAnotherDuration() {
        let fiveHourOnly = CodexLimit(
            id: "codex",
            rawLimitName: nil,
            bucket: .codex,
            primary: CodexQuotaWindow(usedPercent: 20, windowDurationMinutes: 300, resetsAt: nil),
            secondary: nil
        )
        let weeklyOnly = CodexLimit(
            id: "codex",
            rawLimitName: nil,
            bucket: .codex,
            primary: CodexQuotaWindow(usedPercent: 40, windowDurationMinutes: 10_080, resetsAt: nil),
            secondary: nil
        )

        XCTAssertNotNil(fiveHourOnly.fiveHourWindow)
        XCTAssertNil(fiveHourOnly.weeklyWindow)
        XCTAssertNil(weeklyOnly.fiveHourWindow)
        XCTAssertNotNil(weeklyOnly.weeklyWindow)
    }
}

final class CodexAccountScopeTests: XCTestCase {
    private func scope(_ email: String, workspace accountID: String?) throws -> CodexAccountScope {
        try XCTUnwrap(CodexAccountScope(account: CodexAccount(
            authType: "chatGPT", email: email, planType: nil,
            workspaceHash: CodexAccountScope.workspaceHash(accountID: accountID)
        )))
    }

    func testEmailAndWorkspaceBothSeparateReadings() throws {
        let personal = try scope("person@example.invalid", workspace: "workspace-a")
        XCTAssertEqual(personal, try scope(" Person@Example.invalid ", workspace: "workspace-a"))
        XCTAssertNotEqual(personal, try scope("person@example.invalid", workspace: "workspace-b"))
        XCTAssertNotEqual(personal, try scope("colleague@example.invalid", workspace: "workspace-a"))
    }

    func testMissingWorkspaceKeepsTheMarkOfEarlierVersions() throws {
        let earlier = "7bebe967d3a0ca4750b0450e34128c9d"
        for accountID in [nil, ""] {
            let mark = try scope("person@example.invalid", workspace: accountID)
            XCTAssertEqual(mark.rawValue, earlier)
            XCTAssertNil(mark.legacyRawValue)
        }
        let withWorkspace = try scope("person@example.invalid", workspace: "workspace-a")
        XCTAssertNotEqual(withWorkspace.rawValue, earlier)
        XCTAssertEqual(withWorkspace.legacyRawValue, earlier)
    }

    func testEarlierMarkIsNotPartOfTheIdentityOrOfStoredData() throws {
        let mark = try scope("person@example.invalid", workspace: "workspace-a")
        let plain = CodexAccountScope(rawValue: mark.rawValue)
        XCTAssertEqual(mark, plain)
        XCTAssertEqual(Set([mark, plain]).count, 1)

        let data = try JSONEncoder().encode(mark)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? [String: String], ["rawValue": mark.rawValue])
        let decoded = try JSONDecoder().decode(CodexAccountScope.self, from: data)
        XCTAssertEqual(decoded, mark)
        XCTAssertNil(decoded.legacyRawValue)
    }

    /// The Mac helper computes the same value from the same identifier.
    func testWorkspaceHashHasTheFormTheHelperSends() {
        XCTAssertEqual(CodexAccountScope.workspaceHash(accountID: "workspace-a"), "79c248d4c686d49ce955eed69f7e7e48")
    }
}
