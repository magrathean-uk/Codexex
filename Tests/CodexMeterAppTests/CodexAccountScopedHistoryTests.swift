import XCTest
import CodexMeterCore
@testable import CodexMeterApp

final class CodexAccountScopedHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    // Both synthetic accounts report the very same reset instants.
    private var fiveHourReset: Date { now.addingTimeInterval(3_600) }
    private var weeklyReset: Date { now.addingTimeInterval(3 * 86_400) }

    private func fileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("scoped-history-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("usage-history.json")
    }

    private func snapshot(
        email: String,
        at date: Date,
        used: Double,
        plan: String = "pro",
        workspace: String? = nil
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: date,
            executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: email, planType: plan, workspaceHash: workspace),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: nil, bucket: .codex,
                    primary: CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 300, resetsAt: fiveHourReset),
                    secondary: CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 10_080, resetsAt: weeklyReset)
                )
            ]
        )
    }

    func testAccountsWithIdenticalResetTimesNeverShareReadingsOrEstimates() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let repository = CodexHistoryRepository(store: CodexUsageHistoryStore(fileURL: url))

        var last: CodexHistoryRepositoryState?
        for hour in 0..<3 {
            let date = now.addingTimeInterval(Double(hour - 3) * 3_600)
            last = await repository.append(snapshot: snapshot(email: "a@example.test", at: date, used: 40 + Double(hour) * 10), now: now)
        }
        XCTAssertEqual(last?.samples.count, 3)

        let b = snapshot(email: "b@example.test", at: now, used: 5)
        let stateB = await repository.append(snapshot: b, now: now)
        XCTAssertEqual(stateB.samples.map { $0.fiveHour?.usedPercent }, [5])
        XCTAssertEqual(stateB.insights?.weeklyPace.sampleCount, 1)
        XCTAssertEqual(stateB.insights?.recentPeaks.message, "5H 5% · W 5%", "The peaks of account A stay out")
        XCTAssertFalse(stateB.samples.contains { $0.fiveHour?.usedPercent == 60 })

        // Returning to account A restores only A's series.
        let restoredA = await repository.load(snapshot: snapshot(email: "a@example.test", at: now, used: 60), now: now)
        XCTAssertEqual(restoredA.samples.map { $0.fiveHour?.usedPercent }, [40, 50, 60])
    }

    func testRememberedAccountShowsItsSeriesBeforeAnyReading() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let earlier = CodexHistoryRepository(store: CodexUsageHistoryStore(fileURL: url))
        for (email, used) in [("a@example.invalid", 40.0), ("b@example.invalid", 5)] {
            _ = await earlier.append(snapshot: snapshot(email: email, at: now, used: used), now: now)
        }

        let scope = try XCTUnwrap(snapshot(email: "a@example.invalid", at: now, used: 0).accountScope)
        let relaunched = CodexHistoryRepository(store: CodexUsageHistoryStore(fileURL: url))
        let state = await relaunched.load(scope: CodexAccountScope(rawValue: scope.rawValue), now: now)
        XCTAssertEqual(state.samples.map { $0.fiveHour?.usedPercent }, [40])
        XCTAssertNil(state.insights, "without a reading there is no forecast")
    }

    func testDamagedFileIsStillReportedByTheFirstCheck() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: url)
        let repository = CodexHistoryRepository(store: CodexUsageHistoryStore(fileURL: url))
        let reading = snapshot(email: "a@example.invalid", at: now, used: 20)

        let atLaunch = await repository.load(scope: reading.accountScope, now: now)
        XCTAssertNotNil(atLaunch.failure)
        let firstCheck = await repository.append(snapshot: reading, now: now)
        XCTAssertNotNil(firstCheck.failure)
    }

    func testNoActiveAccountShowsNoSeries() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: url)
        _ = await store.append(snapshot: snapshot(email: "a@example.test", at: now, used: 20), now: now)

        let signedOut = await store.load(now: now, scope: nil)
        XCTAssertTrue(signedOut.isEmpty)
        let all = await store.loadAll(now: now)
        XCTAssertEqual(all.count, 1, "Signing out keeps the series on disk")
    }

    func testReadingsExpireOnDiskWithoutAnActiveAccount() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let recorded = now.addingTimeInterval(-91 * 86_400)
        _ = await CodexUsageHistoryStore(fileURL: url)
            .append(snapshot: snapshot(email: "a@example.test", at: recorded, used: 20), now: recorded)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("capturedAt"))

        let signedOut = await CodexUsageHistoryStore(fileURL: url).load(now: now, scope: nil)

        XCTAssertTrue(signedOut.isEmpty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[]")
    }

    func testFirstWorkspaceTakesTheReadingsStoredForItsEmailOnly() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: url)
        // Without a workspace the mark is the one that earlier versions stored.
        for (email, used) in [("a@example.test", 40.0), ("b@example.test", 70)] {
            _ = await store.append(snapshot: snapshot(email: email, at: now.addingTimeInterval(-3_600), used: used), now: now)
        }
        let personal = snapshot(email: "a@example.test", at: now, used: 50, workspace: "workspace-1")
        let company = snapshot(email: "a@example.test", at: now, used: 5, workspace: "workspace-2")

        let first = await store.append(snapshot: personal, now: now)
        XCTAssertEqual(first.map { $0.fiveHour?.usedPercent }, [40, 50])
        let second = await store.append(snapshot: company, now: now)
        XCTAssertEqual(second.map { $0.fiveHour?.usedPercent }, [5])

        let relaunched = CodexUsageHistoryStore(fileURL: url)
        let companyAgain = await relaunched.load(now: now, scope: company.accountScope)
        XCTAssertEqual(companyAgain.map { $0.fiveHour?.usedPercent }, [5])
        let personalAgain = await relaunched.load(now: now, scope: personal.accountScope)
        XCTAssertEqual(personalAgain.map { $0.fiveHour?.usedPercent }, [40, 50])
        let otherEmail = await relaunched.load(
            now: now, scope: snapshot(email: "b@example.test", at: now, used: 0).accountScope
        )
        XCTAssertEqual(otherEmail.map { $0.fiveHour?.usedPercent }, [70])
    }

    func testFileWithoutPlansIsReadAndANewerFileStaysReadableForEarlierVersions() async throws {
        /// The stored reading as version 2027.1.0 declares it.
        struct EarlierSample: Decodable {
            struct Window: Decodable {
                let usedPercent: Double
                let windowDurationMinutes: Int?
                let resetsAt: Date?
            }
            let id: UUID
            let capturedAt: Date
            let fiveHour: Window?
            let weekly: Window?
            let codexCreditsBalance: String?
            let accountScope: String?
        }
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let current = snapshot(email: "a@example.invalid", at: now, used: 45, plan: " PRO ")
        let scope = try XCTUnwrap(current.accountScope)
        let earlierJSON = """
        [{"id":"6B1F0C1E-5B0B-4C55-9F52-0A6C3B1D7E01","capturedAt":"2027-01-15T07:00:00Z",\
        "fiveHour":{"usedPercent":88,"windowDurationMinutes":300,"resetsAt":"2027-01-15T09:00:00Z"},\
        "weekly":{"usedPercent":44,"windowDurationMinutes":10080,"resetsAt":"2027-01-18T08:00:00Z"},\
        "codexCreditsBalance":"12.50","accountScope":"\(scope.rawValue)"}]
        """
        try Data(earlierJSON.utf8).write(to: url)

        let samples = await CodexUsageHistoryStore(fileURL: url).append(snapshot: current, now: now)

        XCTAssertEqual(samples.map { $0.weekly?.usedPercent }, [44, 45])
        XCTAssertEqual(samples.map(\.planType), [nil, "pro"])
        XCTAssertEqual(samples.first?.codexCreditsBalance, "12.50")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let downgraded = try decoder.decode([EarlierSample].self, from: Data(contentsOf: url))
        XCTAssertEqual(downgraded.map { $0.weekly?.usedPercent }, [44, 45])
        XCTAssertEqual(downgraded.map(\.accountScope), [scope.rawValue, scope.rawValue])
    }

    func testPlanChangeIsRecordedAtOnce() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: url)
        _ = await store.append(snapshot: snapshot(email: "a@example.test", at: now, used: 20, plan: "plus"), now: now)
        let later = now.addingTimeInterval(60)
        let samples = await store.append(snapshot: snapshot(email: "a@example.test", at: later, used: 20), now: later)
        XCTAssertEqual(samples.map(\.planType), ["plus", "pro"])
    }

    func testTwoSpellingsOfOnePlanAreNoPlanChange() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: url)
        _ = await store.append(
            snapshot: snapshot(email: "a@example.test", at: now, used: 20, plan: "SelfServeBusinessUsageBased"),
            now: now
        )
        let later = now.addingTimeInterval(60)
        let samples = await store.append(
            snapshot: snapshot(email: "a@example.test", at: later, used: 20, plan: "SELF_SERVE_BUSINESS_USAGE_BASED"),
            now: later
        )

        XCTAssertEqual(samples.map(\.planType), ["selfservebusinessusagebased"], "The second reading repeats the first.")
    }

    func testLegacyHistoryIsKeptApartAndNotAssignedToTheNextAccount() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A file written before account scoping: no accountScope key at all.
        let legacyJSON = """
        [{"id":"\(UUID().uuidString)","capturedAt":"2027-01-15T07:00:00Z",
          "fiveHour":{"usedPercent":88,"windowDurationMinutes":300,"resetsAt":null},
          "weekly":null,"codexCreditsBalance":null}]
        """
        try Data(legacyJSON.utf8).write(to: url)
        let store = CodexUsageHistoryStore(fileURL: url)

        let legacy = await store.loadAll(now: now)
        XCTAssertEqual(legacy.count, 1)
        XCTAssertNil(legacy.first?.accountScope)

        let next = snapshot(email: "next@example.test", at: now, used: 12)
        let appended = await store.append(snapshot: next, now: now)
        XCTAssertEqual(appended.map { $0.fiveHour?.usedPercent }, [12], "Legacy readings stay out of the next account's series")

        let stillThere = await store.loadAll(now: now).filter { $0.accountScope == nil }
        XCTAssertEqual(stillThere.map { $0.fiveHour?.usedPercent }, [88])
        let repository = CodexHistoryRepository(store: store)
        let state = await repository.load(snapshot: next, now: now)
        XCTAssertEqual(state.samples.map { $0.fiveHour?.usedPercent }, [12])
        XCTAssertEqual(state.insights?.recentPeaks.message, "5H 12% · W 12%")
        XCTAssertEqual(state.unassignedCount, 1, "The person can be told that a stored reading is not shown")
    }

    func testStoredSamplesCarryOnlyAnOpaqueIdentity() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: url)
        _ = await store.append(snapshot: snapshot(email: "private-person@example.test", at: now, used: 20), now: now)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("accountScope"))
        XCTAssertFalse(text.contains("private-person"))
        XCTAssertFalse(text.contains("example.test"))
    }

    func testReadingWithoutAnyAccountIdentityIsNotRecorded() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: url)
        let anonymous = CodexSnapshot(
            capturedAt: now, executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil),
            limits: snapshot(email: "x@example.test", at: now, used: 10).limits
        )
        let result = await store.append(snapshot: anonymous, now: now)
        XCTAssertTrue(result.isEmpty)
        let all = await store.loadAll(now: now)
        XCTAssertTrue(all.isEmpty)
    }

    func testCompactionNeverMergesPeaksAcrossAccounts() async throws {
        let url = fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: url)
        let old = now.addingTimeInterval(-10 * 86_400)
        let a = snapshot(email: "a@example.test", at: old, used: 90)
        let b = snapshot(email: "b@example.test", at: old.addingTimeInterval(60), used: 10)
        _ = await store.append(snapshot: a, now: now)
        _ = await store.append(snapshot: b, now: now)

        let samplesA = await store.load(now: now, scope: a.accountScope)
        let samplesB = await store.load(now: now, scope: b.accountScope)
        XCTAssertEqual(samplesA.map { $0.fiveHour?.usedPercent }, [90])
        XCTAssertEqual(samplesB.map { $0.fiveHour?.usedPercent }, [10])
    }

    // MARK: #186 stored readings, trimming and insights

    private func stored(_ secondsAgo: Double, _ used: Double?, scope: String?, credits: String? = nil) -> CodexUsageHistorySample {
        let window = used.map { CodexUsageHistoryWindow(usedPercent: $0, windowDurationMinutes: 10_080, resetsAt: weeklyReset) }
        return CodexUsageHistorySample(
            capturedAt: now.addingTimeInterval(-secondsAgo),
            fiveHour: window,
            weekly: window,
            codexCreditsBalance: credits,
            accountScope: scope
        )
    }

    private func write(_ samples: [CodexUsageHistorySample], to url: URL, damagedEntry: Bool = false) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var text = String(decoding: try encoder.encode(samples), as: UTF8.self)
        if damagedEntry { text = "[{\"id\":1}," + text.dropFirst() }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testRepositoryInsightsNeedOnlyReadingsThatNameAWindow() async throws {
        let current = snapshot(email: "a@example.test", at: now, used: 30)
        let a = try XCTUnwrap(current.accountScope?.rawValue)
        let b = try XCTUnwrap(snapshot(email: "b@example.test", at: now, used: 30).accountScope?.rawValue)
        let mixed = [
            stored(400, 10, scope: a), stored(300, nil, scope: a, credits: "4.00"),
            stored(200, 20, scope: a), stored(100, 30, scope: a)
        ]
        let otherOwners = [stored(350, 95, scope: b), stored(250, 80, scope: nil)]
        let cases: [(name: String, samples: [CodexUsageHistorySample], damaged: Bool, shown: Int, unassigned: Int)] = [
            ("empty", [], false, 0, 0),
            ("credits only", [stored(200, nil, scope: a, credits: "5.00")], false, 1, 0),
            ("mixed", mixed, false, 4, 0),
            ("recovered", mixed, true, 4, 0),
            ("two accounts", mixed + otherOwners, false, 4, 1)
        ]

        for item in cases {
            let url = fileURL()
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            try write(item.samples, to: url, damagedEntry: item.damaged)

            let state = await CodexHistoryRepository(store: CodexUsageHistoryStore(fileURL: url)).load(snapshot: current, now: now)

            XCTAssertEqual(state.samples.count, item.shown, item.name)
            XCTAssertEqual(state.unassignedCount, item.unassigned, item.name)
            XCTAssertEqual(state.failure != nil, item.damaged, item.name)
            let withWindow = item.samples.filter { $0.accountScope == a && $0.weekly != nil }
            XCTAssertEqual(
                state.insights,
                CodexUsageHistoryAnalytics.insights(snapshot: current, samples: withWindow, now: now),
                item.name
            )
            XCTAssertEqual(state.insights?.weeklyPace.sampleCount, withWindow.count, item.name)
            XCTAssertEqual(
                state.insights?.recentPeaks.message,
                withWindow.isEmpty ? "Building history" : "5H 30% · W 30%",
                item.name
            )
        }
    }

    func testTrimmingKeepsReadingsAndOrderForOneAndForSeveralOwners() async throws {
        let day = 86_400.0
        // The start of a half hour ten days ago, where only the peak of each owner stays.
        let old = now.timeIntervalSince1970 - (((now.timeIntervalSince1970 - 10 * day) / 1_800).rounded(.down) * 1_800)
        func rows(_ owners: [String?]) -> [CodexUsageHistorySample] {
            // Newest first, with two readings at one instant, one compacted half hour and one expired reading.
            let times = [(60.0, 5.0), (120, 4), (120, 3), (old - 60, 9), (old - 30, 2), (91 * day, 1)]
            return times.enumerated().map { stored($1.0, $1.1, scope: owners[$0 % owners.count]) }
        }
        let cases: [(name: String, samples: [CodexUsageHistorySample], kept: [Int])] = [
            ("one owner", rows(["a"]), [3, 1, 2, 0]),
            ("no owner", rows([nil]), [3, 1, 2, 0]),
            ("two owners", rows(["a", "b"]), [4, 3, 2, 1, 0]),
            ("an owner and none", rows([nil, "b"]), [4, 3, 2, 1, 0]),
            ("empty", [], [])
        ]

        for item in cases {
            let url = fileURL()
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            try write(item.samples, to: url)
            let loaded = await CodexUsageHistoryStore(fileURL: url).loadAll(now: now)
            XCTAssertEqual(loaded, item.kept.map { item.samples[$0] }, item.name)
        }
    }

    func testNotificationReceiptsDoNotCrossAccounts() throws {
        let a = try XCTUnwrap(snapshot(email: "a@example.test", at: now, used: 95).accountScope)
        let b = try XCTUnwrap(snapshot(email: "b@example.test", at: now, used: 95).accountScope)
        let reminder = CodexQuotaNotification(
            id: "n", kind: .fiveHourResetSoon, title: "t", body: "b", fingerprint: "same-reset-instant"
        )
        let receiptsA = CodexQuotaNotificationReceipts.empty.scoped(to: a).recording(reminder)
        XCTAssertTrue(receiptsA.scoped(to: a).hasDelivered(reminder))

        let restored = CodexQuotaNotificationReceipts(rawFingerprints: receiptsA.rawFingerprints)
        XCTAssertTrue(restored.scoped(to: a).hasDelivered(reminder))
        XCTAssertFalse(restored.scoped(to: b).hasDelivered(reminder), "Identical reset times must not suppress another account's reminder")
        // Receipts written before scoping do not suppress a scoped account either.
        let legacy = CodexQuotaNotificationReceipts(rawFingerprints: ["fiveHourResetSoon": "same-reset-instant"])
        XCTAssertFalse(legacy.scoped(to: a).hasDelivered(reminder))
    }
}
