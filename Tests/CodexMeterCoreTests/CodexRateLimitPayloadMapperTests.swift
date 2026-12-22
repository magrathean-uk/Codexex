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
        XCTAssertEqual(snapshot.codexLimit?.credits?.balance, "12.50")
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
                             #""used_percent":"-Infinity","#, #""used_percent":{},"#]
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

        XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.remainingPercentText, "0%")
        XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.remainingPercentText, "100%")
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
            XCTAssertEqual(window.remainingPercentText, "90%")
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
