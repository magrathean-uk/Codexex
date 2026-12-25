import XCTest
@testable import CodexMeterCore

final class CodexAccountTierTests: XCTestCase {
    func testPlusIsDisplayed() {
        let account = CodexAccount(authType: "chatGPT", email: "plus@example.com", planType: " plus ")

        XCTAssertEqual(account.tier, .plus)
        XCTAssertEqual(account.displayPlan, "Plus")
    }

    func testProIsDisplayed() {
        let account = CodexAccount(authType: "chatGPT", email: "pro@example.com", planType: "Pro")

        XCTAssertEqual(account.tier, .pro)
        XCTAssertEqual(account.displayPlan, "Pro 200")
    }

    func testBusinessVariantsAreDisplayed() {
        for planType in ["Business", "Team", "self_serve_business_usage_based", "Enterprise"] {
            let account = CodexAccount(authType: "chatGPT", email: nil, planType: planType)

            XCTAssertEqual(account.tier, .business, planType)
        }
    }

    func testEveryPlanHasTheSameLabelAndTierInBothSpellings() {
        let cases: [(server: String, helper: String, label: String, tier: CodexAccountTier)] = [
            ("free", "Free", "Free", .other),
            ("go", "Go", "Go", .other),
            ("plus", "Plus", "Plus", .plus),
            ("prolite", "ProLite", "Pro 100", .pro),
            ("pro", "Pro", "Pro 200", .pro),
            ("promax", "ProMax", "Pro 500", .pro),
            ("team", "Team", "Business", .business),
            ("self_serve_business_usage_based", "SelfServeBusinessUsageBased", "Business", .business),
            ("self_serve_business_prolite", "SelfServeBusinessProLite", "Business Premium", .business),
            ("business", "Business", "Enterprise", .business),
            ("enterprise", "Enterprise", "Enterprise", .business),
            ("ent26", "Ent26", "Enterprise", .business),
            // The sign-in token may use these two older names.
            ("hc", "Enterprise", "Enterprise", .business),
            ("education", "Edu", "Edu", .business),
            ("enterprise_cbp_usage_based", "EnterpriseCbpUsageBased", "Enterprise", .business),
            ("enterprise_cbp_automation", "EnterpriseCbpAutomation", "Enterprise (Automation)", .business),
            ("hc_consumption", "HcConsumption", "Enterprise", .business),
            ("law", "Law", "Enterprise", .business),
            ("finserv", "Finserv", "Enterprise", .business),
            ("edu", "Edu", "Edu", .business),
            ("edu_plus", "EduPlus", "Edu Plus", .business),
            ("edu_pro", "EduPro", "Edu Pro", .business),
            ("sci", "Sci", "Academic Researchers", .business),
            ("sci_plus", "SciPlus", "Academic Researchers Plus", .business)
        ]

        for plan in cases {
            for planType in [plan.server, plan.server.uppercased(), plan.helper] {
                let account = CodexAccount(authType: "chatGPT", email: nil, planType: planType)

                XCTAssertEqual(account.displayPlan, plan.label, planType)
                XCTAssertEqual(account.tier, plan.tier, planType)
                XCTAssertEqual(account.planType, planType)
            }
        }
    }

    func testUnknownPlanReadsAsWordsAndHasNoKnownTier() {
        let cases = [
            ("SOME_NEW_PLAN", "Some new plan"),
            ("SomeNewPlan", "Some new plan"),
            ("some_new_plan", "Some new plan"),
            (" some-new \t\n plan ", "Some new plan"),
            ("XMLPlan", "Xml plan"),
            ("education_partner", "Education partner"),
            ("entirely_new", "Entirely new"),
            ("pro_ultra", "Pro ultra"),
            (String(repeating: "a", count: 60), "A" + String(repeating: "a", count: 39)),
            (String(repeating: "a", count: 39) + "_b", "A" + String(repeating: "a", count: 38))
        ]

        for (planType, label) in cases {
            let account = CodexAccount(authType: "chatGPT", email: nil, planType: planType)

            XCTAssertEqual(account.displayPlan, label, planType)
            XCTAssertEqual(account.tier, .other, planType)
        }
    }

    func testMissingPlanHasNoLabel() {
        for planType in [nil, "", "  \n ", "___", "unknown", "Unknown", "UNKNOWN"] {
            let account = CodexAccount(authType: "chatGPT", email: nil, planType: planType)

            XCTAssertNil(account.displayPlan, planType ?? "nil")
            XCTAssertEqual(account.tier, .other, planType ?? "nil")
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
