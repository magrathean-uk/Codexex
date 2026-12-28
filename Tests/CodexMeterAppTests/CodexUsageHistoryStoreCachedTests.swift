import XCTest
import CodexMeterCore
@testable import CodexMeterApp

final class CodexUsageHistoryStorePersistenceTests: XCTestCase {
    func testAppendSkipsDuplicateWithoutGrowingHistory() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_000_000)
        let snapshot = makeSnapshot(now: now, used: 10)

        let first = await store.append(snapshot: snapshot, now: now)
        let second = await store.append(snapshot: snapshot, now: now.addingTimeInterval(30))

        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
    }

    func testLoadReloadsChangesWrittenByAnotherStoreInstance() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexHistoryReload-\(UUID().uuidString)", isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? FileManager.default.removeItem(at: root) }
        let firstStore = CodexUsageHistoryStore(fileURL: fileURL)
        let secondStore = CodexUsageHistoryStore(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_000_000)
        _ = await firstStore.append(snapshot: makeSnapshot(now: now, used: 10), now: now)
        _ = await secondStore.append(
            snapshot: makeSnapshot(now: now.addingTimeInterval(60), used: 20),
            now: now.addingTimeInterval(60)
        )

        let loaded = await firstStore.loadAll(now: now.addingTimeInterval(60))

        XCTAssertEqual(loaded.map { $0.fiveHour?.usedPercent }, [10, 20])
    }

    func testConcurrentStoreInstancesMergeEveryAppend() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexHistoryConcurrent-\(UUID().uuidString)", isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? FileManager.default.removeItem(at: root) }
        let base = Date(timeIntervalSince1970: 1_000_000)
        let finalNow = base.addingTimeInterval(60)
        let work = (0..<16).map { index in
            (
                CodexUsageHistoryStore(fileURL: fileURL),
                makeSnapshot(now: base.addingTimeInterval(Double(index)), used: Double(index + 1))
            )
        }

        await withTaskGroup(of: Void.self) { group in
            for (store, snapshot) in work {
                group.addTask {
                    _ = await store.append(snapshot: snapshot, now: finalNow)
                }
            }
        }

        let loaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: finalNow)
        XCTAssertEqual(loaded.count, 16)
        XCTAssertEqual(Set(loaded.compactMap { $0.fiveHour?.usedPercent }), Set((1...16).map(Double.init)))
    }

    func testDamagedHistoryIsKeptAsACopyWhileANewOneStarts() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let corrupt = Data("sentinel-corrupt-history".utf8)
        try corrupt.write(to: fileURL)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_000_000)

        let first = await store.appendResult(snapshot: makeSnapshot(now: now, used: 10), now: now)
        XCTAssertEqual(first.samples.count, 1)
        XCTAssertNotNil(first.failure, "the person is told once that earlier readings are gone")
        XCTAssertEqual(try Data(contentsOf: damagedCopy(of: fileURL)), corrupt)

        let later = now.addingTimeInterval(60)
        let second = await store.appendResult(snapshot: makeSnapshot(now: later, used: 20), now: later)
        XCTAssertNil(second.failure)
        let reloaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: later)
        XCTAssertEqual(reloaded.map { $0.fiveHour?.usedPercent }, [10, 20])
    }

    func testOneDamagedEntryDoesNotTakeTheOthersWithIt() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = """
        [{"id":"\(UUID().uuidString)","capturedAt":"1970-01-12T13:00:00Z","fiveHour":{"usedPercent":31}},
         {"id":"\(UUID().uuidString)","capturedAt":"no date"},
         {"id":"\(UUID().uuidString)","capturedAt":"1970-01-12T13:30:00Z","fiveHour":{"usedPercent":32}}]
        """
        try Data(json.utf8).write(to: fileURL)
        let now = Date(timeIntervalSince1970: 1_000_000)

        let rescued = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: now)
        let reloaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: now)

        XCTAssertEqual(rescued.map { $0.fiveHour?.usedPercent }, [31, 32])
        XCTAssertEqual(reloaded, rescued)
        XCTAssertEqual(try Data(contentsOf: damagedCopy(of: fileURL)), Data(json.utf8))
    }

    func testOversizedHistoryIsSetAsideWithoutReadingIt() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(FileManager.default.createFile(atPath: fileURL.path, contents: nil))
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.truncate(atOffset: 32 * 1_024 * 1_024 + 1)
        try handle.close()
        let store = CodexUsageHistoryStore(fileURL: fileURL)

        let loaded = await store.loadAll(now: Date(timeIntervalSince1970: 1_000_000))
        let persistenceFailure = await store.persistenceFailure()

        XCTAssertTrue(loaded.isEmpty)
        let size = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: damagedCopy(of: fileURL).path)[.size] as? NSNumber
        ).uint64Value
        XCTAssertEqual(size, 32 * 1_024 * 1_024 + 1)
        XCTAssertNotNil(persistenceFailure)
    }

    func testSaveThatTheReaderWouldRefuseKeepsTheFileAndTheNewReading() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let later = start.addingTimeInterval(3_600)
        let old = makeSnapshot(now: start, used: 10, email: "history-b@example.test")
        let new = makeSnapshot(now: later, used: 20)
        // The size of a file with both readings, written by a store without a tight limit.
        let measured = CodexUsageHistoryStore(fileURL: fileURL)
        _ = await measured.append(snapshot: old, now: start)
        let oldFile = try Data(contentsOf: fileURL)
        _ = await measured.append(snapshot: new, now: later)
        let fullSize = try UInt64(Data(contentsOf: fileURL).count)

        // At the limit, the file is saved and read back.
        try oldFile.write(to: fileURL)
        let fitting = await CodexUsageHistoryStore(fileURL: fileURL, maximumFileBytes: fullSize)
            .appendResult(snapshot: new, now: later)
        XCTAssertNil(fitting.failure)
        let reloaded = await CodexUsageHistoryStore(fileURL: fileURL, maximumFileBytes: fullSize).loadAll(now: later)
        XCTAssertEqual(reloaded.map { $0.fiveHour?.usedPercent }, [10, 20])

        // One byte over it, the readable file stays and the failure is reported.
        try oldFile.write(to: fileURL)
        let store = CodexUsageHistoryStore(fileURL: fileURL, maximumFileBytes: fullSize - 1)
        let refused = await store.appendResult(snapshot: new, now: later)
        XCTAssertEqual(refused.failure, "Usage history has reached its size limit.")
        XCTAssertEqual(refused.samples.map { $0.fiveHour?.usedPercent }, [20])
        XCTAssertEqual(try Data(contentsOf: fileURL), oldFile)
        let stillFailing = await store.loadResult(now: later, scope: new.accountScope)
        XCTAssertNotNil(stillFailing.failure)
        XCTAssertEqual(stillFailing.samples.map { $0.fiveHour?.usedPercent }, [20])
        let relaunched = CodexUsageHistoryStore(fileURL: fileURL, maximumFileBytes: fullSize - 1)
        let otherOwner = await relaunched.loadResult(now: later, scope: old.accountScope)
        XCTAssertNil(otherOwner.failure)
        XCTAssertEqual(otherOwner.samples.map { $0.fiveHour?.usedPercent }, [10])
        XCTAssertFalse(FileManager.default.fileExists(atPath: damagedCopy(of: fileURL).path))

        // Once the older reading has expired there is room, and the waiting one is saved.
        let expired = start.addingTimeInterval(90 * 86_400 + 1)
        let recovered = await store.loadResult(now: expired, scope: new.accountScope)
        XCTAssertNil(recovered.failure)
        let saved = await CodexUsageHistoryStore(fileURL: fileURL, maximumFileBytes: fullSize - 1).loadAll(now: expired)
        XCTAssertEqual(saved.map { $0.fiveHour?.usedPercent }, [20])
    }

    func testDamagedCopyExpiresWithTheReadingsInIt() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = damagedCopy(of: fileURL)
        try Data("damaged".utf8).write(to: copy)
        let store = CodexUsageHistoryStore(fileURL: fileURL)

        _ = await store.loadAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-91 * 86_400)], ofItemAtPath: copy.path
        )
        _ = await store.loadAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testReadingsTakenWhileTheFileCannotBeWrittenAreSavedLater() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer {
            try? setPermissions(0o700, of: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let start = Date(timeIntervalSince1970: 1_000_000)
        func append(minute: Double, used: Double) async -> CodexUsageHistoryResult {
            let date = start.addingTimeInterval(minute * 60)
            return await store.appendResult(snapshot: makeSnapshot(now: date, used: used), now: date)
        }

        _ = await append(minute: 0, used: 10)
        try setPermissions(0o500, of: folder)
        let second = await append(minute: 5, used: 20)
        let third = await append(minute: 10, used: 30)
        XCTAssertNotNil(second.failure)
        XCTAssertFalse(third.failure?.contains(folder.lastPathComponent) ?? true)
        XCTAssertEqual(third.samples.map { $0.fiveHour?.usedPercent }, [10, 20, 30])

        try setPermissions(0o700, of: folder)
        let fourth = await append(minute: 15, used: 40)
        XCTAssertNil(fourth.failure)
        let reloaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: start.addingTimeInterval(900))
        XCTAssertEqual(reloaded.map { $0.fiveHour?.usedPercent }, [10, 20, 30, 40])
    }

    func testClearRemovesUnsavedReadingsAndEveryCopy() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer {
            try? setPermissions(0o700, of: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_000_000)
        _ = await store.append(snapshot: makeSnapshot(now: now, used: 10), now: now)
        try Data("damaged".utf8).write(to: damagedCopy(of: fileURL))
        try Data("unfinished".utf8).write(to: folder.appendingPathComponent(".usage-history.json.interrupted.tmp"))
        try setPermissions(0o500, of: folder)
        _ = await store.append(snapshot: makeSnapshot(now: now.addingTimeInterval(60), used: 20), now: now.addingTimeInterval(60))
        try setPermissions(0o700, of: folder)

        try await store.clear()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [".usage-history.json.lock"])
        let after = now.addingTimeInterval(120)
        _ = await store.append(snapshot: makeSnapshot(now: after, used: 30), now: after)
        let reloaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: after)
        XCTAssertEqual(reloaded.map { $0.fiveHour?.usedPercent }, [30])
    }

    func testNextSaveRemovesWhatAnInterruptedSaveLeftBehind() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let leftover = folder.appendingPathComponent(".usage-history.json.interrupted.tmp")
        let unrelated = folder.appendingPathComponent(".other.json.interrupted.tmp")
        for url in [leftover, unrelated] { try Data("unfinished".utf8).write(to: url) }
        let now = Date(timeIntervalSince1970: 1_000_000)

        _ = await CodexUsageHistoryStore(fileURL: fileURL).append(snapshot: makeSnapshot(now: now, used: 10), now: now)

        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testStartWithAClockThatIsBehindDeletesNothing() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(now: now, used: 10)
        _ = await CodexUsageHistoryStore(fileURL: fileURL).append(snapshot: snapshot, now: now)

        _ = await CodexUsageHistoryStore(fileURL: fileURL).load(now: Date(timeIntervalSince1970: 978_307_200), scope: nil)

        let kept = await CodexUsageHistoryStore(fileURL: fileURL).load(now: now, scope: snapshot.accountScope)
        XCTAssertEqual(kept.count, 1)
    }

    func testRescueThatWasInterruptedIsRepeated() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(now: now, used: 10)
        _ = await CodexUsageHistoryStore(fileURL: fileURL).append(snapshot: snapshot, now: now)
        let damaged = try String(contentsOf: fileURL, encoding: .utf8).dropLast() + #",{"broken":1}]"#
        // The state after the copy was made and before the new file replaced the damaged one.
        try Data(damaged.utf8).write(to: fileURL)
        try FileManager.default.linkItem(at: fileURL, to: damagedCopy(of: fileURL))

        let rescued = await CodexUsageHistoryStore(fileURL: fileURL).load(now: now, scope: snapshot.accountScope)

        XCTAssertEqual(rescued.count, 1)
        XCTAssertEqual(try Data(contentsOf: damagedCopy(of: fileURL)), Data(damaged.utf8))
    }

    private func makeHistoryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("usage-history.json")
    }

    private func damagedCopy(of fileURL: URL) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("usage-history.json.damaged")
    }

    private func setPermissions(_ permissions: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: permissions)], ofItemAtPath: url.path)
    }

    private func makeSnapshot(
        now: Date,
        used: Double,
        email: String = "history-a@example.test"
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: now,
            executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: email, planType: nil),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: nil,
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: used,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(3600)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: used,
                        windowDurationMinutes: 10_080,
                        resetsAt: now.addingTimeInterval(604800)
                    )
                )
            ]
        )
    }
}
