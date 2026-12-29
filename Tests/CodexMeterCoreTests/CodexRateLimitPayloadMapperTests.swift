import XCTest
@testable import CodexMeterCore

final class CodexRateLimitPayloadMapperTests: XCTestCase {
    func testQuotaSnapshotBuilderDropsEmptyLimitsAndSortsBuckets() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = CodexQuotaSnapshotBuilder.snapshot(
            capturedAt: now,
            executablePath: "/Helper/codexex-helper",
            account: CodexAccount(authType: "chatGPT", email: "user@example.com", planType: "PRO"),
            rawLimits: [
                CodexRawQuotaLimit(
                    id: "other-week",
                    rawLimitName: "Secondary",
                    primary: CodexRawQuotaWindow(
                        usedPercent: 66,
                        windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(60)
                    ),
                    secondary: nil,
                    credits: nil
                ),
                CodexRawQuotaLimit(
                    id: "empty",
                    rawLimitName: "Empty",
                    primary: nil,
                    secondary: nil,
                    credits: nil
                ),
                CodexRawQuotaLimit(
                    id: "codex-5h",
                    rawLimitName: "Codex",
                    primary: CodexRawQuotaWindow(
                        usedPercent: 12,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(120)
                    ),
                    secondary: nil,
                    credits: CodexCredits(hasCredits: true, unlimited: false, balance: "8.40")
                )
            ]
        )

        XCTAssertEqual(snapshot.limits.map(\.id), ["codex-5h", "other-week"])
        XCTAssertEqual(snapshot.codexLimit?.credits?.balance, "8.40")
        XCTAssertEqual(snapshot.limits.last?.weeklyWindow?.usedPercentText, "66%")
    }

    func testMapsWhamUsagePayloadIntoSnapshot() throws {
        let data = Data(
            """
            {
              "plan_type": "prolite",
              "rate_limit": {
                "primary_window": {
                  "used_percent": 13,
                  "limit_window_seconds": 18000,
                  "reset_at": 1777339200
                },
                "secondary_window": {
                  "used_percent": 70,
                  "limit_window_seconds": 604800,
                  "reset_at": 1777508400
                }
              },
              "credits": {
                "has_credits": true,
                "unlimited": false,
                "balance": "12.50"
              }
            }
            """.utf8
        )

        let capturedAt = Date(timeIntervalSince1970: 1_777_335_000)
        let snapshot = try CodexRateLimitPayloadMapper.snapshot(
            from: data,
            capturedAt: capturedAt,
            account: CodexAccount(authType: "chatGPT", email: "user@example.com", planType: nil)
        )

        XCTAssertEqual(snapshot.account.planType, "PROLITE")
        XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.usedPercentText, "13%")
        XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.usedPercentText, "70%")
        XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.resetsAt, Date(timeIntervalSince1970: 1_777_339_200))
        XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.resetsAt, Date(timeIntervalSince1970: 1_777_508_400))
        XCTAssertEqual(snapshot.codexLimit?.credits?.balance, "12.50")
        XCTAssertNil(snapshot.codexLimit?.usageBlock)
        XCTAssertEqual(snapshot.limits.count, 1)
    }

    func testMissingWeeklyPercentageDoesNotCreateFullHeadroom() throws {
        let data = Data("""
        {"rate_limit":{"secondary_window":{"limit_window_seconds":604800}}}
        """.utf8)
        let snapshot = try CodexRateLimitPayloadMapper.snapshot(
            from: data,
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
        )

        XCTAssertNil(snapshot.codexLimit?.weeklyWindow)
    }

    func testUnusablePercentagesDoNotDiscardValidSiblingOrCredits() throws {
        let invalidFields = ["", #""used_percent":null,"#, #""used_percent":"invalid","#,
                             #""used_percent":"NaN","#, #""used_percent":"Infinity","#,
                             #""used_percent":"-Infinity","#, #""used_percent":{},"#,
                             #""used_percent":-1,"#]
        for field in invalidFields {
            let data = Data("""
            {"rate_limit":{
              "primary_window":{"used_percent":13,"limit_window_seconds":18000},
              "secondary_window":{\(field)"limit_window_seconds":604800}
            },"credits":{"has_credits":true,"unlimited":false,"balance":"12.50"}}
            """.utf8)
            let snapshot = try CodexRateLimitPayloadMapper.snapshot(
                from: data,
                account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
            )

            XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.usedPercentText, "13%", field)
            XCTAssertNil(snapshot.codexLimit?.weeklyWindow, field)
            XCTAssertEqual(snapshot.codexLimit?.credits?.balance, "12.50", field)
        }
    }

    func testValidZeroAndFullPercentagesRemainRealReadings() throws {
        let data = Data("""
        {"rate_limit":{
          "primary_window":{"used_percent":100,"limit_window_seconds":18000},
          "secondary_window":{"used_percent":"0","limit_window_seconds":604800}
        }}
        """.utf8)
        let snapshot = try CodexRateLimitPayloadMapper.snapshot(
            from: data,
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
        )

        XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.percentText(.left), "0%")
        XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.percentText(.left), "100%")
    }

    func testResetTimeOutsideTheCalendarIsUnavailable() throws {
        for resetAt in ["1e300", "-1", "253402300800"] {
            let data = Data("""
            {"rate_limit":{"primary_window":{"used_percent":10,"limit_window_seconds":18000,"reset_at":\(resetAt)}}}
            """.utf8)
            let snapshot = try CodexRateLimitPayloadMapper.snapshot(
                from: data,
                account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
            )

            let window = try XCTUnwrap(snapshot.codexLimit?.fiveHourWindow)
            XCTAssertNil(window.resetsAt, resetAt)
            XCTAssertEqual(window.percentText(.left), "90%")
        }
    }

    private func mapped(_ json: String, account: CodexAccount? = nil) throws -> CodexSnapshot {
        try CodexRateLimitPayloadMapper.snapshot(
            from: Data(json.utf8),
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
            account: account ?? CodexAccount(authType: "chatGPT", email: nil, planType: nil)
        )
    }

    func testRelativeResetCountsFromTheCheckAndZeroMeansNotKnown() throws {
        let fixtures: [(String, TimeInterval?)] = [
            (#""reset_after_seconds":3600"#, 1_800_003_600),
            (#""reset_at":0,"reset_after_seconds":3600"#, 1_800_003_600),
            (#""reset_at":1800007200,"reset_after_seconds":3600"#, 1_800_007_200),
            (#""reset_at":0"#, nil),
            (#""reset_at":0,"reset_after_seconds":0"#, nil),
        ]
        for (reset, expected) in fixtures {
            let snapshot = try mapped(
                "{\"rate_limit\":{\"primary_window\":{\"used_percent\":10,\"limit_window_seconds\":18000,\(reset)}}}"
            )
            let window = try XCTUnwrap(snapshot.codexLimit?.fiveHourWindow, reset)
            XCTAssertEqual(window.resetsAt, expected.map(Date.init(timeIntervalSince1970:)), reset)
        }
    }

    func testAWeeklyOnlyReplyGivesOneWindowWithTheResetItReports() throws {
        let account = CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: "pro")
        func reply(used: Int, resetAt: Int, secondary: String) throws -> CodexSnapshot {
            try mapped(
                "{\"rate_limit\":{\"primary_window\":{\"used_percent\":\(used),\"limit_window_seconds\":604800,"
                    + "\"reset_at\":\(resetAt)}\(secondary)}}",
                account: account
            )
        }
        for secondary in [#","secondary_window":null"#, ""] {
            for (used, resetAt) in [(80, 1_800_259_200), (3, 1_800_604_800)] {
                let snapshot = try reply(used: used, resetAt: resetAt, secondary: secondary)
                let limit = try XCTUnwrap(snapshot.codexLimit)
                XCTAssertEqual(snapshot.limits.count, 1)
                XCTAssertNil(limit.fiveHourWindow, secondary)
                XCTAssertFalse(snapshot.showsFiveHourLimit, secondary)
                XCTAssertEqual(limit.resolvedPeriods.entries.map(\.period), [.weekly], secondary)
                XCTAssertEqual(limit.weeklyWindow?.usedPercent, Double(used), secondary)
                XCTAssertEqual(limit.weeklyWindow?.resetsAt, Date(timeIntervalSince1970: TimeInterval(resetAt)), secondary)
            }
        }
    }

    func testReplyNamesTheCurrentPlanAndTheWorkspaceIsKept() throws {
        let account = CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: "plus", workspaceHash: "abc")
        for (reply, plan) in [(#"{"plan_type":"pro"}"#, "PRO"), (#"{"plan_type":"unknown"}"#, "plus"), ("{}", "plus")] {
            let snapshot = try mapped(reply, account: account)
            XCTAssertEqual(snapshot.account.planType, plan, reply)
            XCTAssertEqual(snapshot.account.workspaceHash, "abc", reply)
        }
    }

    func testAReplyWithoutAPlanNameKeepsTheSavedPlanAndIdentity() throws {
        let saved = CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: "plus", workspaceHash: "abc")
        for missing in ["null", #""""#, #"" \t\n ""#, #""___""#, #""-""#, #""unknown""#, #""Unknown""#, #""UNKNOWN""#,
                        #"" unknown ""#, #""_unknown_""#] {
            let snapshot = try mapped("{\"plan_type\":\(missing)}", account: saved)
            XCTAssertEqual(snapshot.account, saved, missing)
            XCTAssertEqual(snapshot.account.displayPlan, "Plus", missing)
        }
        for (named, plan) in [("pro", "PRO"), ("some_new_plan", "SOME_NEW_PLAN"), ("unknown_plan", "UNKNOWN_PLAN")] {
            let snapshot = try mapped("{\"plan_type\":\"\(named)\"}", account: saved)
            XCTAssertEqual(
                snapshot.account,
                CodexAccount(authType: "chatGPT", email: "person@example.invalid", planType: plan, workspaceHash: "abc"),
                named
            )
        }
    }

    func testPartOfAnUnexpectedTypeDoesNotDiscardTheWindows() throws {
        for part in [#""credits":[]"#, #""credits":"12.50""#, #""plan_type":7"#, #""spend_control":true"#,
                     #""rate_limit_reached_type":[]"#] {
            let snapshot = try mapped(
                "{\"rate_limit\":{\"primary_window\":{\"used_percent\":13,\"limit_window_seconds\":18000}},\(part)}"
            )
            XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.usedPercent, 13, part)
        }
        let sibling = try mapped(
            #"{"rate_limit":{"primary_window":[],"secondary_window":{"used_percent":37,"limit_window_seconds":604800}}}"#
        )
        XCTAssertNil(sibling.codexLimit?.fiveHourWindow)
        XCTAssertEqual(sibling.codexLimit?.weeklyWindow?.usedPercent, 37)
        XCTAssertThrowsError(try mapped(#"{"rate_limit":[]}"#), "Without the windows the reply is unreadable, not empty")
    }

    func testReportedBlockIsKeptBesideWindowsWithAllowanceLeft() throws {
        let fixtures: [(String, CodexUsageBlock?)] = [
            (#""rate_limit_reached_type":{"type":"rate_limit_reached"}"#, .rateLimit),
            (#""rate_limit_reached_type":{"type":"workspace_owner_credits_depleted"}"#, .workspaceCredits),
            (#""rate_limit_reached_type":{"type":"workspace_member_credits_depleted"}"#, .workspaceCredits),
            (#""rate_limit_reached_type":{"type":"workspace_owner_usage_limit_reached"}"#, .workspaceLimit),
            (#""rate_limit_reached_type":{"type":"workspace_member_usage_limit_reached"},"spend_control":{"reached":true}"#,
             .workspaceLimit),
            (#""rate_limit_reached_type":null,"spend_control":{"reached":true}"#, .spendLimit),
            (#""rate_limit_reached_type":{"type":"something_new"}"#, nil),
            (#""spend_control":{"reached":false}"#, nil),
        ]
        for (fields, block) in fixtures {
            let snapshot = try mapped(
                "{\"rate_limit\":{\"primary_window\":{\"used_percent\":0,\"limit_window_seconds\":18000}},\(fields)}"
            )
            XCTAssertEqual(snapshot.codexLimit?.usageBlock, block, fields)
            XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.usedPercent, 0, fields)
        }
    }

    func testCreditOnlyPayloadKeepsCredits() throws {
        let data = Data("""
        {"credits":{"has_credits":true,"unlimited":false,"balance":"8.40"}}
        """.utf8)
        let snapshot = try CodexRateLimitPayloadMapper.snapshot(
            from: data,
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
        )

        XCTAssertEqual(snapshot.codexLimit?.credits?.balance, "8.40")
        XCTAssertNil(snapshot.codexLimit?.primary)
        XCTAssertNil(snapshot.codexLimit?.secondary)
    }

    func testRejectedTaggedWindowDoesNotClassifyUntaggedSibling() throws {
        let fixtures = [
            #"{"primary_window":{"used_percent":0},"secondary_window":{"limit_window_seconds":604800}}"#,
            #"{"primary_window":{"limit_window_seconds":18000},"secondary_window":{"used_percent":0}}"#
        ]
        for (index, fixture) in fixtures.enumerated() {
            let snapshot = try CodexRateLimitPayloadMapper.snapshot(
                from: Data("{\"rate_limit\":\(fixture)}".utf8),
                account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
            )
            let retained = index == 0 ? snapshot.codexLimit?.primary : snapshot.codexLimit?.secondary
            XCTAssertEqual(retained?.usedPercent, 0)
            XCTAssertNil(retained?.windowDurationMinutes)
            XCTAssertNil(snapshot.codexLimit?.fiveHourWindow)
            XCTAssertNil(snapshot.codexLimit?.weeklyWindow)
            // The valid zero reading stays available once, with its period unknown.
            XCTAssertEqual(snapshot.codexLimit?.unknownPeriodWindow?.usedPercent, 0)
        }
    }

    func testRejectedUntaggedWindowDoesNotBorrowOtherPosition() throws {
        let fixtures = [
            (#"{"primary_window":{"used_percent":23},"secondary_window":{}}"#, true),
            (#"{"primary_window":{},"secondary_window":{"used_percent":37}}"#, false)
        ]
        for (fixture, primaryValid) in fixtures {
            let snapshot = try CodexRateLimitPayloadMapper.snapshot(
                from: Data("{\"rate_limit\":\(fixture)}".utf8),
                account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
            )
            XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.usedPercent, primaryValid ? 23 : nil)
            XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.usedPercent, primaryValid ? nil : 37)
        }
    }

    func testARejectedOrUnreadableWindowIsRecordedWithoutPlacingItsPartner() throws {
        for partner in [#"{}"#, #"{"used_percent":null}"#, #"{"reset_at":1800345600}"#, "[]", #""soon""#] {
            for (length, isTagged) in [(#","limit_window_seconds":604800"#, true), ("", false)] {
                // Two readable windows without a length are placed by position; see the test above.
                if isTagged == false, partner.hasPrefix("{") { continue }
                let limit = try XCTUnwrap(CodexRateLimitPayloadMapper.snapshot(
                    from: Data("{\"rate_limit\":{\"primary_window\":{\"used_percent\":37\(length)},\"secondary_window\":\(partner)}}".utf8),
                    account: CodexAccount(authType: "chatgpt", email: nil, planType: "PLUS")
                ).codexLimit)
                XCTAssertEqual(limit.untaggedWindowFallback, .disabled, partner)
                XCTAssertNil(limit.fiveHourWindow, partner)
                XCTAssertEqual(limit.weeklyWindow?.usedPercent, isTagged ? 37 : nil, partner)
                XCTAssertEqual(limit.unknownPeriodWindow?.usedPercent, isTagged ? nil : 37, partner)
            }
        }
    }

    func testValidUntaggedWindowsResolveOncePositionalOnlyWhenPaired() throws {
        // Intentional change from the old legacy fallback: a lone untagged reading is no longer
        // both five-hour and weekly; it resolves once with its period unknown.
        let lone = try CodexRateLimitPayloadMapper.snapshot(
            from: Data(#"{"rate_limit":{"primary_window":{"used_percent":23}}}"#.utf8),
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
        )
        XCTAssertNil(lone.codexLimit?.fiveHourWindow)
        XCTAssertNil(lone.codexLimit?.weeklyWindow)
        XCTAssertEqual(lone.codexLimit?.unknownPeriodWindow?.usedPercent, 23)

        // Two untagged windows keep reliable positional evidence.
        let pair = try CodexRateLimitPayloadMapper.snapshot(
            from: Data(#"{"rate_limit":{"primary_window":{"used_percent":23},"secondary_window":{"used_percent":37}}}"#.utf8),
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil)
        )
        XCTAssertEqual(pair.codexLimit?.fiveHourWindow?.usedPercent, 23)
        XCTAssertEqual(pair.codexLimit?.weeklyWindow?.usedPercent, 37)
        XCTAssertNil(pair.codexLimit?.unknownPeriodWindow)
    }

    func testLegacyCodexLimitDecodesWithoutFallbackPolicy() throws {
        let data = Data(#"{"id":"codex","bucket":"codex","primary":{"usedPercent":23}}"#.utf8)
        let limit = try JSONDecoder().decode(CodexLimit.self, from: data)

        XCTAssertNil(limit.untaggedWindowFallback)
        XCTAssertNil(limit.fiveHourWindow)
        XCTAssertNil(limit.weeklyWindow)
        XCTAssertEqual(limit.unknownPeriodWindow?.usedPercent, 23)
    }
}
