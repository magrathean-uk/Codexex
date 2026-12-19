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

    private func snapshot(email: String, at date: Date, used: Double) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: date,
            executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "pro"),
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
        XCTAssertEqual(stateB.forecastSamples.count, 1)
        XCTAssertFalse(stateB.samples.contains { $0.fiveHour?.usedPercent == 60 })

        // Returning to account A restores only A's series.
        let restoredA = await repository.load(snapshot: snapshot(email: "a@example.test", at: now, used: 60), now: now)
        XCTAssertEqual(restoredA.samples.map { $0.fiveHour?.usedPercent }, [40, 50, 60])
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

        let legacy = await store.loadLegacy(now: now)
        XCTAssertEqual(legacy.count, 1)
        XCTAssertNil(legacy.first?.accountScope)

        let next = snapshot(email: "next@example.test", at: now, used: 12)
        let appended = await store.append(snapshot: next, now: now)
        XCTAssertEqual(appended.map { $0.fiveHour?.usedPercent }, [12], "Legacy readings stay out of the next account's series")

        let stillThere = await store.loadLegacy(now: now)
        XCTAssertEqual(stillThere.map { $0.fiveHour?.usedPercent }, [88])
        let repository = CodexHistoryRepository(store: store)
        let state = await repository.load(snapshot: next, now: now)
        XCTAssertEqual(state.forecastSamples.count, 1)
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
