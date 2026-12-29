import XCTest
import CodexMeterCore
@testable import CodexMeterApp

private struct FileMark: Equatable {
    let inode: UInt64
    let changedAt: Date
}

final class CodexUsageHistoryStorePersistenceTests: XCTestCase {
    func testAppendSkipsDuplicateWithoutGrowingHistory() async throws {
        let fileURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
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

    func testARepeatedReadingRemovesWhatHasExpiredAndOtherwiseWritesNothing() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let unassigned = makeSample(at: now.addingTimeInterval(-90 * 86_400), scope: nil)
        let otherAccount = makeSample(at: now.addingTimeInterval(-86_400), scope: "synthetic-other-account")
        try write([unassigned, otherAccount], to: fileURL)
        let copy = damagedCopy(of: fileURL)
        try Data("damaged".utf8).write(to: copy)
        try FileManager.default.setAttributes([.modificationDate: unassigned.capturedAt], ofItemAtPath: copy.path)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let snapshot = makeSnapshot(now: now, used: 10)
        let current = await store.append(snapshot: snapshot, now: now)
        let firstSave = try fileMark(of: fileURL)

        let atNinetyDays = await store.appendResult(snapshot: snapshot, now: now)
        XCTAssertEqual(atNinetyDays.unassignedCount, 1)
        XCTAssertEqual(try fileMark(of: fileURL), firstSave, "nothing expired, so nothing is written")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))

        let oneSecondOver = await store.appendResult(snapshot: snapshot, now: now.addingTimeInterval(1))
        XCTAssertEqual(oneSecondOver.samples, current)
        XCTAssertEqual(oneSecondOver.unassignedCount, 0)
        XCTAssertNil(oneSecondOver.failure)
        XCTAssertEqual(try storedSamples(in: fileURL), [otherAccount] + current)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))

        let secondSave = try fileMark(of: fileURL)
        XCTAssertNotEqual(secondSave, firstSave)
        _ = await store.append(snapshot: snapshot, now: now.addingTimeInterval(2))
        XCTAssertEqual(try fileMark(of: fileURL), secondSave)
    }

    func testACheckWithoutAnAccountIdentityRemovesWhatHasExpired() async throws {
        let fileURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let unassigned = makeSample(at: now.addingTimeInterval(-90 * 86_400), scope: nil)
        let account = makeSample(at: now.addingTimeInterval(-86_400), scope: "synthetic-account")
        try write([unassigned, account], to: fileURL)
        let copy = damagedCopy(of: fileURL)
        try Data("damaged".utf8).write(to: copy)
        try FileManager.default.setAttributes([.modificationDate: unassigned.capturedAt], ofItemAtPath: copy.path)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let snapshot = CodexSnapshot(
            capturedAt: now,
            executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: nil),
            limits: makeSnapshot(now: now, used: 10).limits)
        XCTAssertNil(snapshot.accountScope)

        let atNinetyDays = await store.appendResult(snapshot: snapshot, now: now)
        XCTAssertEqual(atNinetyDays.unassignedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))

        let oneSecondOver = await store.appendResult(snapshot: snapshot, now: now.addingTimeInterval(1))
        XCTAssertTrue(oneSecondOver.samples.isEmpty, "the reading belongs to nobody, so it is not recorded or shown")
        XCTAssertNil(oneSecondOver.failure)
        XCTAssertEqual(oneSecondOver.unassignedCount, 0)
        XCTAssertEqual(try storedSamples(in: fileURL), [account])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testARepeatedReadingWithAClockThatIsBehindKeepsTheLaterReadings() async throws {
        let fileURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(now: now, used: 10)
        _ = await CodexUsageHistoryStore(fileURL: fileURL).append(snapshot: snapshot, now: now)
        let later = makeSample(at: now.addingTimeInterval(3_600), scope: "synthetic-other-account")
        let stored = try storedSamples(in: fileURL) + [later]
        try write(stored, to: fileURL)

        let repeated = await CodexUsageHistoryStore(fileURL: fileURL).append(snapshot: snapshot, now: now)

        XCTAssertEqual(repeated.count, 1)
        XCTAssertEqual(try storedSamples(in: fileURL), stored)
    }

    func testExpiredReadingsLeaveWithTheNextRepeatAfterAFailedSave() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer {
            try? setPermissions(0o700, of: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try write([makeSample(at: now.addingTimeInterval(-90 * 86_400), scope: nil)], to: fileURL)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let snapshot = makeSnapshot(now: now, used: 10)
        let current = await store.append(snapshot: snapshot, now: now)

        try setPermissions(0o500, of: folder)
        let failed = await store.appendResult(snapshot: snapshot, now: now.addingTimeInterval(1))
        XCTAssertNotNil(failed.failure)
        XCTAssertEqual(failed.samples, current)
        XCTAssertEqual(failed.unassignedCount, 1, "the reading is still stored")
        XCTAssertEqual(try storedSamples(in: fileURL).count, 2)

        try setPermissions(0o700, of: folder)
        let repeated = await store.appendResult(snapshot: snapshot, now: now.addingTimeInterval(2))
        XCTAssertNil(repeated.failure)
        XCTAssertEqual(repeated.unassignedCount, 0)
        XCTAssertEqual(try storedSamples(in: fileURL), current)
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

    func testRefreshWithAClockThatIsBehindKeepsTheReadingsOfEveryOwner() async throws {
        let fileURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let noon = Date(timeIntervalSince1970: 1_800_000_000)
        let behind = noon.addingTimeInterval(-3_600)
        let unassigned = """
        [{"id":"\(UUID().uuidString)","capturedAt":"\(noon.ISO8601Format())","fiveHour":{"usedPercent":77}}]
        """
        try Data(unassigned.utf8).write(to: fileURL)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let readingA = makeSnapshot(now: noon, used: 10)
        let readingB = makeSnapshot(now: noon, used: 70, email: "history-b@example.test")
        for reading in [readingA, readingB] { _ = await store.append(snapshot: reading, now: noon) }

        // The second store has its own cache, as after a relaunch or in a second process.
        let second = CodexUsageHistoryStore(fileURL: fileURL)
        let early = await store.append(snapshot: makeSnapshot(now: behind, used: 20), now: behind)
        let repeated = await second.append(
            snapshot: makeSnapshot(now: behind.addingTimeInterval(60), used: 20, resetFrom: behind),
            now: behind.addingTimeInterval(60)
        )
        let changed = await second.append(
            snapshot: makeSnapshot(now: behind.addingTimeInterval(120), used: 25), now: behind.addingTimeInterval(120)
        )
        let whileBehind = await second.loadResult(now: behind.addingTimeInterval(120), scope: readingB.accountScope)

        XCTAssertEqual(early.map { $0.fiveHour?.usedPercent }, [20], "a reading from the future is not current")
        XCTAssertEqual(repeated.map { $0.fiveHour?.usedPercent }, [20])
        XCTAssertEqual(changed.map { $0.fiveHour?.usedPercent }, [20, 25])
        XCTAssertEqual(whileBehind.samples, [])

        let relaunched = CodexUsageHistoryStore(fileURL: fileURL)
        let resultA = await relaunched.loadResult(now: noon, scope: readingA.accountScope)
        let resultB = await relaunched.loadResult(now: noon, scope: readingB.accountScope)
        XCTAssertEqual(resultA.samples.map { $0.fiveHour?.usedPercent }, [20, 25, 10])
        XCTAssertEqual(resultB.samples.map { $0.fiveHour?.usedPercent }, [70])
        XCTAssertEqual(resultB.unassignedCount, 1)
    }

    func testAReadingCountsAsCurrentUpToFiveMinutesAheadOfTheClock() async throws {
        let fileURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        for (offset, used) in [(300.0, 30.0), (301, 31)] {
            let date = clock.addingTimeInterval(offset)
            _ = await store.append(snapshot: makeSnapshot(now: date, used: used), now: date)
        }

        let current = await store.append(snapshot: makeSnapshot(now: clock, used: 10), now: clock)
        let later = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: clock.addingTimeInterval(1))

        XCTAssertEqual(current.map { $0.fiveHour?.usedPercent }, [10, 30])
        XCTAssertEqual(later.map { $0.fiveHour?.usedPercent }, [10, 30, 31])
    }

    func testAFailedSaveWhileTheClockIsBehindLosesNoReading() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer {
            try? setPermissions(0o700, of: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let noon = Date(timeIntervalSince1970: 1_800_000_000)
        let behind = noon.addingTimeInterval(-600)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let saved = noon.addingTimeInterval(-60)
        _ = await store.append(snapshot: makeSnapshot(now: saved, used: 10), now: saved)
        try setPermissions(0o500, of: folder)
        _ = await store.append(snapshot: makeSnapshot(now: noon, used: 20), now: noon)
        // The same percentages and resets as the unsaved reading, which is no reason to skip this one.
        let failed = await store.appendResult(snapshot: makeSnapshot(now: behind, used: 20, resetFrom: noon), now: behind)
        XCTAssertNotNil(failed.failure)
        XCTAssertEqual(failed.samples.map(\.capturedAt), [behind])

        try setPermissions(0o700, of: folder)
        let retried = await store.loadResult(now: behind, scope: makeSnapshot(now: noon, used: 0).accountScope)
        XCTAssertNil(retried.failure)
        XCTAssertEqual(retried.samples.map(\.capturedAt), [behind])
        let reloaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: noon)
        XCTAssertEqual(reloaded.map(\.capturedAt), [behind, saved, noon])
    }

    func testReadingsStillExpireWhileTheClockIsBehind() async throws {
        let fileURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let noon = Date(timeIntervalSince1970: 1_800_000_000)
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let expiring = noon.addingTimeInterval(-90 * 86_400)
        for date in [expiring, noon] { _ = await store.append(snapshot: makeSnapshot(now: date, used: 10), now: date) }

        _ = await store.load(now: noon.addingTimeInterval(-3_600), scope: nil)
        let before = try storedDates(in: fileURL)
        _ = await store.append(snapshot: makeSnapshot(now: noon.addingTimeInterval(3_600), used: 20), now: noon.addingTimeInterval(3_600))
        _ = await store.load(now: noon.addingTimeInterval(1_800), scope: nil)

        XCTAssertEqual(before, [expiring, noon])
        XCTAssertEqual(try storedDates(in: fileURL), [noon, noon.addingTimeInterval(3_600)])
    }

    func testRescueThatWasInterruptedIsRepeated() async throws {
        let fileURL = try makeHistoryFolder()
        let folder = fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(now: now, used: 10)
        let original = await CodexUsageHistoryStore(fileURL: fileURL).append(snapshot: snapshot, now: now)
        XCTAssertEqual(original.count, 1)
        let damaged = try String(contentsOf: fileURL, encoding: .utf8).dropLast() + #",{"broken":1}]"#
        // The state after the copy was made and before the new file replaced the damaged one.
        try Data(damaged.utf8).write(to: fileURL)
        // Its age is judged by `now`, not by the clock of the computer that runs the test.
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: fileURL.path)
        try FileManager.default.linkItem(at: fileURL, to: damagedCopy(of: fileURL))

        let rescued = await CodexUsageHistoryStore(fileURL: fileURL)
            .loadResult(now: now, scope: snapshot.accountScope)

        XCTAssertEqual(rescued.samples, original)
        XCTAssertNotNil(rescued.failure)
        XCTAssertEqual(try storedSamples(in: fileURL), original, "the active file no longer holds the broken entry")
        XCTAssertNotEqual(
            try fileMark(of: fileURL).inode, try fileMark(of: damagedCopy(of: fileURL)).inode,
            "a later change to the history does not reach the copy")
        XCTAssertEqual(try Data(contentsOf: damagedCopy(of: fileURL)), Data(damaged.utf8))

        let nextLaunch = await CodexUsageHistoryStore(fileURL: fileURL)
            .loadResult(now: now, scope: snapshot.accountScope)
        XCTAssertEqual(nextLaunch.samples, original)
        XCTAssertNil(nextLaunch.failure, "the damage is reported once")
        XCTAssertEqual(try Data(contentsOf: damagedCopy(of: fileURL)), Data(damaged.utf8))
    }

    func testTakenOverReadingsAreShownWhenANewReadingDoesNotFit() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = makeSnapshot(now: now, used: 20, planType: String(repeating: "x", count: 1_000), workspace: "workspace-1")
        let mark = try XCTUnwrap(first.accountScope?.legacyRawValue)
        let earlier = makeSample(at: now.addingTimeInterval(-3_600), scope: mark)

        // At a check.
        let checkURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: checkURL.deletingLastPathComponent()) }
        try write([earlier], to: checkURL)
        let checked = await CodexUsageHistoryStore(fileURL: checkURL, maximumFileBytes: 700)
            .appendResult(snapshot: first, now: now)
        XCTAssertNotNil(checked.failure)
        XCTAssertEqual(checked.samples.map { $0.fiveHour?.usedPercent }, [70, 20])

        // At a load, while the reading of another account is waiting.
        let loadURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: loadURL.deletingLastPathComponent()) }
        let store = CodexUsageHistoryStore(fileURL: loadURL, maximumFileBytes: 700)
        let waiting = makeSnapshot(
            now: now, used: 30, email: "history-b@example.test", planType: String(repeating: "x", count: 1_000))
        _ = await store.append(snapshot: waiting, now: now)
        try write([earlier], to: loadURL)

        let loaded = await store.load(now: now, scope: first.accountScope)

        XCTAssertEqual(loaded.map(\.id), [earlier.id])
        XCTAssertEqual(try storedSamples(in: loadURL).map(\.accountScope), [first.accountScope?.rawValue])
    }

    func testAReadingThatDoesNotFitTakesNoStoredReadingsPlace() async throws {
        let fileURL = try makeHistoryFolder()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(now: now, used: 30, planType: String(repeating: "x", count: 1_000))
        let scope = try XCTUnwrap(snapshot.accountScope?.rawValue)
        // Two readings of one half hour, old enough to be compacted: a peak and a lower reading after a reset.
        let halfHour = now.addingTimeInterval(-10 * 86_400)
        let stored = [(60.0, 90.0), (120, 5)].map { offset, used in
            CodexUsageHistorySample(
                capturedAt: halfHour.addingTimeInterval(offset),
                fiveHour: CodexUsageHistoryWindow(usedPercent: used, windowDurationMinutes: 300, resetsAt: nil),
                weekly: nil,
                accountScope: scope)
        }
        try write(stored, to: fileURL)

        let refused = await CodexUsageHistoryStore(fileURL: fileURL, maximumFileBytes: 700)
            .appendResult(snapshot: snapshot, now: now)

        XCTAssertNotNil(refused.failure)
        XCTAssertEqual(refused.samples.map { $0.fiveHour?.usedPercent }, [90, 5, 30])
        XCTAssertEqual(try storedSamples(in: fileURL), stored)
    }

    private func makeHistoryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("usage-history.json")
    }

    private func storedDates(in fileURL: URL) throws -> [Date] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([CodexUsageHistorySample].self, from: Data(contentsOf: fileURL)).map(\.capturedAt)
    }

    private func damagedCopy(of fileURL: URL) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("usage-history.json.damaged")
    }

    /// A save replaces the file, so this changes with every write.
    private func fileMark(of url: URL) throws -> FileMark {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return FileMark(
            inode: try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber).uint64Value,
            changedAt: try XCTUnwrap(attributes[.modificationDate] as? Date))
    }

    private func storedSamples(in fileURL: URL) throws -> [CodexUsageHistorySample] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([CodexUsageHistorySample].self, from: Data(contentsOf: fileURL))
    }

    private func write(_ samples: [CodexUsageHistorySample], to fileURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(samples).write(to: fileURL, options: .atomic)
    }

    private func makeSample(at date: Date, scope: String?) -> CodexUsageHistorySample {
        CodexUsageHistorySample(
            capturedAt: date,
            fiveHour: CodexUsageHistoryWindow(usedPercent: 70, windowDurationMinutes: 300, resetsAt: nil),
            weekly: nil,
            accountScope: scope)
    }

    private func setPermissions(_ permissions: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: permissions)], ofItemAtPath: url.path)
    }

    /// `resetFrom` is the time from which the resets are counted, when it differs from the time of the reading.
    private func makeSnapshot(
        now: Date,
        used: Double,
        email: String = "history-a@example.test",
        resetFrom: Date? = nil,
        planType: String? = nil,
        workspace: String? = nil
    ) -> CodexSnapshot {
        let resetBase = resetFrom ?? now
        return CodexSnapshot(
            capturedAt: now,
            executablePath: "test",
            account: CodexAccount(
                authType: "chatGPT",
                email: email,
                planType: planType,
                workspaceHash: CodexAccountScope.workspaceHash(accountID: workspace)
            ),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: nil,
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: used,
                        windowDurationMinutes: 300,
                        resetsAt: resetBase.addingTimeInterval(3600)
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: used,
                        windowDurationMinutes: 10_080,
                        resetsAt: resetBase.addingTimeInterval(604800)
                    )
                )
            ]
        )
    }
}
