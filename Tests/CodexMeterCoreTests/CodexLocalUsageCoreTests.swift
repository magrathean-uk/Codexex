import Darwin
import XCTest
@testable import CodexMeterCore

final class CodexLocalUsageCoreTests: XCTestCase {
    func testUnknownCoverageDoesNotClaimAnEmptyOrCompleteIndex() {
        XCTAssertFalse(CodexLocalUsageCoverage.unknown.isKnown)
        XCTAssertFalse(CodexLocalUsageCoverage.unknown.isSelectedSetIndexed)
        XCTAssertFalse(CodexLocalUsageCoverage.unknown.isComplete)
        XCTAssertEqual(CodexLocalUsageCoverage.unknown.label, "Coverage unavailable")

        let knownEmpty = CodexLocalUsageCoverage(
            indexedFileCount: 0,
            selectedFileCount: 0,
            discoveredFileCount: 0,
            bytesRead: 0
        )
        XCTAssertTrue(knownEmpty.isComplete)
        XCTAssertEqual(knownEmpty.label, "No session files")
    }

    func testCoverageDecodesOlderPayloadWithoutClaimingOmittedRows() throws {
        let decoded = try JSONDecoder().decode(
            CodexLocalUsageCoverage.self,
            from: Data("{\"isKnown\":true,\"indexedFileCount\":1,\"selectedFileCount\":2,\"discoveredFileCount\":3,\"bytesRead\":4}".utf8)
        )

        XCTAssertEqual(decoded.retainedEntryCount, 0)
        XCTAssertEqual(decoded.omittedEntryCount, 0)
        XCTAssertEqual(decoded.label, "Indexing 1 of latest 2 files")
        XCTAssertFalse(decoded.hasUnlistedFolder)
    }

    func testCoverageWithAnUnlistedFolderIsNeverComplete() {
        func coverage(indexed: Int, selected: Int, discovered: Int) -> CodexLocalUsageCoverage {
            CodexLocalUsageCoverage(
                indexedFileCount: indexed,
                selectedFileCount: selected,
                discoveredFileCount: discovered,
                bytesRead: 0,
                hasUnlistedFolder: true
            )
        }
        for (coverage, label) in [
            (coverage(indexed: 1, selected: 1, discovered: 1), "1 file · a folder could not be read"),
            (coverage(indexed: 3, selected: 3, discovered: 3), "3 files · a folder could not be read"),
            (coverage(indexed: 2, selected: 2, discovered: 3), "Latest 2 of 3 files · a folder could not be read"),
            (coverage(indexed: 1, selected: 2, discovered: 3), "Indexing 1 of latest 2 files · a folder could not be read")
        ] {
            XCTAssertFalse(coverage.isComplete)
            XCTAssertEqual(coverage.label, label)
        }
    }

    func testParserExtractsTokenCountEntriesWithProjectAndModelContext() throws {
        let payload = """
        {"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"session-1","cwd":"/Users/me/App"}}
        {"timestamp":"2026-05-06T09:01:00.000Z","type":"turn_context","payload":{"turn_id":"turn-1","cwd":"/Users/me/App","model":"gpt-5.1-codex-max"}}
        {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1200,"cached_input_tokens":800,"output_tokens":300,"reasoning_output_tokens":40,"total_tokens":1500},"model_context_window":1000000}},"rate_limits":{"primary":{"used_percent":22.5,"window_minutes":300,"resets_at":1778079600},"secondary":{"used_percent":41.0,"window_minutes":10080,"resets_at":1778684400},"plan_type":"pro"}}
        """

        let entries = try CodexLocalUsageTranscriptParser.entries(
            from: Data(payload.utf8),
            sourcePath: "/Users/me/.codex/sessions/2026/05/06/rollout-1.jsonl"
        )

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].sessionID, "session-1")
        XCTAssertEqual(entries[0].turnID, "turn-1")
        XCTAssertEqual(entries[0].projectPath, "/Users/me/App")
        XCTAssertEqual(entries[0].model, "gpt-5.1-codex-max")
        XCTAssertEqual(entries[0].tokens.totalTokens, 1_500)
        XCTAssertEqual(entries[0].tokens.cachedInputTokens, 800)
        XCTAssertEqual(entries[0].tokens.reasoningOutputTokens, 40)
        XCTAssertEqual(entries[0].rateLimits?.primary?.usedPercent, 22.5)
        XCTAssertEqual(entries[0].rateLimits?.primary?.resetsAt, Date(timeIntervalSince1970: 1_778_079_600))
        XCTAssertEqual(entries[0].rateLimits?.secondary?.windowMinutes, 10_080)
        XCTAssertEqual(entries[0].rateLimits?.contextWindowPercent ?? -1, 0.15, accuracy: 0.001)
    }

    func testExtremeTranscriptCountersSaturateInsteadOfOverflowing() throws {
        let maximum = Int.max
        let payload = Data("""
        {"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"session-1"}}
        {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\(maximum),"cached_input_tokens":\(maximum),"output_tokens":\(maximum),"reasoning_output_tokens":\(maximum)}}}}
        """.utf8)
        let parsed = try CodexLocalUsageTranscriptParser.entries(
            from: payload,
            sourcePath: "/tmp/extreme.jsonl"
        )
        let parsedEntry = try XCTUnwrap(parsed.first)
        XCTAssertEqual(parsedEntry.tokens.totalTokens, .max)

        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let entries = [
            entry(id: "one", timestamp: now, sessionID: "same", project: nil, model: "test", total: .max, cached: .max, output: .max, commandCount: .max),
            entry(id: "two", timestamp: now, sessionID: "same", project: nil, model: "test", total: .max, cached: .max, output: .max, commandCount: .max)
        ]
        let summary = CodexLocalUsageAggregator.snapshot(
            entries: entries,
            dataPath: "/tmp",
            capturedAt: now
        )

        XCTAssertEqual(summary.total.totalTokens, .max)
        XCTAssertEqual(summary.sessions.first?.tokens.totalTokens, .max)
        XCTAssertEqual(summary.sessions.first?.commandCount, .max)

        var state = CodexLocalUsageParserState(
            turnID: "turn-max",
            currentTurnCommandCount: .max
        )
        _ = CodexLocalUsageTranscriptParser.consume(
            lineData: Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"exec_command_end\",\"turn_id\":\"turn-max\"}}".utf8),
            sourcePath: "/tmp/extreme.jsonl",
            state: &state
        )
        XCTAssertEqual(state.currentTurnCommandCount, .max)
    }

    func testContextWindowPercentUsesNormalizedTokenTotalWhenRawTotalIsMissing() throws {
        let parsed = try CodexLocalUsageTranscriptParser.entries(
            from: Data("""
            {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":300,"output_tokens":200},"model_context_window":1000}}}
            """.utf8),
            sourcePath: "/tmp/context-window.jsonl"
        )

        XCTAssertEqual(parsed.first?.tokens.totalTokens, 500)
        XCTAssertEqual(parsed.first?.rateLimits?.contextWindowPercent ?? -1, 50, accuracy: 0.001)
    }

    func testMissingLimitPercentageIsNotZeroUsageAfterTheIndexIsReadAgain() async throws {
        let windows: [(json: String, usedPercent: Double?)] = [
            (#"{"window_minutes":300,"resets_at":1778079600}"#, nil),
            (#"{"used_percent":null,"window_minutes":300,"resets_at":1778079600}"#, nil),
            (#"{"used_percent":0,"window_minutes":300,"resets_at":1778079600}"#, 0),
            (#"{"used_percent":100,"window_minutes":300,"resets_at":1778079600}"#, 100)
        ]
        let rows = windows.enumerated().map { index, window in
            #"{"timestamp":"2026-05-06T09:0\#(index):00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":50,"output_tokens":0,"total_tokens":50},"model_context_window":100},"rate_limits":{"primary":\#(window.json)}}}"#
        }
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageMissingPercentage")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data(rows.joined(separator: "\n").utf8).write(to: sessions.appending(path: "session.jsonl"))
        let indexURL = root.appending(path: "index.json")
        _ = try await CodexLocalUsageIndexStore(fileURL: indexURL).summary(in: sessions)

        let reloaded = await CodexLocalUsageIndexStore(fileURL: indexURL).load()
        let limits = try XCTUnwrap(reloaded).entries.map(\.rateLimits)
        XCTAssertEqual(limits.map { $0?.primary?.usedPercent }, windows.map(\.usedPercent))
        // The rest of the window and the context do not depend on the percentage.
        XCTAssertEqual(limits.map { $0?.primary?.windowMinutes }, [300, 300, 300, 300])
        XCTAssertEqual(
            limits.map { $0?.primary?.resetsAt },
            Array(repeating: Date(timeIntervalSince1970: 1_778_079_600), count: 4)
        )
        XCTAssertEqual(limits.map { $0?.contextWindowPercent }, [50, 50, 50, 50])
    }

    func testZeroThatVersion7StoredForAMissingPercentageIsReadAgain() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageStoredZero")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let row = #"{"timestamp":"2026-05-06T09:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":50}},"rate_limits":{"primary":{"window_minutes":300}}}}"#
        try Data(row.utf8).write(to: sessions.appending(path: "session.jsonl"))
        let current = try CodexLocalUsageDirectoryReader.incrementalSummary(in: sessions, previous: nil).index
        // The same scan as version 7 saved it. The number stays 7 when the current version moves on.
        let stored = CodexLocalUsageIndexSnapshot(
            version: 7,
            capturedAt: current.capturedAt,
            rootPath: sessions.path,
            files: current.files,
            parserStates: current.parserStates,
            entries: current.entries.map {
                CodexLocalUsageEntry(
                    id: $0.id, timestamp: $0.timestamp, sessionID: $0.sessionID, turnID: $0.turnID,
                    projectPath: $0.projectPath, model: $0.model, tokens: $0.tokens, sourcePath: $0.sourcePath,
                    commandCount: $0.commandCount,
                    rateLimits: CodexLocalRateLimits(
                        primary: CodexLocalRateLimitWindow(usedPercent: 0, windowMinutes: 300, resetsAt: nil),
                        secondary: nil, planType: nil
                    ),
                    cumulativeTotalTokens: $0.cumulativeTotalTokens
                )
            }
        )
        let indexURL = root.appending(path: "index.json")
        try await CodexLocalUsageIndexStore(fileURL: indexURL).save(stored)

        let store = CodexLocalUsageIndexStore(fileURL: indexURL)
        _ = try await store.summary(in: sessions)
        let window = await store.load()?.entries.first?.rateLimits?.primary
        XCTAssertEqual(window?.windowMinutes, 300)
        XCTAssertNil(window?.usedPercent)
    }

    func testForkedSessionKeepsItsOwnHeader() throws {
        let entries = try CodexLocalUsageTranscriptParser.entries(
            from: Data("""
            {"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"fork","cwd":"/Users/me/Fork"}}
            {"timestamp":"2026-05-06T08:00:00.000Z","type":"session_meta","payload":{"id":"parent","cwd":"/Users/me/Parent"}}
            {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":42}}}}
            """.utf8),
            sourcePath: "/tmp/fork.jsonl"
        )

        XCTAssertEqual(entries.map(\.sessionID), ["fork"])
        XCTAssertEqual(entries.map(\.projectPath), ["/Users/me/Fork"])
    }

    func testCommandsCountOnceAndDoNotMoveTheTurnToAnotherProject() throws {
        let command = #"{"type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/Users/me/App/Helper"}}"#
        let tokens = #"{"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":42}}}}"#
        let entries = try CodexLocalUsageTranscriptParser.entries(
            from: Data([
                #"{"type":"turn_context","payload":{"turn_id":"turn-1","cwd":"/Users/me/App"}}"#,
                command, tokens, command, command, tokens, tokens
            ].joined(separator: "\n").utf8),
            sourcePath: "/tmp/commands.jsonl"
        )

        XCTAssertEqual(entries.map(\.commandCount), [1, 2, 0])
        XCTAssertEqual(Set(entries.map(\.projectPath)), ["/Users/me/App"])
    }

    func testContextEstimateAfterCompactionIsNotCountedAsUsage() throws {
        let entries = try CodexLocalUsageTranscriptParser.entries(
            from: Data("""
            {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":900,"cached_input_tokens":0,"output_tokens":100,"reasoning_output_tokens":0,"total_tokens":1000},"model_context_window":10000}}}
            {"timestamp":"2026-05-06T09:02:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":2500},"model_context_window":10000}}}
            """.utf8),
            sourcePath: "/tmp/compaction.jsonl"
        )

        XCTAssertEqual(entries.map(\.tokens.totalTokens), [1_000, 0])
        XCTAssertEqual(entries.last?.rateLimits?.contextWindowPercent ?? -1, 25, accuracy: 0.001)
    }

    func testRepeatedTokenRowCountsOnceButTheRowAfterACompactionStays() throws {
        let entries = try CodexLocalUsageTranscriptParser.entries(
            from: Data([
                tokenRow(last: 100, cumulative: 100),
                tokenRow(last: 50, cumulative: 150),
                tokenRow(last: 50, cumulative: 150),
                #"{"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0,"total_tokens":25},"total_token_usage":{"total_tokens":150},"model_context_window":100}}}"#,
                // The total can fall back; the request behind it is still a new one.
                tokenRow(last: 50, cumulative: 120)
            ].joined(separator: "\n").utf8),
            sourcePath: "/tmp/repeated.jsonl"
        )

        XCTAssertEqual(entries.map(\.tokens.totalTokens), [100, 50, 0, 50])
        XCTAssertEqual(entries[2].rateLimits?.contextWindowPercent, 25)
    }

    func testOnlyARealRunningTotalMarksARowAsRepeated() throws {
        // The JSON of `total_token_usage` in both rows, nil when absent, and whether the second is a repeat.
        let cases: [(first: String?, second: String?, isRepeated: Bool)] = [
            (nil, nil, false),
            ("null", "null", false),
            ("{}", "{}", false),
            (#"{"input_tokens":11}"#, #"{"input_tokens":11}"#, false),
            (#"{"cached_input_tokens":5}"#, #"{"cached_input_tokens":5}"#, false),
            (#"{"total_tokens":0}"#, #"{"total_tokens":0}"#, false),
            (#"{"total_tokens":28}"#, #"{"total_tokens":11}"#, false),
            (#"{"total_tokens":28}"#, "{}", false),
            ("{}", #"{"total_tokens":28}"#, false),
            (#"{"total_tokens":28}"#, #"{"total_tokens":28}"#, true),
            (#"{"input_tokens":20,"output_tokens":8}"#, #"{"total_tokens":28}"#, true)
        ]
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageTotals")
        defer { try? FileManager.default.removeItem(at: root) }
        for (index, testCase) in cases.enumerated() {
            let rows = [(11, testCase.first), (17, testCase.second)].enumerated().map { second, row in
                usageRow(second: second, tokens: row.0, info: row.1.map { #","total_token_usage":\#($0)"# } ?? "")
            }
            let expected = testCase.isRepeated ? 11 : 28
            let message = "\(testCase)"
            let entries = try CodexLocalUsageTranscriptParser.entries(
                from: Data(rows.joined(separator: "\n").utf8),
                sourcePath: "/tmp/totals.jsonl"
            )
            XCTAssertEqual(entries.map(\.tokens.totalTokens).reduce(0, +), expected, message)

            // The same rows, with the parser state saved and loaded between them.
            let folder = root.appending(path: "\(index)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "session.jsonl")
            try Data((rows[0] + "\n").utf8).write(to: file)
            let first = try CodexLocalUsageDirectoryReader.incrementalSummary(in: folder, previous: nil)
            try append(rows[1] + "\n", to: file)
            let second = try CodexLocalUsageDirectoryReader.incrementalSummary(
                in: folder,
                previous: relaunched(first.index)
            )
            XCTAssertEqual(second.summary.total.totalTokens, expected, message)
        }
    }

    func testIndexWithInventedZeroTotalsIsBuiltAgain() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageInventedZero")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let rows = [11, 17].map { usageRow(second: $0, tokens: $0, info: #","total_token_usage":{}"#) + "\n" }
        try Data(rows.joined().utf8).write(to: sessions.appending(path: "session.jsonl"))
        let current = try CodexLocalUsageDirectoryReader.incrementalSummary(in: sessions, previous: nil).index
        // Version 7 took the second row for a repeat of the first one, and saved a total of zero.
        let version7 = CodexLocalUsageIndexSnapshot(
            version: 7,
            capturedAt: current.capturedAt,
            rootPath: sessions.path,
            files: current.files,
            parserStates: current.parserStates.mapValues {
                var state = $0
                state.cumulativeTotalTokens = 0
                return state
            },
            entries: Array(current.entries.prefix(1))
        )
        let indexURL = root.appending(path: "index.json")
        try await CodexLocalUsageIndexStore(fileURL: indexURL).save(version7)

        let summary = try await CodexLocalUsageIndexStore(fileURL: indexURL).summary(in: sessions)

        XCTAssertEqual(summary.total.totalTokens, 28)
    }

    func testUnreadableLimitsDoNotHideTheUsageOfTheirRow() throws {
        let good = #"{"primary":{"used_percent":40,"window_minutes":300,"resets_at":1778079600},"plan_type":"pro"}"#
        // Each of them stands in the payload and next to it.
        let unreadable = [
            #"{"primary":{"used_percent":"40","window_minutes":300}}"#,
            #"{"primary":{"used_percent":{}},"secondary":[],"plan_type":7}"#,
            #"{"primary":"full"}"#,
            #""none""#,
            "[1]",
            "7"
        ]
        for limits in unreadable {
            for isInPayload in [true, false] {
                func row(_ second: Int, _ tokens: Int, _ limits: String) -> String {
                    usageRow(
                        second: second,
                        tokens: tokens,
                        info: #","model_context_window":100"#,
                        payload: isInPayload ? #","rate_limits":\#(limits)"# : "",
                        line: isInPayload ? "" : #","rate_limits":\#(limits)"#
                    )
                }
                let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageLimits")
                defer { try? FileManager.default.removeItem(at: root) }
                let file = root.appending(path: "session.jsonl")
                try Data([
                    #"{"type":"session_meta","payload":{"id":"session-1","cwd":"/Users/me/App"},"rate_limits":\#(limits)}"#,
                    #"{"type":"turn_context","payload":{"turn_id":"turn-1","model":"model-1","rate_limits":\#(limits)}}"#,
                    row(1, 11, good),
                    #"{"type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1"},"rate_limits":\#(limits)}"#,
                    row(2, 17, limits)
                ].map { $0 + "\n" }.joined().utf8).write(to: file)
                let first = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)
                try append(row(3, 23, good) + "\n", to: file)
                let result = try CodexLocalUsageDirectoryReader.incrementalSummary(
                    in: root,
                    previous: relaunched(first.index)
                )

                let message = "\(limits), in the payload: \(isInPayload)"
                let entries = result.index.entries
                XCTAssertEqual(result.summary.total.totalTokens, 51, message)
                XCTAssertEqual(entries.map(\.tokens.totalTokens), [11, 17, 23], message)
                XCTAssertEqual(entries.map(\.commandCount), [0, 1, 0], message)
                XCTAssertEqual(entries.map { $0.rateLimits?.contextWindowPercent }, [11, 17, 23], message)
                XCTAssertEqual(Set(entries.map(\.sessionID)), ["session-1"], message)
                XCTAssertEqual(Set(entries.map(\.projectPath)), ["/Users/me/App"], message)
                XCTAssertEqual(Set(entries.map(\.model)), ["model-1"], message)
                // An unreadable limit is unavailable, which is not the same as nothing used.
                XCTAssertEqual(entries.map { $0.rateLimits?.primary?.usedPercent }, [40, nil, 40], message)
                XCTAssertNil(entries[1].rateLimits?.primary, message)
                XCTAssertNil(entries[1].rateLimits?.secondary, message)
                XCTAssertNil(entries[1].rateLimits?.planType, message)
            }
        }
    }

    func testInvalidDescriptiveFieldsDoNotHideTheUsageOfTheirRow() throws {
        // A row with every field readable stands before the row with the invalid ones.
        let good = usageRow(
            second: 1,
            tokens: 11,
            info: #","model_context_window":100"#,
            payload: #","turn_id":"turn-1","session_id":"session-1","cwd":"/Users/me/App","model":"model-1""#
        )
        for invalid in ["7", "true", "{}", "[]", #""wide""#, "1.5"] {
            // A string is a valid name, and a whole number is a valid window.
            let name = invalid.hasPrefix("\"") ? "7" : invalid
            let window = invalid == "7" ? "false" : invalid
            let rows = [
                #"{"type":"session_meta","payload":{"id":\#(name),"forked_from_id":\#(name),"cwd":\#(name)}}"#,
                #"{"type":"turn_context","payload":{"type":\#(name),"turn_id":\#(name),"cwd":\#(name),"model":\#(name)}}"#,
                good,
                usageRow(
                    second: 2,
                    tokens: 17,
                    info: #","model_context_window":\#(window)"#,
                    payload: #","turn_id":\#(name),"session_id":\#(name),"cwd":\#(name),"model":\#(name)"#
                )
            ]

            let entries = try CodexLocalUsageTranscriptParser.entries(
                from: Data(rows.joined(separator: "\n").utf8),
                sourcePath: "/tmp/invalid.jsonl"
            )

            XCTAssertEqual(entries.map(\.tokens.totalTokens), [11, 17], invalid)
            // An unreadable window leaves the context unavailable, not at zero.
            XCTAssertEqual(entries.map { $0.rateLimits?.contextWindowPercent }, [11, nil], invalid)
            XCTAssertEqual(entries.map(\.sessionID), ["session-1", "invalid"], invalid)
            XCTAssertEqual(entries.map(\.projectPath), ["/Users/me/App", nil], invalid)
            XCTAssertEqual(entries.map(\.model), ["model-1", "unknown"], invalid)
            XCTAssertEqual(entries.map(\.turnID), ["turn-1", nil], invalid)
        }
    }

    func testReadablePartsOfALimitStayWhenAnotherPartIsUnreadable() throws {
        let limits = #"{"primary":{"used_percent":40,"window_minutes":"300","resets_at":[]},"secondary":{"used_percent":"7"},"plan_type":"pro"}"#
        // Limits that cannot be read at all in the payload do not hide those next to it.
        let row = usageRow(
            second: 1,
            tokens: 11,
            payload: #","rate_limits":"none""#,
            line: #","rate_limits":\#(limits)"#
        )
        let entries = try CodexLocalUsageTranscriptParser.entries(from: Data(row.utf8), sourcePath: "/tmp/parts.jsonl")

        XCTAssertEqual(entries.first?.rateLimits, CodexLocalRateLimits(
            primary: CodexLocalRateLimitWindow(usedPercent: 40, windowMinutes: nil, resetsAt: nil),
            secondary: nil,
            planType: "pro"
        ))
    }

    func testRowsThatAForkCopiesFromItsParentCountOnce() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageFork")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appending(path: "parent.jsonl")
        let parentRows = [tokenRow(last: 100, cumulative: 100), tokenRow(last: 50, cumulative: 150)]
        let parentHeader = #"{"type":"session_meta","payload":{"id":"parent","cwd":"/Users/me/App"}}"#
        try Data(([parentHeader] + parentRows).joined(separator: "\n").utf8).write(to: parent)
        try Data(([
            #"{"type":"session_meta","payload":{"id":"fork","forked_from_id":"parent","cwd":"/Users/me/App"}}"#,
            parentHeader
        ] + parentRows + [tokenRow(last: 30, cumulative: 180)]).joined(separator: "\n").utf8)
            .write(to: root.appending(path: "fork.jsonl"))

        let both = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)
        XCTAssertEqual(both.summary.total.totalTokens, 180)
        XCTAssertEqual(both.summary.sessions.map(\.id), ["parent", "fork"])

        // Without the parent, its rows are known only from the fork.
        try FileManager.default.removeItem(at: parent)
        let forkOnly = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: both.index)
        XCTAssertEqual(forkOnly.summary.total.totalTokens, 180)
        XCTAssertEqual(forkOnly.summary.sessions.map(\.id), ["fork"])
    }

    func testCopiedRowsWithoutARunningTotalCountOnceAndLaterRequestsStay() throws {
        for total in ["", #","total_token_usage":{}"#, #","total_token_usage":{"total_tokens":0}"#] {
            let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageForkTotals")
            defer { try? FileManager.default.removeItem(at: root) }
            func rows(_ values: [(second: Int, tokens: Int)]) -> [String] {
                values.map { usageRow(second: $0.second, tokens: $0.tokens, info: total) }
            }
            let parentHeader = #"{"type":"session_meta","payload":{"id":"parent"}}"#
            let forkHeader = #"{"type":"session_meta","payload":{"id":"fork","forked_from_id":"parent"}}"#
            // The parent goes on with 30 after the fork.
            try Data(([parentHeader] + rows([(1, 11), (2, 17), (9, 30)])).joined(separator: "\n").utf8)
                .write(to: root.appending(path: "parent.jsonl"))
            // The fork copies 11 and 17. Its own requests are 17, 5 and 30.
            try Data(([forkHeader, parentHeader] + rows([(3, 11), (3, 17), (4, 17), (5, 5), (6, 30)]))
                .joined(separator: "\n").utf8)
                .write(to: root.appending(path: "fork.jsonl"))

            let summary = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil).summary

            let tokens = Dictionary(uniqueKeysWithValues: summary.sessions.map { ($0.id, $0.tokens.totalTokens) })
            XCTAssertEqual(tokens, ["parent": 58, "fork": 52], total)
        }
    }

    func testAggregatorBuildsProjectsModelsAndWasteSignals() throws {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let entries = [
            entry(id: "a", timestamp: now.addingTimeInterval(-600), sessionID: "s1", project: "/Users/me/App", model: "gpt-5.1-codex-max", total: 2_000_000, cached: 1_920_000, output: 200, commandCount: 8),
            entry(id: "b", timestamp: now.addingTimeInterval(-300), sessionID: "s1", project: "/Users/me/App", model: "gpt-5.1-codex-max", total: 2_000_000, cached: 1_925_000, output: 180, commandCount: 7),
            entry(id: "c", timestamp: now.addingTimeInterval(-60), sessionID: "s2", project: "/Users/me/Tool", model: "gpt-5.4-mini", total: 2_000, cached: 100, output: 1_200, commandCount: 0)
        ]

        let summary = CodexLocalUsageAggregator.snapshot(
            entries: entries,
            dataPath: "/Users/me/.codex/sessions",
            capturedAt: now
        )

        XCTAssertEqual(summary.total.totalTokens, 4_002_000)
        XCTAssertEqual(summary.sessions.first?.id, "s1")
        XCTAssertEqual(summary.projects.first?.displayName, "App")
        XCTAssertEqual(summary.modelSummaries.first?.model, "gpt-5.1-codex-max")
        XCTAssertTrue(summary.wasteSignals.contains { $0.kind == .highCacheRead })
        XCTAssertTrue(summary.wasteSignals.contains { $0.kind == .toolLoop })
        XCTAssertTrue(summary.wasteSignals.contains { $0.kind == .modelOverkill })
        XCTAssertTrue(summary.wasteSignals.contains { $0.kind == .heavySession })
        XCTAssertTrue(summary.wasteSignals.contains { $0.kind == .suddenSpike })
    }

    func testSessionAndSpikeKeepTheirDifferentTieBreaksForUnsortedRows() throws {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let earlier = now.addingTimeInterval(-60)
        let rows = [
            entry(id: "first", timestamp: now, sessionID: "s", project: "/A", model: "a", total: 75_000, cached: 0, output: 0, commandCount: 1),
            entry(id: "older", timestamp: earlier, sessionID: "s", project: nil, model: "b", total: 90_000, cached: 0, output: 0, commandCount: 2),
            entry(id: "last", timestamp: now, sessionID: "s", project: "/C", model: "c", total: 80_000, cached: 0, output: 0, commandCount: 3)
        ]
        let summary = CodexLocalUsageAggregator.snapshot(entries: rows, dataPath: "sample", capturedAt: now)
        let session = try XCTUnwrap(summary.sessions.first)
        XCTAssertEqual(session.startedAt, earlier)
        XCTAssertEqual(session.lastActivityAt, now)
        XCTAssertEqual(session.latestModel, "c")
        XCTAssertEqual(session.projectPath, "/C")
        XCTAssertEqual(session.commandCount, 6)
        XCTAssertEqual(summary.wasteSignals.first { $0.kind == .suddenSpike }?.id, "sudden-spike-first")
    }

    func testSignalTextsUseTheSameCompactTokensAsTheRows() {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let summary = CodexLocalUsageAggregator.snapshot(
            entries: [
                entry(id: "a", timestamp: now, sessionID: "s1", project: "/Users/me/App", model: "gpt-5.4-mini", total: 1_500_000, cached: 0, output: 50_000, commandCount: 0)
            ],
            dataPath: "/Users/me/.codex/sessions",
            capturedAt: now
        )

        XCTAssertEqual(summary.wasteSignals.map(\.detail), [
            "App used 1.5M uncached tokens in the last 24 hours.",
            "1.5M uncached tokens in one request."
        ])
    }

    func testSmallQuestionWithManyCachedRequestsGivesNoSignal() {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let entries = (0..<10).map { index in
            entry(id: "\(index)", timestamp: now.addingTimeInterval(Double(index - 10)), sessionID: "s1", project: "/Users/me/App", model: "gpt-5.1-codex-max", total: 16_800, cached: index == 0 ? 0 : 15_000, output: 300, commandCount: 0)
        }

        let summary = CodexLocalUsageAggregator.snapshot(entries: entries, dataPath: "/tmp", capturedAt: now)

        XCTAssertEqual(summary.total.totalTokens, 168_000)
        XCTAssertEqual(summary.wasteSignals, [])
    }

    func testSignalsAndContextComeFromTheLastDayOnly() throws {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let old = CodexLocalUsageEntry(
            id: "old",
            timestamp: now.addingTimeInterval(-25 * 60 * 60),
            sessionID: "s1",
            turnID: nil,
            projectPath: "/Users/me/App",
            model: "gpt-5.4-mini",
            tokens: CodexLocalTokenUsage(
                inputTokens: 200_000, cachedInputTokens: 0, outputTokens: 1_000,
                reasoningOutputTokens: 0, totalTokens: 201_000
            ),
            sourcePath: "/tmp/s1.jsonl",
            commandCount: 20,
            rateLimits: CodexLocalRateLimits(primary: nil, secondary: nil, planType: nil, contextWindowPercent: 85)
        )

        let earlier = CodexLocalUsageAggregator.snapshot(
            entries: [old],
            dataPath: "/tmp",
            capturedAt: now.addingTimeInterval(-2 * 60 * 60)
        )
        XCTAssertEqual(earlier.wasteSignals.map(\.kind), [.heavySession, .suddenSpike, .toolLoop])
        XCTAssertEqual(earlier.contextWindowPercent, 85)

        for reused in [nil, earlier] {
            let summary = CodexLocalUsageAggregator.snapshot(
                entries: [old],
                dataPath: "/tmp",
                capturedAt: now,
                summaryOfSameEntries: reused
            )
            XCTAssertEqual(summary.wasteSignals, [])
            XCTAssertNil(summary.contextWindowPercent)
            XCTAssertEqual(summary.total.totalTokens, 201_000)
            XCTAssertEqual(summary.sessions.first?.commandCount, 20)
        }
    }

    func testRecentUsageEndsADayAgoAndAFewMinutesAhead() throws {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let ages: [(age: TimeInterval, isRecent: Bool)] = [
            (24 * 60 * 60 + 1, false),
            (24 * 60 * 60, true),
            (0, true),
            (-5 * 60, true),
            (-5 * 60 - 1, false),
            (-24 * 60 * 60, false)
        ]
        for (age, isRecent) in ages {
            let row = CodexLocalUsageEntry(
                id: "row",
                timestamp: now.addingTimeInterval(-age),
                sessionID: "s1",
                turnID: nil,
                projectPath: "/Users/me/App",
                model: "demo",
                tokens: CodexLocalTokenUsage(
                    inputTokens: 80_000, cachedInputTokens: 0, outputTokens: 1_000,
                    reasoningOutputTokens: 0, totalTokens: 81_000
                ),
                sourcePath: "/tmp/s1.jsonl",
                commandCount: 0,
                rateLimits: CodexLocalRateLimits(primary: nil, secondary: nil, planType: nil, contextWindowPercent: 85)
            )
            let earlier = CodexLocalUsageAggregator.snapshot(entries: [row], dataPath: "/tmp", capturedAt: row.timestamp)
            for reused in [nil, earlier] {
                let summary = CodexLocalUsageAggregator.snapshot(
                    entries: [row],
                    dataPath: "/tmp",
                    capturedAt: now,
                    summaryOfSameEntries: reused
                )
                XCTAssertEqual(summary.contextWindowPercent, isRecent ? 85 : nil, "age \(age)")
                XCTAssertEqual(summary.wasteSignals.map(\.kind), isRecent ? [.suddenSpike] : [], "age \(age)")
                // The row stays in the figures that cover all time.
                XCTAssertEqual(summary.total.totalTokens, 81_000)
                XCTAssertEqual(summary.sessions.count, 1)
            }
        }
    }

    func testARowAheadOfTheClockDoesNotReplaceTheCurrentContext() throws {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        func row(_ stamp: String, tokens: Int) -> String {
            #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(tokens),"output_tokens":0,"total_tokens":\#(tokens)},"model_context_window":100}}}"#
        }
        // 21:00 with an offset of two hours is 19:00 UTC, so the row after it is newer.
        let entries = try CodexLocalUsageTranscriptParser.entries(
            from: Data([
                row("2026-05-06T21:00:00+02:00", tokens: 10),
                row("2026-05-06T19:20:00Z", tokens: 20),
                row("2099-01-01T00:00:00.000Z", tokens: 30)
            ].joined(separator: "\n").utf8),
            sourcePath: "/tmp/offsets.jsonl"
        )
        XCTAssertEqual(entries.count, 3)

        let summary = CodexLocalUsageAggregator.snapshot(entries: entries, dataPath: "/tmp", capturedAt: now)
        XCTAssertEqual(summary.contextWindowPercent, 20)
        XCTAssertEqual(summary.total.totalTokens, 60)
    }

    func testARowAheadOfTheClockDoesNotHideThatTheSessionsAreOld() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageFutureActivity")
        defer { try? FileManager.default.removeItem(at: root) }
        func scan(_ stamps: [String], at now: Date) throws -> [CodexLocalConfigIssueKind] {
            let rows = stamps.map {
                #"{"timestamp":"\#($0)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":5,"output_tokens":0,"total_tokens":5}}}}"#
            }
            try Data(rows.joined(separator: "\n").utf8).write(to: root.appending(path: "session.jsonl"))
            return try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil, capturedAt: now)
                .summary.configReport.issues.map(\.kind)
        }
        let last = Date(timeIntervalSince1970: 1_778_095_200)
        let stamps = ["2026-05-06T19:20:00Z", "2099-01-01T00:00:00Z"]
        XCTAssertEqual(try scan(stamps, at: last), [])
        XCTAssertEqual(try scan(stamps, at: last.addingTimeInterval(3 * 86_400)), [.staleSessionData])
    }

    func testAggregatorBuildsAllSessionsAutopsyAndHighAttributionConfidence() throws {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let entries = [
            entry(id: "a", timestamp: now.addingTimeInterval(-600), sessionID: "s1", project: "/Users/me/App", model: "gpt-5.1-codex-max", total: 90_000, cached: 70_000, output: 200, commandCount: 8),
            entry(id: "b", timestamp: now.addingTimeInterval(-300), sessionID: "s1", project: "/Users/me/App", model: "gpt-5.1-codex-max", total: 85_000, cached: 68_000, output: 180, commandCount: 7),
            entry(id: "c", timestamp: now.addingTimeInterval(-60), sessionID: "s2", project: "/Users/me/Tool", model: "gpt-5.4-mini", total: 25_000, cached: 5_000, output: 4_200, commandCount: 1)
        ]

        let summary = CodexLocalUsageAggregator.snapshot(
            entries: entries,
            dataPath: "/Users/me/.codex/sessions",
            capturedAt: now
        )

        XCTAssertEqual(summary.attributionConfidence.level, .high)
        XCTAssertEqual(summary.attributionConfidence.title, "High confidence")
        XCTAssertEqual(summary.sessionAutopsies.map(\.id), ["s1", "s2"])
        XCTAssertEqual(summary.sessionAutopsies.first?.projectName, "App")
        XCTAssertEqual(summary.sessionAutopsies.first?.model, "gpt-5.1-codex-max")
        XCTAssertEqual(summary.sessionAutopsies.first?.tokens.totalTokens, 175_000)
        XCTAssertEqual(summary.sessionAutopsies.first?.totalSharePercent ?? 0, 87.5, accuracy: 0.01)
    }

    func testAggregatorKeepsLatestContextWindowPressure() throws {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let entries = try CodexLocalUsageTranscriptParser.entries(
            from: Data("""
            {"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"session-1","cwd":"/Users/me/App"}}
            {"timestamp":"2026-05-06T09:01:00.000Z","type":"turn_context","payload":{"turn_id":"turn-1","cwd":"/Users/me/App","model":"gpt-5.1-codex-max"}}
            {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":90000,"cached_input_tokens":10000,"output_tokens":10000,"reasoning_output_tokens":1000,"total_tokens":100000},"model_context_window":200000}}}
            """.utf8),
            sourcePath: "/Users/me/.codex/sessions/2026/05/06/rollout-1.jsonl"
        )

        let summary = CodexLocalUsageAggregator.snapshot(
            entries: entries,
            dataPath: "/Users/me/.codex/sessions",
            capturedAt: now
        )

        XCTAssertEqual(summary.contextWindowPercent ?? -1, 50, accuracy: 0.001)
    }

    func testContextWindowPressureIsTheNewestReportedValueInEveryRowOrder() {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        func percent(of entries: [CodexLocalUsageEntry]) -> Double? {
            CodexLocalUsageAggregator.snapshot(
                entries: entries,
                dataPath: "/Users/me/.codex/sessions",
                capturedAt: now
            ).contextWindowPercent
        }

        let missing = contextEntry(at: now.addingTimeInterval(-60), percent: nil)
        for newest in [50.0, 0] {
            let rows = [
                contextEntry(at: now.addingTimeInterval(-600), percent: 75),
                contextEntry(at: now.addingTimeInterval(-300), percent: newest),
                missing
            ]
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                XCTAssertEqual(percent(of: order.map { rows[$0] }), newest, "\(newest) in order \(order)")
            }
        }

        // An unavailable value is not zero.
        let day: TimeInterval = 24 * 60 * 60
        let agedOut = contextEntry(at: now.addingTimeInterval(-day - 1), percent: 75)
        XCTAssertNil(percent(of: []))
        XCTAssertNil(percent(of: [missing]))
        XCTAssertNil(percent(of: [agedOut]))
        XCTAssertNil(percent(of: [agedOut, missing]))
        XCTAssertEqual(percent(of: [contextEntry(at: now.addingTimeInterval(-day), percent: 75)]), 75)
    }

    func testAggregatorMarksPartialAttributionWhenLocalContextIsMissing() {
        let now = Date(timeIntervalSince1970: 1_778_095_200)
        let entries = [
            entry(id: "a", timestamp: now.addingTimeInterval(-60), sessionID: "s1", project: nil, model: "unknown", total: 12_000, cached: 3_000, output: 700, commandCount: 0)
        ]

        let summary = CodexLocalUsageAggregator.snapshot(
            entries: entries,
            dataPath: "/Users/me/.codex/sessions",
            capturedAt: now
        )

        XCTAssertEqual(summary.attributionConfidence.level, .partial)
        XCTAssertTrue(summary.attributionConfidence.detail.contains("Some local session rows are missing folder or model context."))
    }

    func testAggregatorMarksUnknownAttributionWhenNoSessionDataExists() {
        let summary = CodexLocalUsageAggregator.snapshot(
            entries: [],
            dataPath: "/Users/me/.codex/sessions",
            capturedAt: Date(timeIntervalSince1970: 1_778_095_200)
        )

        XCTAssertEqual(summary.attributionConfidence.level, .unknown)
        XCTAssertEqual(summary.sessionAutopsies, [])
    }

    func testPersistentIndexPlansAppendAndRebuildsOnShrink() {
        let old = CodexLocalUsageFileState(
            path: "/tmp/a.jsonl",
            inode: 10,
            size: 100,
            modifiedAt: Date(timeIntervalSince1970: 1),
            appendFingerprint: "fingerprint"
        )
        let appended = CodexLocalUsageFileState(path: "/tmp/a.jsonl", inode: 10, size: 140, modifiedAt: Date(timeIntervalSince1970: 2))
        let shrunk = CodexLocalUsageFileState(path: "/tmp/a.jsonl", inode: 10, size: 20, modifiedAt: Date(timeIntervalSince1970: 3))
        let legacy = CodexLocalUsageFileState(path: "/tmp/a.jsonl", inode: 10, size: 100, modifiedAt: Date(timeIntervalSince1970: 1))

        XCTAssertEqual(CodexLocalUsageIndex.plan(previous: old, current: appended), .append(fromOffset: 100))
        XCTAssertEqual(CodexLocalUsageIndex.plan(previous: old, current: shrunk), .fullRead)
        XCTAssertEqual(CodexLocalUsageIndex.plan(previous: old, current: old), .skip)
        XCTAssertEqual(CodexLocalUsageIndex.plan(previous: legacy, current: appended), .fullRead)
    }

    func testDirectoryReaderCanLimitToNewestSessionFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "CodexLocalUsageReader-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let oldFile = root.appending(path: "old.jsonl")
        let newFile = root.appending(path: "new.jsonl")
        try makePayload(session: "old-session", total: 100).write(to: oldFile)
        try makePayload(session: "new-session", total: 200).write(to: newFile)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 10)],
            ofItemAtPath: oldFile.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 20)],
            ofItemAtPath: newFile.path
        )

        let entries = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumFiles: 1
        ).index.entries

        XCTAssertEqual(entries.map(\.sessionID), ["new-session"])
        XCTAssertEqual(entries.first?.tokens.totalTokens, 200)
    }

    func testCandidateSelectionBoundsRetainedStateWhileCountingAllFiles() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageCandidateBound")
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<250 {
            let file = root.appending(path: String(format: "%03d.jsonl", index))
            try Data().write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: TimeInterval(index))],
                ofItemAtPath: file.path
            )
        }

        let selection = try CodexLocalUsageDirectoryReader.sessionFileSelection(
            in: root,
            maximumFiles: 7
        )

        XCTAssertEqual(selection.discoveredFileCount, 250)
        XCTAssertEqual(selection.selected.count, 7)
        XCTAssertLessThanOrEqual(selection.peakRetainedCandidateCount, 7)
        XCTAssertEqual(
            selection.selected.map { $0.url.lastPathComponent },
            ["249.jsonl", "248.jsonl", "247.jsonl", "246.jsonl", "245.jsonl", "244.jsonl", "243.jsonl"]
        )
    }

    func testIncrementalReaderContinuesAfterBudgetCutWithoutDuplicatesOrLoss() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageBudget")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        let payload = makePayload(session: "session-1", total: 321)
        try payload.write(to: file)

        var previous: CodexLocalUsageIndexSnapshot?
        var result: CodexLocalUsageDirectoryReader.IncrementalResult?
        var scanCount = 0
        var totalBytesRead: UInt64 = 0
        for _ in 0..<32 {
            let scan = try CodexLocalUsageDirectoryReader.incrementalSummary(
                in: root,
                previous: previous,
                maximumFiles: 1,
                maximumBytes: 32
            )
            scanCount += 1
            totalBytesRead += scan.summary.coverage.bytesRead
            XCTAssertLessThanOrEqual(scan.summary.coverage.bytesRead, 32)
            previous = scan.index
            result = scan
            if scan.summary.coverage.isSelectedSetIndexed { break }
        }

        let completed = try XCTUnwrap(result)
        XCTAssertGreaterThan(scanCount, 1)
        XCTAssertEqual(totalBytesRead, UInt64(payload.count))
        XCTAssertTrue(completed.summary.coverage.isSelectedSetIndexed)
        XCTAssertEqual(completed.summary.total.entryCount, 1)
        XCTAssertEqual(completed.summary.total.totalTokens, 321)

        let noChange = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: completed.index,
            maximumFiles: 1,
            maximumBytes: 32
        )
        XCTAssertEqual(noChange.summary.total.entryCount, 1)
        XCTAssertEqual(noChange.summary.coverage.bytesRead, 0)
    }

    func testChangedFileKeepsItsRowsUntilTheBudgetAllowsAnotherRead() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsagePending")
        defer { try? FileManager.default.removeItem(at: root) }
        let older = root.appending(path: "older.jsonl")
        let newer = root.appending(path: "newer.jsonl")
        try makePayload(session: "older", total: 100).write(to: older)
        try makePayload(session: "newer", total: 200).write(to: newer)
        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)

        let newerPayload = makePayload(session: "newer", total: 400)
        try makePayload(session: "older", total: 300).write(to: older, options: .atomic)
        try newerPayload.write(to: newer, options: .atomic)
        for (file, seconds) in [(older, 10.0), (newer, 20.0)] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: seconds)],
                ofItemAtPath: file.path
            )
        }

        let limited = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: first.index,
            maximumBytes: UInt64(newerPayload.count)
        )
        XCTAssertEqual(limited.summary.total.totalTokens, 500)
        XCTAssertEqual(limited.summary.coverage.label, "Indexing 1 of latest 2 files")

        let completed = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: limited.index)
        XCTAssertEqual(completed.summary.total.totalTokens, 700)
        XCTAssertTrue(completed.summary.coverage.isComplete)
    }

    func testUnreadableSessionFileDoesNotHideTheOthers() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageUnreadableFile")
        defer { try? FileManager.default.removeItem(at: root) }
        let readable = root.appending(path: "readable.jsonl")
        let blocked = root.appending(path: "blocked.jsonl")
        try makePayload(session: "readable", total: 10).write(to: readable)
        try makePayload(session: "blocked", total: 20).write(to: blocked)
        try setPermissions(0o000, at: blocked)

        let partial = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)
        XCTAssertEqual(partial.summary.total.totalTokens, 10)
        XCTAssertEqual(partial.summary.coverage.label, "Indexing 1 of latest 2 files")

        // Nothing readable is unavailable, not zero.
        try setPermissions(0o000, at: readable)
        XCTAssertThrowsError(try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil))

        // The same holds beside a new session that has no usage yet.
        let started = root.appending(path: "started.jsonl")
        try Data("{\"type\":\"session_meta\",\"payload\":{\"id\":\"started\"}}\n".utf8).write(to: started)
        XCTAssertThrowsError(try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil))
        try FileManager.default.removeItem(at: started)

        try setPermissions(0o600, at: blocked)
        let completed = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: partial.index)
        XCTAssertEqual(completed.summary.total.totalTokens, 30)
        XCTAssertTrue(completed.summary.coverage.isComplete)
    }

    func testIndexedFileThatBecomesUnreadableKeepsItsRowsAndContinuesLater() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageLaterUnreadable")
        defer { try? FileManager.default.removeItem(at: root) }
        let blocked = root.appending(path: "blocked.jsonl")
        try makePayload(session: "readable", total: 10).write(to: root.appending(path: "readable.jsonl"))
        try makePayload(session: "blocked", total: 20).write(to: blocked)
        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)
        XCTAssertEqual(first.summary.total.totalTokens, 30)

        let handle = try FileHandle(forWritingTo: blocked)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"timestamp\":\"2026-05-06T09:02:10.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"total_tokens\":5}}}}\n".utf8))
        try handle.close()
        try setPermissions(0o000, at: blocked)

        let partial = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: first.index)
        XCTAssertEqual(partial.summary.total.totalTokens, 30)
        XCTAssertFalse(partial.summary.coverage.isComplete)
        XCTAssertEqual(partial.summary.coverage.label, "Indexing 1 of latest 2 files")

        try setPermissions(0o600, at: blocked)
        let completed = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: partial.index)
        XCTAssertEqual(completed.summary.total.totalTokens, 35)
        XCTAssertEqual(completed.summary.total.entryCount, 3)
        XCTAssertTrue(completed.summary.coverage.isComplete)
    }

    func testSubfolderThatCannotBeListedMakesTheScanPartial() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageUnlistedFolder")
        let blocked = root.appending(path: "blocked", directoryHint: .isDirectory)
        defer {
            try? setPermissions(0o700, at: blocked)
            try? FileManager.default.removeItem(at: root)
        }
        try makeSession("readable", total: 10, in: root.appending(path: "open", directoryHint: .isDirectory))
        try makeSession("hidden", total: 20, in: blocked)
        try setPermissions(0o000, at: blocked)

        let partial = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)
        XCTAssertEqual(partial.summary.total.totalTokens, 10)
        XCTAssertFalse(partial.summary.coverage.isComplete)
        XCTAssertEqual(partial.summary.coverage.label, "1 file · a folder could not be read")

        try setPermissions(0o700, at: blocked)
        let completed = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: partial.index,
            previousSummary: partial.summary
        )
        XCTAssertEqual(completed.summary.total.totalTokens, 30)
        XCTAssertEqual(completed.summary.coverage.label, "All 2 files")

        // With no other row, the usage is unavailable and not zero.
        try FileManager.default.removeItem(at: root.appending(path: "open"))
        try setPermissions(0o000, at: blocked)
        XCTAssertThrowsError(try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil))
    }

    func testIndexedSubfolderKeepsItsRowsWhileItCannotBeListed() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageLaterUnlisted")
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        let blocked = sessions.appending(path: "blocked", directoryHint: .isDirectory)
        defer {
            try? setPermissions(0o700, at: blocked)
            try? FileManager.default.removeItem(at: root)
        }
        try makeSession("readable", total: 10, in: sessions.appending(path: "blocked-not", directoryHint: .isDirectory))
        try makeSession("first", total: 20, in: blocked)
        try makeSession("second", total: 40, in: blocked)
        let indexURL = root.appending(path: "index.json")
        var store = CodexLocalUsageIndexStore(fileURL: indexURL)
        let first = try await store.summary(in: sessions)
        XCTAssertEqual(first.coverage.label, "All 3 files")

        // The next scan and the scan after a relaunch both keep the rows and say what is missing.
        try setPermissions(0o000, at: blocked)
        for _ in 0..<2 {
            let partial = try await store.summary(in: sessions)
            XCTAssertEqual(partial.total.totalTokens, 70)
            XCTAssertFalse(partial.coverage.isComplete)
            XCTAssertEqual(partial.coverage.label, "3 files · a folder could not be read")
            store = CodexLocalUsageIndexStore(fileURL: indexURL)
        }
        let limited = try await store.summary(in: sessions, maximumFiles: 2)
        XCTAssertEqual(limited.sessions.count, 2)
        XCTAssertEqual(limited.coverage.label, "Latest 2 of 3 files · a folder could not be read")

        // A file that is really gone leaves the figures once its folder can be listed again.
        try setPermissions(0o700, at: blocked)
        try FileManager.default.removeItem(at: blocked.appending(path: "first.jsonl"))
        let restored = try await store.summary(in: sessions)
        XCTAssertEqual(restored.total.totalTokens, 50)
        XCTAssertEqual(restored.coverage.label, "All 2 files")

        // So does a folder that is deleted.
        try FileManager.default.removeItem(at: blocked)
        let removed = try await store.summary(in: sessions)
        XCTAssertEqual(removed.total.totalTokens, 10)
        XCTAssertTrue(removed.coverage.isComplete)
    }

    func testUnreadBytesInAnUnlistedFolderDoNotCountAsIndexed() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageUnlistedUnread")
        let blocked = root.appending(path: "blocked", directoryHint: .isDirectory)
        defer {
            try? setPermissions(0o700, at: blocked)
            try? FileManager.default.removeItem(at: root)
        }
        try makeSession("cut", total: 20, in: blocked)
        let file = blocked.appending(path: "cut.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("\n" + tokenRow(last: 5, cumulative: 25) + "\n").utf8))
        try handle.close()
        let size = try UInt64(Data(contentsOf: file).count)

        // The budget ends inside the last row.
        var scan = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil, maximumBytes: size - 10)
        XCTAssertEqual(scan.summary.total.totalTokens, 20)
        XCTAssertEqual(scan.summary.coverage.label, "Indexing 0 of latest 1 file")

        try setPermissions(0o000, at: blocked)
        for _ in 0..<2 {
            scan = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: scan.index)
            XCTAssertEqual(scan.summary.total.totalTokens, 20)
            XCTAssertEqual(scan.summary.coverage.label, "Indexing 0 of latest 1 file · a folder could not be read")
        }

        try setPermissions(0o700, at: blocked)
        scan = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: scan.index)
        XCTAssertEqual(scan.summary.total.totalTokens, 25)
        XCTAssertEqual(scan.summary.coverage.label, "1 file")
        XCTAssertNil(scan.index.files.values.first?.isUnfinished)
    }

    func testCutOffLastLineCountsAsIndexedAndIsReadWhenItIsCompleted() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageCutOff")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        // The first line is longer than several read chunks.
        var payload = Data("{\"type\":\"ignored\",\"payload\":{\"padding\":\"\(String(repeating: "x", count: 200_000))\"}}\n".utf8)
        payload.append(makePayload(session: "session-1", total: 100))
        payload.append(Data("\n{\"timestamp\":\"2026-05-06T09:02:10.000Z\",\"type\":\"event_msg\",\"payl".utf8))
        try payload.write(to: file)

        let cutOff = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)
        XCTAssertEqual(cutOff.summary.total.totalTokens, 100)
        XCTAssertEqual(cutOff.summary.coverage.label, "1 file")

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("oad\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"total_tokens\":50}}}}\n".utf8))
        try handle.close()
        let completed = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: cutOff.index)
        XCTAssertEqual(completed.summary.total.totalTokens, 150)
        XCTAssertTrue(completed.summary.coverage.isComplete)
    }

    func testIncrementalReaderBoundsRetainedRowsAndReportsPartialTotals() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageRetention")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        let lines = (1...6).map { value in
            "{\"timestamp\":\"2026-05-06T09:0\(value):00.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"session_id\":\"session-1\",\"info\":{\"last_token_usage\":{\"total_tokens\":\(value)}}}}"
        }
        try Data(lines.joined(separator: "\n").utf8).write(to: file)

        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumFiles: 1,
            maximumBytes: .max,
            maximumRetainedEntries: 3
        )

        XCTAssertEqual(first.index.entries.map(\.tokens.totalTokens), [4, 5, 6])
        let indexedPath = try XCTUnwrap(first.index.entries.first?.sourcePath)
        XCTAssertEqual(first.index.omittedEntryCountsByFile[indexedPath], 3)
        XCTAssertEqual(first.summary.coverage.retainedEntryCount, 3)
        XCTAssertEqual(first.summary.coverage.omittedEntryCount, 3)
        XCTAssertTrue(first.summary.coverage.isSelectedSetIndexed)
        XCTAssertFalse(first.summary.coverage.isComplete)
        XCTAssertEqual(first.summary.coverage.label, "Latest 3 rows · 1 file")

        let unchanged = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: first.index,
            maximumFiles: 1,
            maximumBytes: .max,
            maximumRetainedEntries: 3
        )
        XCTAssertEqual(unchanged.index.entries, first.index.entries)
        XCTAssertEqual(unchanged.summary.coverage.omittedEntryCount, 3)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"timestamp\":\"2026-05-06T09:07:00.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"session_id\":\"session-1\",\"info\":{\"last_token_usage\":{\"total_tokens\":7}}}}".utf8))
        try handle.close()

        let appended = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: unchanged.index,
            maximumFiles: 1,
            maximumBytes: .max,
            maximumRetainedEntries: 3
        )
        XCTAssertEqual(appended.index.entries.map(\.tokens.totalTokens), [5, 6, 7])
        XCTAssertEqual(appended.summary.coverage.omittedEntryCount, 4)

        try makePayload(session: "replacement", total: 9).write(to: file, options: .atomic)
        let replaced = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: appended.index,
            maximumFiles: 1,
            maximumBytes: .max,
            maximumRetainedEntries: 3
        )
        XCTAssertEqual(replaced.summary.total.totalTokens, 9)
        XCTAssertEqual(replaced.summary.coverage.omittedEntryCount, 0)
    }

    func testUnchangedUnfinishedLastLineIsNotReadAgain() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageUnfinished")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        let start = usageRow(second: 1, tokens: 11) + "\n"
        let unfinished = String(
            usageRow(second: 2, tokens: 17, info: #","model_context_window":100"#).dropLast(3)
        )
        func setDate(_ seconds: Double) throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: seconds)],
                ofItemAtPath: file.path
            )
        }
        func scan(
            after previous: CodexLocalUsageDirectoryReader.IncrementalResult?,
            maximumBytes: UInt64 = .max
        ) throws -> CodexLocalUsageDirectoryReader.IncrementalResult {
            try CodexLocalUsageDirectoryReader.incrementalSummary(
                in: root,
                previous: previous.map { try relaunched($0.index) },
                maximumBytes: maximumBytes
            )
        }
        try Data((start + unfinished).utf8).write(to: file)
        try setDate(1_000)

        // A read that stopped at its budget goes on, also from the middle of the last line.
        let cut = try scan(after: nil, maximumBytes: UInt64(start.utf8.count + 5))
        XCTAssertFalse(cut.summary.coverage.isSelectedSetIndexed)
        let first = try scan(after: cut)
        XCTAssertEqual(first.summary.coverage.bytesRead, UInt64(unfinished.utf8.count - 5))
        XCTAssertEqual(first.summary.total.totalTokens, 11)
        XCTAssertTrue(first.summary.coverage.isComplete)

        // Nothing can be opened, so an unchanged file must be known without a look into it.
        try setPermissions(0o000, at: file)
        let unchanged = try scan(after: first)
        let unchangedWithSummary = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: first.index,
            previousSummary: first.summary
        )
        try setPermissions(0o600, at: file)
        for result in [unchanged, unchangedWithSummary] {
            XCTAssertEqual(result.summary.coverage.bytesRead, 0)
            XCTAssertEqual(result.summary.total.totalTokens, 11)
            XCTAssertTrue(result.summary.coverage.isComplete)
        }

        // The line is completed.
        try append("}}}\n", to: file)
        try setDate(2_000)
        let completed = try scan(after: unchanged)
        XCTAssertEqual(completed.summary.total.totalTokens, 28)

        // The unfinished line is replaced by a complete one of the same length.
        try overwrite(file, with: start + unfinished)
        try setDate(3_000)
        let again = try scan(after: nil)
        let short = usageRow(second: 2, tokens: 5)
        let replacement = short + String(repeating: " ", count: unfinished.utf8.count - short.utf8.count - 1) + "\n"
        XCTAssertEqual(replacement.utf8.count, unfinished.utf8.count)
        try overwrite(file, with: start + replacement)
        try setDate(4_000)
        let replaced = try scan(after: again)
        XCTAssertEqual(replaced.summary.total.totalTokens, 16)

        // The file is cut off inside the unfinished line, at its start, and before it.
        for (length, expected) in [(start.utf8.count + 4, 11), (start.utf8.count, 11), (4, 0)] {
            try overwrite(file, with: String((start + unfinished).prefix(length)))
            try setDate(5_000 + Double(length))
            let truncated = try scan(after: again)
            XCTAssertEqual(truncated.summary.total.totalTokens, expected, "\(length)")
            XCTAssertEqual(try scan(after: truncated).summary.coverage.bytesRead, 0, "\(length)")
        }
    }

    func testOmittedRowsComeBackWhenNewerFilesAreDeleted() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageRecovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let older = sessions.appending(path: "older.jsonl")
        let newer = sessions.appending(path: "newer.jsonl")
        try Data((1...4).map { usageRow(second: $0, tokens: $0) + "\n" }.joined().utf8).write(to: older)
        try Data((11...13).map { usageRow(second: $0, tokens: $0) + "\n" }.joined().utf8).write(to: newer)
        let indexURL = root.appending(path: "index.json")
        let running = CodexLocalUsageIndexStore(fileURL: indexURL)
        let full = try await running.summary(in: sessions, maximumRetainedEntries: 3)
        XCTAssertEqual(full.total.totalTokens, 36)
        XCTAssertEqual(full.coverage.omittedEntryCount, 4)
        let relaunched = CodexLocalUsageIndexStore(fileURL: indexURL)

        try FileManager.default.removeItem(at: newer)
        for store in [running, relaunched] {
            let recovered = try await store.summary(in: sessions, maximumRetainedEntries: 3)
            XCTAssertEqual(recovered.total.totalTokens, 9)
            XCTAssertEqual(recovered.coverage.omittedEntryCount, 1)
            XCTAssertEqual(recovered.coverage.label, "Latest 3 rows · 1 file")

            // The row that is still left out is older than all others, so nothing is read for it.
            let unchanged = try await store.summary(in: sessions, maximumRetainedEntries: 3)
            XCTAssertEqual(unchanged.total.totalTokens, 9)
            XCTAssertEqual(unchanged.coverage.bytesRead, 0)
        }
    }

    func testRecoveryWithAShortBudgetKeepsKnownRowsAndShowsPartialCoverage() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageRecoveryBudget")
        defer { try? FileManager.default.removeItem(at: root) }
        let newer = root.appending(path: "newer.jsonl")
        let rows = (1...6).map { usageRow(second: $0, tokens: $0) + "\n" }
        let budget = UInt64(rows[0].utf8.count * 2)
        let older = root.appending(path: "older.jsonl")
        try Data(rows.joined().utf8).write(to: older)
        try Data((11...12).map { usageRow(second: $0, tokens: $0) + "\n" }.joined().utf8).write(to: newer)
        func scan(
            _ previous: CodexLocalUsageIndexSnapshot?,
            maximumBytes: UInt64
        ) throws -> CodexLocalUsageDirectoryReader.IncrementalResult {
            try CodexLocalUsageDirectoryReader.incrementalSummary(
                in: root,
                previous: previous.map(relaunched),
                maximumBytes: maximumBytes,
                maximumRetainedEntries: 4
            )
        }
        let full = try scan(nil, maximumBytes: .max)
        XCTAssertEqual(full.index.entries.map(\.tokens.totalTokens), [5, 6, 11, 12])
        try FileManager.default.removeItem(at: newer)

        // The file is longer than the budget of one scan. The rows that are known stay all the time.
        let first = try scan(full.index, maximumBytes: budget)
        XCTAssertEqual(first.index.entries.map(\.tokens.totalTokens), [1, 2, 5, 6])
        XCTAssertEqual(first.summary.coverage.bytesRead, budget)
        XCTAssertEqual(first.summary.coverage.label, "Indexing 0 of latest 1 file")
        let second = try scan(first.index, maximumBytes: budget)
        XCTAssertEqual(second.index.entries.map(\.tokens.totalTokens), [3, 4, 5, 6])
        XCTAssertFalse(second.summary.coverage.isSelectedSetIndexed)
        let third = try scan(second.index, maximumBytes: budget)
        XCTAssertEqual(third.index.entries.map(\.tokens.totalTokens), [3, 4, 5, 6])
        XCTAssertEqual(third.summary.coverage.label, "Latest 4 rows · 1 file")
        XCTAssertEqual(third.summary.coverage.omittedEntryCount, 2)
        XCTAssertEqual(try scan(third.index, maximumBytes: budget).summary.coverage.bytesRead, 0)

        // The part that was not read again yet is rewritten with fewer lines.
        try overwrite(older, with: rows[0] + rows[1] + usageRow(second: 9, tokens: 9) + "\n")
        let rewritten = try scan(first.index, maximumBytes: .max)
        XCTAssertEqual(rewritten.index.entries.map(\.tokens.totalTokens), [1, 2, 9])
        XCTAssertTrue(rewritten.summary.coverage.isComplete)
    }

    func testKnownRowsStayWhenOmittedRowsCannotBeRead() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageRecoveryFailure")
        defer { try? FileManager.default.removeItem(at: root) }
        let older = root.appending(path: "older.jsonl")
        let newer = root.appending(path: "newer.jsonl")
        try Data((1...3).map { usageRow(second: $0, tokens: $0) + "\n" }.joined().utf8).write(to: older)
        try Data((usageRow(second: 11, tokens: 11) + "\n").utf8).write(to: newer)
        let full = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumRetainedEntries: 2
        )
        XCTAssertEqual(full.summary.total.totalTokens, 14)

        try FileManager.default.removeItem(at: newer)
        try setPermissions(0o000, at: older)
        let failed = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: full.index,
            maximumRetainedEntries: 2
        )
        XCTAssertEqual(failed.summary.total.totalTokens, 3)
        XCTAssertFalse(failed.summary.coverage.isSelectedSetIndexed)

        try setPermissions(0o600, at: older)
        let recovered = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: failed.index,
            previousSummary: failed.summary,
            maximumRetainedEntries: 2
        )
        XCTAssertEqual(recovered.summary.total.totalTokens, 5)
        XCTAssertTrue(recovered.summary.coverage.isSelectedSetIndexed)
    }

    /// Changes a folder at random and compares scans that go on from an index with one that starts new.
    func testIncrementalAndRelaunchedScansAgreeWithACleanScan() throws {
        for seed in 1...15 {
            let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageAgreement")
            defer { try? FileManager.default.removeItem(at: root) }
            var random = UInt64(seed)
            func next(_ bound: Int) -> Int {
                random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Int((random >> 33) % UInt64(bound))
            }
            func newRows() -> String {
                // Few moments for many rows, so that rows of several files share one.
                (0..<(1 + next(6))).map { _ in usageRow(second: next(12), tokens: 1 + next(900)) + "\n" }.joined()
            }
            func scan(
                _ previous: CodexLocalUsageDirectoryReader.IncrementalResult?,
                index: CodexLocalUsageIndexSnapshot?,
                maximumBytes: UInt64
            ) throws -> CodexLocalUsageDirectoryReader.IncrementalResult {
                try CodexLocalUsageDirectoryReader.incrementalSummary(
                    in: root,
                    previous: index,
                    previousSummary: previous?.summary,
                    maximumFiles: 4,
                    maximumBytes: maximumBytes,
                    maximumRetainedEntries: 7
                )
            }
            var running: CodexLocalUsageDirectoryReader.IncrementalResult?
            var saved: CodexLocalUsageIndexSnapshot?
            for step in 1...25 {
                let file = root.appending(path: "session-\(next(6)).jsonl")
                switch next(4) {
                case 0:
                    try? FileManager.default.removeItem(at: file)
                case 1:
                    try Data(newRows().utf8).write(to: file, options: .atomic)
                default:
                    if FileManager.default.fileExists(atPath: file.path) == false { try Data().write(to: file) }
                    try append(newRows(), to: file)
                }
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.setAttributes(
                        [.modificationDate: Date(timeIntervalSince1970: Double(step))],
                        ofItemAtPath: file.path
                    )
                }
                // Some changes arrive while an earlier scan has not finished yet.
                let mayStopEarly = next(3) == 0
                let budget = UInt64(100 + next(900))
                for _ in 0..<(mayStopEarly ? 1 : 200) {
                    let result = try scan(running, index: running?.index, maximumBytes: budget)
                    XCTAssertLessThanOrEqual(result.summary.coverage.bytesRead, budget)
                    running = result
                    let relaunchedResult = try scan(nil, index: saved.map(relaunched), maximumBytes: budget)
                    saved = relaunchedResult.index
                    if result.summary.coverage.isSelectedSetIndexed,
                       relaunchedResult.summary.coverage.isSelectedSetIndexed { break }
                }
                guard mayStopEarly == false else { continue }

                let clean = try scan(nil, index: nil, maximumBytes: .max)
                for index in [running?.index, saved] {
                    XCTAssertEqual(index?.entries, clean.index.entries, "seed \(seed), step \(step)")
                    XCTAssertEqual(
                        index?.omittedEntryCountsByFile,
                        clean.index.omittedEntryCountsByFile,
                        "seed \(seed), step \(step)"
                    )
                }
                XCTAssertEqual(running?.summary.total, clean.summary.total)
                XCTAssertEqual(try scan(running, index: running?.index, maximumBytes: budget).summary.coverage.bytesRead, 0)
            }
        }
    }

    func testPartialLineIndexSerializationNeverContainsRawTranscriptText() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsagePrivatePartial")
        defer { try? FileManager.default.removeItem(at: root) }
        let sentinel = "PRIVATE-PROMPT-SENTINEL-DO-NOT-PERSIST"
        let payload = Data("""
        {"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"session-1","cwd":"/Users/me/App"}}
        {"timestamp":"2026-05-06T09:00:30.000Z","type":"response_item","payload":{"text":"\(sentinel)"}}
        {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":42,"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":42}}}}
        """.utf8)
        let file = root.appending(path: "session.jsonl")
        let modifiedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try payload.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
        // The scan stops inside the second line, after both texts that must stay out of the index.
        let secondLineStart = try XCTUnwrap(payload.firstIndex(of: 0x0A)) + 1
        let cut = try XCTUnwrap(payload.range(of: Data(sentinel.utf8))).upperBound
        let pendingText = String(decoding: payload[secondLineStart..<cut], as: UTF8.self)
        XCTAssertTrue(pendingText.contains(sentinel))
        XCTAssertTrue(pendingText.contains("response_item"))
        XCTAssertFalse(pendingText.contains("\n"))

        let partial = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            capturedAt: modifiedAt,
            maximumFiles: 1,
            maximumBytes: UInt64(cut)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(partial.index)
        let serialized = String(decoding: encoded, as: UTF8.self)

        XCTAssertEqual(partial.summary.coverage.bytesRead, UInt64(cut))
        XCTAssertEqual(partial.index.files.values.first?.size, UInt64(secondLineStart))
        XCTAssertEqual(partial.index.parserStates.values.first?.pendingLineByteCount, cut - secondLineStart)
        XCTAssertFalse(serialized.contains(sentinel))
        XCTAssertFalse(serialized.contains("response_item"))

        // Bytes are stored in an encoded form that a text search misses. When only the pending text
        // differs, the whole index has to stay the same.
        let otherPayload = Data(String(decoding: payload, as: UTF8.self)
            .replacingOccurrences(of: sentinel, with: String(repeating: "x", count: sentinel.utf8.count))
            .replacingOccurrences(of: "response_item", with: "another__item").utf8)
        XCTAssertNotEqual(otherPayload, payload)
        XCTAssertEqual(otherPayload.count, payload.count)
        try otherPayload.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
        let other = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            capturedAt: modifiedAt,
            maximumFiles: 1,
            maximumBytes: UInt64(cut)
        )
        XCTAssertEqual(try encoder.encode(other.index), encoded)
    }

    func testParserStateStaysBoundedAcrossManyTurns() throws {
        var state = CodexLocalUsageParserState()
        for index in 0..<2_000 {
            let turn = "turn-\(index)"
            _ = CodexLocalUsageTranscriptParser.consume(
                lineData: Data("{\"type\":\"turn_context\",\"payload\":{\"turn_id\":\"\(turn)\"}}".utf8),
                sourcePath: "/tmp/session.jsonl",
                state: &state
            )
            _ = CodexLocalUsageTranscriptParser.consume(
                lineData: Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"exec_command_end\",\"turn_id\":\"\(turn)\"}}".utf8),
                sourcePath: "/tmp/session.jsonl",
                state: &state
            )
        }

        let encoded = try JSONEncoder().encode(state)
        XCTAssertEqual(state.turnID, "turn-1999")
        XCTAssertEqual(state.currentTurnCommandCount, 1)
        XCTAssertLessThan(encoded.count, 512)
    }

    func testParserRejectsOversizedPersistedContextFields() throws {
        let oversizedID = String(repeating: "i", count: 513)
        // Two visible characters that take about 10,000 bytes.
        let oversizedPath = "/e" + String(repeating: "\u{301}", count: 5_000)
        let oversizedModel = String(repeating: "m", count: 257)
        let oversizedPlan = String(repeating: "x", count: 129)
        let payload = Data("""
        {"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"\(oversizedID)","cwd":"\(oversizedPath)"}}
        {"timestamp":"2026-05-06T09:00:30.000Z","type":"turn_context","payload":{"turn_id":"\(oversizedID)","cwd":"\(oversizedPath)","model":"\(oversizedModel)"}}
        {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","session_id":"\(oversizedID)","turn_id":"\(oversizedID)","cwd":"\(oversizedPath)","model":"\(oversizedModel)","info":{"last_token_usage":{"total_tokens":42}},"rate_limits":{"plan_type":"\(oversizedPlan)"}}}
        """.utf8)

        let parsed = try CodexLocalUsageTranscriptParser.entries(
            from: payload,
            sourcePath: "/tmp/bounded.jsonl"
        )
        let entry = try XCTUnwrap(parsed.first)

        XCTAssertEqual(entry.sessionID, "bounded")
        XCTAssertNil(entry.turnID)
        XCTAssertNil(entry.projectPath)
        XCTAssertEqual(entry.model, "unknown")
        XCTAssertNil(entry.rateLimits?.planType)
    }

    func testIncrementalReaderReadsOnlyAppendedBytes() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageAppend")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        try makePayload(session: "session-1", total: 100).write(to: file)
        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumFiles: 1,
            maximumBytes: .max
        )
        let originalSize = try XCTUnwrap(first.index.files.values.first).size

        let appended = Data("\n{\"timestamp\":\"2026-05-06T09:02:10.000Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":200,\"cached_input_tokens\":0,\"output_tokens\":0,\"reasoning_output_tokens\":0,\"total_tokens\":200}}}}\n".utf8)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: appended)
        try handle.close()

        let second = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: first.index,
            maximumFiles: 1,
            maximumBytes: .max
        )

        XCTAssertEqual(second.summary.total.entryCount, 2)
        XCTAssertEqual(second.summary.total.totalTokens, 300)
        XCTAssertEqual(second.summary.coverage.bytesRead, UInt64(appended.count))
        let appendedSize = try XCTUnwrap(second.index.files.values.first).size
        XCTAssertGreaterThan(appendedSize, originalSize)
    }

    func testIncrementalReaderRebuildsAfterRotation() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageRotation")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        // Size and time stay the same, so only the inode tells that this is another file.
        let modifiedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try makePayload(session: "old-session", total: 9_999).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumFiles: 1,
            maximumBytes: .max
        )
        let originalState = try XCTUnwrap(first.index.files.values.first)

        let unchanged = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: first.index,
            maximumFiles: 1,
            maximumBytes: .max
        )
        XCTAssertEqual(unchanged.index.files.values.first?.inode, originalState.inode)
        XCTAssertEqual(unchanged.summary.coverage.bytesRead, 0)
        XCTAssertEqual(unchanged.summary.sessions.map(\.id), ["old-session"])
        XCTAssertEqual(unchanged.summary.total.totalTokens, 9_999)

        try makePayload(session: "new-session", total: 7_777).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
        let second = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: unchanged.index,
            maximumFiles: 1,
            maximumBytes: .max
        )

        let replacedState = try XCTUnwrap(second.index.files.values.first)
        XCTAssertNotEqual(replacedState.inode, originalState.inode)
        XCTAssertEqual(replacedState.size, originalState.size)
        XCTAssertEqual(replacedState.modifiedAt, originalState.modifiedAt)
        XCTAssertEqual(second.summary.coverage.bytesRead, originalState.size)
        XCTAssertEqual(second.summary.sessions.map(\.id), ["new-session"])
        XCTAssertEqual(second.summary.total.totalTokens, 7_777)
    }

    func testIncrementalReaderRebuildsAfterInPlaceTruncate() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageTruncate")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        // Inode and time stay the same, so only the smaller size tells that the file was cut.
        let modifiedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try makePayload(session: "old-session", total: 9_999).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumFiles: 1,
            maximumBytes: .max
        )
        let originalState = try XCTUnwrap(first.index.files.values.first)

        let replacement = makePayload(session: "new", total: 7)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: replacement)
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
        let second = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: first.index,
            maximumFiles: 1,
            maximumBytes: .max
        )

        let truncatedState = try XCTUnwrap(second.index.files.values.first)
        XCTAssertEqual(truncatedState.inode, originalState.inode)
        XCTAssertEqual(truncatedState.modifiedAt, originalState.modifiedAt)
        XCTAssertLessThan(truncatedState.size, originalState.size)
        XCTAssertEqual(second.summary.sessions.map(\.id), ["new"])
        XCTAssertEqual(second.summary.total.totalTokens, 7)
    }

    func testIncrementalReaderRebuildsAfterLargerInPlaceRewrite() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageLargerRewrite")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        let original = makePayload(session: "old-session", total: 9_999)
        try original.write(to: file)
        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumFiles: 1,
            maximumBytes: .max
        )
        let originalState = try XCTUnwrap(first.index.files.values.first)
        XCTAssertNotNil(originalState.appendFingerprint)

        var replacement = makePayload(session: "new", total: 7)
        replacement.append(Data("\n{\"type\":\"ignored\",\"payload\":{\"padding\":\"\(String(repeating: "x", count: original.count))\"}}\n".utf8))
        XCTAssertGreaterThan(replacement.count, original.count)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: replacement)
        try handle.close()

        var rewrittenInfo = stat()
        XCTAssertEqual(lstat(file.path, &rewrittenInfo), 0)
        XCTAssertEqual(UInt64(rewrittenInfo.st_ino), originalState.inode)
        let second = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: first.index,
            maximumFiles: 1,
            maximumBytes: .max
        )

        XCTAssertEqual(second.summary.sessions.map(\.id), ["new"])
        XCTAssertEqual(second.summary.total.entryCount, 1)
        XCTAssertEqual(second.summary.total.totalTokens, 7)
    }

    func testDirectoryReaderRejectsJSONLSymlinkOutsideSessionsRoot() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageSymlinkRoot")
        let outside = try makeTemporaryDirectory(prefix: "CodexLocalUsageSymlinkOutside")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let outsideFile = outside.appending(path: "private.jsonl")
        try makePayload(session: "outside", total: 77_777).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "escape.jsonl"),
            withDestinationURL: outsideFile
        )
        XCTAssertThrowsError(
            try CodexLocalUsageDirectoryReader.openSessionFileForReading(
                root.appending(path: "escape.jsonl")
            )
        )

        let scan = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: root,
            previous: nil,
            maximumFiles: 120,
            maximumBytes: .max
        )

        XCTAssertEqual(scan.summary.coverage.discoveredFileCount, 0)
        XCTAssertEqual(scan.summary.total.entryCount, 0)
        XCTAssertTrue(scan.index.entries.isEmpty)
    }

    func testSafeSessionOpenRejectsFileSwappedAfterEnumeration() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageSwap")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        try makePayload(session: "original", total: 10).write(to: file)
        var originalInfo = stat()
        XCTAssertEqual(lstat(file.path, &originalInfo), 0)

        try makePayload(session: "replacement", total: 20).write(to: file, options: .atomic)

        XCTAssertThrowsError(
            try CodexLocalUsageDirectoryReader.openSessionFileForReading(
                file,
                expectedInode: UInt64(originalInfo.st_ino)
            )
        )
    }

    func testIndexStoreRecoversFromCorruptIndex() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageCorrupt")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session.jsonl")
        try makePayload(session: "session-1", total: 42).write(to: file)
        let indexURL = root.appending(path: "index.json")
        try Data("not-json".utf8).write(to: indexURL)
        let store = CodexLocalUsageIndexStore(fileURL: indexURL)

        let summary = try await store.summary(
            in: root,
            maximumFiles: 1,
            maximumBytes: .max
        )

        XCTAssertEqual(summary.total.totalTokens, 42)
        try await assertSavedIndex(at: indexURL, coversSession: "session-1", total: 42, in: root)
    }

    func testIndexStoreRebuildsLegacyIndexVersion() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageLegacyIndex")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appending(path: "session.jsonl")
        try makePayload(session: "session-1", total: 42).write(to: file)
        let initial = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: sessions,
            previous: nil,
            maximumFiles: 1,
            maximumBytes: .max
        )
        let legacyFiles = initial.index.files.mapValues { state in
            CodexLocalUsageFileState(
                path: state.path,
                inode: state.inode,
                size: state.size,
                modifiedAt: state.modifiedAt
            )
        }
        let legacy = CodexLocalUsageIndexSnapshot(
            version: CodexLocalUsageIndex.currentVersion - 1,
            capturedAt: initial.index.capturedAt,
            rootPath: sessions.path,
            files: legacyFiles,
            parserStates: initial.index.parserStates,
            entries: []
        )
        let indexURL = root.appending(path: "index.json")
        let writer = CodexLocalUsageIndexStore(fileURL: indexURL)
        try await writer.save(legacy)
        let store = CodexLocalUsageIndexStore(fileURL: indexURL)

        let summary = try await store.summary(
            in: sessions,
            maximumFiles: 1,
            maximumBytes: .max
        )

        XCTAssertEqual(summary.total.totalTokens, 42)
        try await assertSavedIndex(at: indexURL, coversSession: "session-1", total: 42, in: sessions)
    }

    func testIndexStoreDoesNotRewriteUnchangedIndex() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageNoRewrite")
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // A changed index is due again exactly here, so only the comparison keeps an unchanged one.
        let nextSave = start.addingTimeInterval(1_800)
        let sentinelModificationDate = Date(timeIntervalSince1970: 123_456)
        let extraRow = Data("\n\(tokenRow(last: 7, cumulative: 7))".utf8)

        for isChanged in [false, true] {
            let folder = root.appending(path: isChanged ? "Changed" : "Unchanged", directoryHint: .isDirectory)
            let sessions = folder.appending(path: "Sessions", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            let file = sessions.appending(path: "session.jsonl")
            try (makePayload(session: "session-1", total: 42) + extraRow).write(to: file)
            let indexURL = folder.appending(path: "index.json")
            let store = CodexLocalUsageIndexStore(fileURL: indexURL)
            _ = try await store.summary(in: sessions, capturedAt: start, maximumRetainedEntries: 1)
            let loadedIndex = await CodexLocalUsageIndexStore(fileURL: indexURL).load()
            let stored = try XCTUnwrap(loadedIndex)
            XCTAssertEqual(stored.version, CodexLocalUsageIndex.currentVersion)
            XCTAssertEqual(Array(stored.omittedEntryCountsByFile.values), [1])
            try FileManager.default.setAttributes(
                [.modificationDate: sentinelModificationDate],
                ofItemAtPath: indexURL.path
            )
            if isChanged {
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data("\n\(tokenRow(last: 8, cumulative: 15))".utf8))
                try handle.close()
            } else {
                let unchanged = try CodexLocalUsageDirectoryReader.incrementalSummary(
                    in: sessions,
                    previous: stored,
                    capturedAt: nextSave,
                    maximumRetainedEntries: 1
                ).index
                XCTAssertEqual(unchanged.rootPath, stored.rootPath)
                XCTAssertEqual(unchanged.files, stored.files)
                XCTAssertEqual(unchanged.parserStates, stored.parserStates)
                XCTAssertEqual(unchanged.entries, stored.entries)
                XCTAssertEqual(unchanged.omittedEntryCountsByFile, stored.omittedEntryCountsByFile)
            }

            _ = try await store.summary(in: sessions, capturedAt: nextSave, maximumRetainedEntries: 1)

            let attributes = try FileManager.default.attributesOfItem(atPath: indexURL.path)
            let modificationDate = attributes[.modificationDate] as? Date
            let reloaded = await CodexLocalUsageIndexStore(fileURL: indexURL).load()
            let saved = try XCTUnwrap(reloaded)
            if isChanged {
                XCTAssertNotEqual(modificationDate, sentinelModificationDate)
                XCTAssertEqual(saved.entries.map(\.tokens.totalTokens), [8])
                XCTAssertEqual(Array(saved.omittedEntryCountsByFile.values), [2])
            } else {
                XCTAssertEqual(modificationDate, sentinelModificationDate)
                XCTAssertEqual(saved, stored)
            }
        }
    }

    func testChangedIndexIsWrittenAtMostEveryHalfHour() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageSaveInterval")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try makePayload(session: "session-0", total: 10).write(to: sessions.appending(path: "session-0.jsonl"))
        let indexURL = root.appending(path: "index.json")
        let store = CodexLocalUsageIndexStore(fileURL: indexURL)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await store.summary(in: sessions, capturedAt: start)

        try makePayload(session: "session-1", total: 20).write(to: sessions.appending(path: "session-1.jsonl"))
        let soon = try await store.summary(in: sessions, capturedAt: start.addingTimeInterval(300))
        XCTAssertEqual(soon.total.totalTokens, 30)
        let early = await CodexLocalUsageIndexStore(fileURL: indexURL).load()
        XCTAssertEqual(early?.entries.count, 1)

        // The change is written later, even when nothing else has changed since.
        let unchanged = try await store.summary(in: sessions, capturedAt: start.addingTimeInterval(1_800))
        XCTAssertEqual(unchanged.total.totalTokens, 30)
        XCTAssertEqual(unchanged.coverage.bytesRead, 0)
        let late = await CodexLocalUsageIndexStore(fileURL: indexURL).load()
        XCTAssertEqual(late?.entries.count, 2)
    }

    func testDeletedIndexIsNotBuiltAgainByACancelledScan() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageDelete")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try makePayload(session: "session-1", total: 42).write(to: sessions.appending(path: "session.jsonl"))
        let indexURL = root.appending(path: "index.json")
        let store = CodexLocalUsageIndexStore(fileURL: indexURL)
        _ = try await store.summary(in: sessions)
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexURL.path))
        let interruptedSave = root.appending(path: ".index.json.interrupted.tmp")
        try FileManager.default.copyItem(at: indexURL, to: interruptedSave)

        try await store.deleteIndex()
        XCTAssertFalse(FileManager.default.fileExists(atPath: interruptedSave.path))
        let forgotten = await store.load()
        XCTAssertNil(forgotten)
        let scan: Task<CodexLocalUsageSummary, any Error> = Task {
            while Task.isCancelled == false { await Task.yield() }
            return try await store.summary(in: sessions)
        }
        scan.cancel()
        let result = await scan.result
        XCTAssertThrowsError(try result.get())
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexURL.path))

        // There is nothing left to delete, which is not an error.
        try await store.deleteIndex()
    }

    func testNewIndexStoreDoesNotReadUnchangedFilesAgain() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageRelaunch")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        for index in 0..<16 {
            let file = sessions.appending(path: "session-\(index).jsonl")
            try makePayload(session: "session-\(index)", total: 10).write(to: file)
            // About half of these dates change slightly when they are stored as seconds since 1970.
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceReferenceDate: 800_000_000.1 + Double(index) * 0.000_001)],
                ofItemAtPath: file.path
            )
        }
        let indexURL = root.appending(path: "index.json")
        _ = try await CodexLocalUsageIndexStore(fileURL: indexURL).summary(in: sessions)

        let relaunched = try await CodexLocalUsageIndexStore(fileURL: indexURL).summary(in: sessions)

        XCTAssertEqual(relaunched.coverage.bytesRead, 0)
        XCTAssertEqual(relaunched.total.totalTokens, 160)
    }

    func testForkIdentityAndCommandsSurviveTheSavedIndex() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageForkRelaunch")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appending(path: "fork.jsonl")
        let started = [
            #"{"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"fork","cwd":"/Users/me/Fork"}}"#,
            #"{"type":"event_msg","payload":{"type":"exec_command_end","turn_id":"turn-1","cwd":"/Users/me/Helper"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(started.utf8).write(to: file)
        let indexURL = root.appending(path: "index.json")
        _ = try await CodexLocalUsageIndexStore(fileURL: indexURL).summary(in: sessions)

        // The parent's header arrives only after the index was saved.
        let tokens = #"{"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":42}}}}"#
        let appended = Data(([
            #"{"timestamp":"2026-05-06T08:00:00.000Z","type":"session_meta","payload":{"id":"parent","cwd":"/Users/me/Parent"}}"#,
            tokens, tokens
        ].joined(separator: "\n") + "\n").utf8)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: appended)
        try handle.close()

        let relaunched = try await CodexLocalUsageIndexStore(fileURL: indexURL).summary(in: sessions)

        XCTAssertEqual(relaunched.coverage.bytesRead, UInt64(appended.count))
        XCTAssertEqual(relaunched.sessions.map(\.id), ["fork"])
        XCTAssertEqual(relaunched.projects.map(\.displayName), ["Fork"])
        XCTAssertEqual(relaunched.sessions.first?.commandCount, 1)
        XCTAssertEqual(relaunched.total.totalTokens, 84)
    }

    func testUnreadableSessionsFolderFailsAndKeepsTheSavedIndex() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageUnreadableFolder")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try makePayload(session: "session-1", total: 42).write(
            to: sessions.appending(path: "session.jsonl")
        )
        let indexURL = root.appending(path: "index.json")
        let store = CodexLocalUsageIndexStore(fileURL: indexURL)
        _ = try await store.summary(in: sessions)
        try setPermissions(0o000, at: sessions)
        defer { try? setPermissions(0o700, at: sessions) }

        do {
            _ = try await store.summary(in: sessions)
            XCTFail("Expected an error instead of an empty summary")
        } catch {
            let saved = await CodexLocalUsageIndexStore(fileURL: indexURL).load()
            XCTAssertEqual(saved?.entries.count, 1)
        }
    }

    func testIndexStoreUsesOwnerOnlyFileAndDirectoryPermissions() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsagePermissions")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try makePayload(session: "session-1", total: 42).write(
            to: sessions.appending(path: "session.jsonl")
        )
        let indexDirectory = root.appending(path: "Codexex", directoryHint: .isDirectory)
        let indexURL = indexDirectory.appending(path: "index.json")
        let store = CodexLocalUsageIndexStore(
            fileURL: indexURL,
            secureParentDirectory: true
        )

        _ = try await store.summary(in: sessions, maximumFiles: 1, maximumBytes: .max)

        XCTAssertEqual(try permissions(at: indexDirectory), 0o700)
        XCTAssertEqual(try permissions(at: indexURL), 0o600)
    }

    func testIndexStoreReturnsSummaryWhenIndexCannotBeSaved() async throws {
        let root = try makeTemporaryDirectory(prefix: "CodexLocalUsageSaveFailure")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appending(path: "Sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try makePayload(session: "session-1", total: 42).write(
            to: sessions.appending(path: "session.jsonl")
        )
        let blockedParent = root.appending(path: "not-a-directory")
        try Data("blocked".utf8).write(to: blockedParent)
        let store = CodexLocalUsageIndexStore(
            fileURL: blockedParent.appending(path: "index.json"),
            secureParentDirectory: true
        )

        let summary = try await store.summary(in: sessions, maximumFiles: 1, maximumBytes: .max)
        XCTAssertEqual(summary.total.totalTokens, 42)
        let unchanged = try await store.summary(in: sessions, maximumFiles: 1, maximumBytes: .max)
        XCTAssertEqual(unchanged.coverage.bytesRead, 0)
    }

    func testSecureAtomicFileReplacesContentAndKeepsOwnerOnlyPermissions() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "CodexSecureAtomicFile-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appending(path: "private.json")

        try CodexSecureAtomicFile.write(
            Data("first".utf8),
            to: fileURL,
            secureParentDirectory: true
        )
        try CodexSecureAtomicFile.write(
            Data("replacement".utf8),
            to: fileURL,
            secureParentDirectory: true
        )

        XCTAssertEqual(try Data(contentsOf: fileURL), Data("replacement".utf8))
        XCTAssertEqual(try permissions(at: root), 0o700)
        XCTAssertEqual(try permissions(at: fileURL), 0o600)
    }

    func testSecureAtomicFileReadRejectsOversizedAndSymlinkedFiles() throws {
        let root = try makeTemporaryDirectory(prefix: "CodexSecureRead")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "private.json")
        try Data("12345".utf8).write(to: file)

        XCTAssertThrowsError(try CodexSecureAtomicFile.read(from: file, maximumBytes: 4))
        XCTAssertEqual(
            try CodexSecureAtomicFile.read(from: file, maximumBytes: 5),
            Data("12345".utf8)
        )

        let link = root.appending(path: "private-link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try CodexSecureAtomicFile.read(from: link, maximumBytes: 5))
    }

    func testDefaultSessionsURLUsesLoginHomeInsteadOfSandboxHome() throws {
        let passwd = try XCTUnwrap(getpwuid(getuid()))
        let loginHome = String(cString: passwd.pointee.pw_dir)

        for codexHome: String? in [nil, ""] {
            XCTAssertEqual(
                CodexLocalUsageDirectoryReader.defaultSessionsURL(codexHome: codexHome).path,
                "\(loginHome)/.codex/sessions"
            )
        }
    }

    func testDefaultSessionsURLUsesCodexHomeOverride() {
        XCTAssertEqual(
            CodexLocalUsageDirectoryReader.defaultSessionsURL(codexHome: "/tmp/custom-codex-home").path,
            "/tmp/custom-codex-home/sessions"
        )
    }

    func testUnchangedSessionsBecomeStaleOnlyAfterTwentyFourHours() throws {
        let root = try makeTemporaryDirectory(prefix: "LocalSessionAge")
        defer { try? FileManager.default.removeItem(at: root) }
        try makePayload(session: "sample", total: 42).write(to: root.appending(path: "sample.jsonl"))
        let first = try CodexLocalUsageDirectoryReader.incrementalSummary(in: root, previous: nil)
        let timestamp = try XCTUnwrap(first.index.entries.first?.timestamp)

        for age in [86_400.0, 86_401.0] {
            let next = try CodexLocalUsageDirectoryReader.incrementalSummary(
                in: root, previous: first.index, previousSummary: first.summary,
                capturedAt: timestamp.addingTimeInterval(age)
            )
            XCTAssertEqual(next.summary.coverage.bytesRead, 0)
            XCTAssertEqual(next.summary.total.totalTokens, 42)
            XCTAssertEqual(next.summary.configReport.issues.map(\.kind), age > 86_400 ? [.staleSessionData] : [])
        }
    }

    func testConfigDoctorFlagsMissingSessionData() {
        let report = CodexLocalConfigDoctor.report(
            hasSessionData: false,
            sessionsPath: "/Users/me/.codex/sessions"
        )

        XCTAssertEqual(report.issues.map(\.kind), [.missingSessionData])
        XCTAssertEqual(report.severity, .warning)
    }

    func testConfigDoctorFlagsStaleSessionData() {
        let report = CodexLocalConfigDoctor.report(
            hasSessionData: true,
            sessionsPath: "/Users/me/.codex/sessions",
            latestSessionActivityAt: Date(timeIntervalSince1970: 1_000),
            now: Date(timeIntervalSince1970: 200_000)
        )

        XCTAssertEqual(report.issues.map(\.kind), [.staleSessionData])
        XCTAssertEqual(report.severity, .warning)
    }

    private func entry(
        id: String,
        timestamp: Date,
        sessionID: String,
        project: String?,
        model: String,
        total: Int,
        cached: Int,
        output: Int,
        commandCount: Int
    ) -> CodexLocalUsageEntry {
        CodexLocalUsageEntry(
            id: id,
            timestamp: timestamp,
            sessionID: sessionID,
            turnID: "turn-\(id)",
            projectPath: project,
            model: model,
            tokens: CodexLocalTokenUsage(
                inputTokens: max(0, total - output),
                cachedInputTokens: cached,
                outputTokens: output,
                reasoningOutputTokens: output / 10,
                totalTokens: total
            ),
            sourcePath: "/tmp/\(sessionID).jsonl",
            commandCount: commandCount,
            rateLimits: nil
        )
    }

    private func contextEntry(at timestamp: Date, percent: Double?) -> CodexLocalUsageEntry {
        CodexLocalUsageEntry(
            id: "row-\(timestamp.timeIntervalSince1970)",
            timestamp: timestamp,
            sessionID: "session-1",
            turnID: nil,
            projectPath: "/Users/me/App",
            model: "gpt-5.1-codex-max",
            tokens: CodexLocalTokenUsage(
                inputTokens: 10,
                cachedInputTokens: 0,
                outputTokens: 0,
                reasoningOutputTokens: 0,
                totalTokens: 10
            ),
            sourcePath: "/tmp/session-1.jsonl",
            commandCount: 0,
            rateLimits: CodexLocalRateLimits(
                primary: nil,
                secondary: nil,
                planType: nil,
                contextWindowPercent: percent
            )
        )
    }

    /// Reads the index file through a new store, because the store that wrote it answers from memory.
    private func assertSavedIndex(
        at indexURL: URL,
        coversSession session: String,
        total: Int,
        in sessions: URL,
        line: UInt = #line
    ) async throws {
        let relaunched = CodexLocalUsageIndexStore(fileURL: indexURL)
        let loaded = await relaunched.load()
        let saved = try XCTUnwrap(loaded, line: line)
        XCTAssertEqual(saved.version, CodexLocalUsageIndex.currentVersion, line: line)
        XCTAssertEqual(saved.entries.map(\.sessionID), [session], line: line)
        XCTAssertEqual(saved.entries.map(\.tokens.totalTokens), [total], line: line)

        let unchanged = try await relaunched.summary(in: sessions, maximumFiles: 1, maximumBytes: .max)
        XCTAssertEqual(unchanged.coverage.bytesRead, 0, line: line)
        XCTAssertEqual(unchanged.sessions.map(\.id), [session], line: line)
        XCTAssertEqual(unchanged.total.totalTokens, total, line: line)
    }

    private func tokenRow(last: Int, cumulative: Int) -> String {
        #"{"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(last),"cached_input_tokens":0,"output_tokens":0,"total_tokens":\#(last)},"total_token_usage":{"total_tokens":\#(cumulative)}}}}"#
    }

    private func usageRow(
        second: Int,
        tokens: Int,
        info: String = "",
        payload: String = "",
        line: String = ""
    ) -> String {
        let time = second < 10 ? "0\(second)" : "\(second)"
        return #"{"timestamp":"2026-05-06T09:01:\#(time).123Z","type":"event_msg","payload":{"type":"token_count"\#(payload),"info":{"last_token_usage":{"total_tokens":\#(tokens)}\#(info)}}\#(line)}"#
    }

    /// The index as the next launch finds it.
    private func relaunched(_ index: CodexLocalUsageIndexSnapshot) throws -> CodexLocalUsageIndexSnapshot {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(CodexLocalUsageIndexSnapshot.self, from: encoder.encode(index))
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    /// Replaces the content and keeps the file itself, so its inode stays the same.
    private func overwrite(_ file: URL, with text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func makePayload(session: String, total: Int) -> Data {
        Data("""
        {"timestamp":"2026-05-06T09:00:00.000Z","type":"session_meta","payload":{"id":"\(session)","cwd":"/Users/me/App"}}
        {"timestamp":"2026-05-06T09:01:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\(total),"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":\(total)}}}}
        """.utf8)
    }

    private func makeSession(_ name: String, total: Int, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makePayload(session: name, total: total).write(to: folder.appending(path: "\(name).jsonl"))
    }

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func setPermissions(_ permissions: Int, at url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    private func permissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
    }
}
