import Darwin
import Foundation
import CodexMeterCore
import OSLog

private let codexUsageHistoryLog = Logger(
    subsystem: "com.magrathean.CodexexApp",
    category: "history"
)

private final class CodexUsageHistoryProcessLockRegistry: @unchecked Sendable {
    static let shared = CodexUsageHistoryProcessLockRegistry()

    private let registryLock = NSLock()
    private var locks: [String: NSLock] = [:]

    func lock(for path: String) -> NSLock {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let existing = locks[path] { return existing }
        let created = NSLock()
        locks[path] = created
        return created
    }
}

struct CodexUsageHistorySample: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let capturedAt: Date
    let fiveHour: CodexUsageHistoryWindow?
    let weekly: CodexUsageHistoryWindow?
    let codexCreditsBalance: String?
    /// Opaque local account identity (a hash, never the email). Nil for history recorded before
    /// accounts were tracked; such samples are kept but never feed a current account's estimates.
    let accountScope: String?
    /// The plan whose allowance the percentages describe. Nil when an earlier version wrote the
    /// reading or the provider named no plan.
    let planType: String?

    init(
        id: UUID = UUID(),
        capturedAt: Date,
        fiveHour: CodexUsageHistoryWindow?,
        weekly: CodexUsageHistoryWindow?,
        codexCreditsBalance: String? = nil,
        accountScope: String? = nil,
        planType: String? = nil
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.codexCreditsBalance = codexCreditsBalance
        self.accountScope = accountScope
        self.planType = planType
    }

    fileprivate func copy(id: UUID, accountScope: String?) -> CodexUsageHistorySample {
        CodexUsageHistorySample(
            id: id,
            capturedAt: capturedAt,
            fiveHour: fiveHour,
            weekly: weekly,
            codexCreditsBalance: codexCreditsBalance,
            accountScope: accountScope,
            planType: planType
        )
    }
}

struct CodexUsageHistoryWindow: Codable, Sendable, Equatable {
    let usedPercent: Double
    let windowDurationMinutes: Int?
    let resetsAt: Date?

    init(usedPercent: Double, windowDurationMinutes: Int?, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.windowDurationMinutes = windowDurationMinutes
        self.resetsAt = resetsAt
    }

    init(from window: CodexQuotaWindow) {
        self.usedPercent = window.usedPercent
        self.windowDurationMinutes = window.windowDurationMinutes
        self.resetsAt = window.resetsAt
    }
}

/// Samples plus whether reading or saving them failed. A failure is reported beside the samples
/// so a failed load is never mistaken for an account with no history.
struct CodexUsageHistoryResult: Sendable, Equatable {
    let samples: [CodexUsageHistorySample]
    let failure: String?
    /// Stored readings that name no account, because a version without accounts wrote them. They
    /// stay on disk until they expire and are shown for nobody.
    let unassignedCount: Int
}

/// Tells whether the history file is still the one that was read or written last.
private struct CodexUsageHistoryFileMark: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
}

private struct CodexOversizedHistoryError: Error {}

/// Whether the store may use its file. It answers at once, also while the store is busy, so a call that
/// waits its turn finds it closed.
private final class CodexUsageHistoryGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isClosed = false
    private var discardsUnsaved = false
    private var generation = 0

    var currentGeneration: Int { lock.withLock { generation } }

    func close() {
        lock.withLock {
            isClosed = true
            generation += 1
        }
    }

    func reopen(discardingUnsaved: Bool) {
        lock.withLock {
            isClosed = false
            if discardingUnsaved { discardsUnsaved = true }
        }
    }

    /// Nil while closed, and for work asked for before the last close. Otherwise whether to forget what is only
    /// in memory, which is asked for once.
    func enter(generation asked: Int?) -> Bool? {
        lock.withLock {
            guard isClosed == false, asked == nil || asked == generation else { return nil }
            defer { discardsUnsaved = false }
            return discardsUnsaved
        }
    }
}

/// One entry of a damaged file. An entry that cannot be read does not take the others with it.
private struct CodexRescuedHistoryEntry: Decodable {
    let sample: CodexUsageHistorySample?

    init(from decoder: Decoder) throws {
        sample = try? CodexUsageHistorySample(from: decoder)
    }
}

actor CodexUsageHistoryStore {
    private let fileManager: FileManager
    private let fileURL: URL
    private let secureParentDirectory: Bool
    private let retention: TimeInterval = 90 * 24 * 60 * 60
    private let futureTolerance: TimeInterval = 5 * 60
    private let fullResolutionRetention: TimeInterval = 7 * 24 * 60 * 60
    private let compactedBucketDuration: TimeInterval = 30 * 60
    private let duplicateSampleInterval: TimeInterval = 15 * 60
    private let hardSampleCap = 10_000
    /// For reading and writing: a larger file would be set aside as damaged at the next start.
    private let maximumHistoryFileBytes: UInt64
    private let unsavedSampleCap = 1_000
    private var persistenceFailureDescription: String?
    /// Set when a damaged file was replaced, and handed out once.
    private var damageReport: String?
    /// The content of the file as last read or written; valid only while the file keeps its mark.
    private var cached: (mark: CodexUsageHistoryFileMark, samples: [CodexUsageHistorySample])?
    /// Readings that no save has stored yet. They join the file with the next save that works.
    private var unsavedSamples: [CodexUsageHistorySample] = []
    private nonisolated let gate = CodexUsageHistoryGate()

    /// The last file that could not be decoded. Deleted by `clear()` and once every reading in it has expired.
    private var damagedFileURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("\(fileURL.lastPathComponent).damaged")
    }

    init(
        fileManager: FileManager = .default,
        fileURL: URL? = nil,
        secureParentDirectory: Bool? = nil,
        maximumFileBytes: UInt64 = 32 * 1_024 * 1_024
    ) {
        self.fileManager = fileManager
        self.maximumHistoryFileBytes = maximumFileBytes
        self.secureParentDirectory = secureParentDirectory ?? (fileURL == nil)
        if let fileURL {
            self.fileURL = fileURL
            return
        }

        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let directory = applicationSupport.appendingPathComponent("Codexex", isDirectory: true)
        self.fileURL = directory.appendingPathComponent("usage-history.json")
    }

    /// Keeps the file and its folder untouched from now on, because a reset is about to delete them. One call
    /// can still be running: `finishRunningCall()` returns after it.
    nonisolated func close() { gate.close() }

    /// The reset did not finish. `discardingUnsaved` forgets the readings in memory, because the reset had
    /// already deleted data and they must not come back with the next save.
    nonisolated func reopen(discardingUnsaved: Bool) { gate.reopen(discardingUnsaved: discardingUnsaved) }

    /// Take this when work is asked for and pass it on. A later close then rejects the work, also after a reopen.
    nonisolated var generation: Int { gate.currentGeneration }

    /// Each call uses the file without giving way to another one, so this one comes after a call that runs now.
    func finishRunningCall() {}

    /// False while the store is closed, and for work from before the last close.
    private func enter(generation: Int? = nil) -> Bool {
        guard let discardsUnsaved = gate.enter(generation: generation) else { return false }
        if discardsUnsaved {
            unsavedSamples.removeAll()
            cached = nil
            persistenceFailureDescription = nil
            damageReport = nil
        }
        return true
    }

    /// Samples for one account. With no active account the series is empty; other accounts'
    /// samples and unassigned legacy samples stay on disk but are never returned here.
    func load(
        now: Date = Date(), scope: CodexAccountScope?, generation: Int? = nil
    ) async -> [CodexUsageHistorySample] {
        // Without an account the file is read as well, so that expired readings leave it.
        let samples = loadSamples(now: now, scope: scope, generation: generation)
        guard let scope else { return [] }
        return samples.filter { $0.accountScope == scope.rawValue }
    }

    func loadResult(now: Date = Date(), scope: CodexAccountScope?) async -> CodexUsageHistoryResult {
        let samples = await load(now: now, scope: scope)
        return CodexUsageHistoryResult(
            samples: samples,
            failure: scope == nil ? nil : takeFailure(),
            unassignedCount: unassignedCount
        )
    }

    /// `loadResult` for the launch, before the first check. The report of a damaged file is handed out only
    /// once, so it is left for that check.
    func launchResult(now: Date = Date(), scope: CodexAccountScope?) async -> CodexUsageHistoryResult {
        let samples = await load(now: now, scope: scope)
        return CodexUsageHistoryResult(
            samples: samples,
            failure: scope == nil ? nil : persistenceFailure(),
            unassignedCount: unassignedCount
        )
    }

    func appendResult(
        snapshot: CodexSnapshot, now: Date = Date(), generation: Int? = nil
    ) async -> CodexUsageHistoryResult {
        let samples = await append(snapshot: snapshot, now: now, generation: generation)
        return CodexUsageHistoryResult(samples: samples, failure: takeFailure(), unassignedCount: unassignedCount)
    }

    /// Every stored sample, whatever its owner. Not for display or estimates.
    func loadAll(now: Date = Date()) async -> [CodexUsageHistorySample] {
        loadSamples(now: now, scope: nil)
    }

    private func loadSamples(
        now: Date, scope: CodexAccountScope?, generation: Int? = nil
    ) -> [CodexUsageHistorySample] {
        guard enter(generation: generation) else { return [] }
        do {
            return try withExclusiveFileLock {
                removeExpiredDamagedCopyLocked(now: now)
                let stored = try readSamplesLocked()
                let known = addingUnsaved(to: stored)
                let assigned = assigningEarlierReadings(in: known, to: scope)
                let samples = trim(assigned, now: now)
                let kept = samples + readingsAheadOfClock(in: assigned, now: now)
                if kept != stored {
                    // Without a save the file still offers the earlier readings to every workspace, so none gets them.
                    // A save that does not fit still stores the new marks, which the cache then holds.
                    guard saveLocked(kept, assigned: assigned, now: now) else { return trim(addingUnsaved(to: cached?.samples ?? stored), now: now, includeSavedLatest: true) }
                } else {
                    unsavedSamples.removeAll()
                    persistenceFailureDescription = nil
                }
                return samples
            }
        } catch {
            recordPersistenceFailure(error, operation: "load")
            return trim(addingUnsaved(to: cached?.samples ?? []), now: now)
        }
    }

    func append(
        snapshot: CodexSnapshot, now: Date = Date(), generation: Int? = nil
    ) async -> [CodexUsageHistorySample] {
        let fiveHour = snapshot.codexLimit?.fiveHourWindow.map(CodexUsageHistoryWindow.init(from:))
        let weekly = snapshot.codexLimit?.weeklyWindow.map(CodexUsageHistoryWindow.init(from:))
        let codexCreditsBalance = snapshot.codexLimit?.credits?.balance
        let scope = snapshot.accountScope
        // A reading without an account identity cannot be attributed, so it is not recorded. What has expired
        // still leaves the file.
        guard let scope else { return await load(now: now, scope: nil, generation: generation) }
        guard fiveHour != nil || weekly != nil else { return await load(now: now, scope: scope, generation: generation) }
        guard enter(generation: generation) else { return [] }

        let newSample = CodexUsageHistorySample(
            capturedAt: snapshot.capturedAt,
            fiveHour: fiveHour,
            weekly: weekly,
            codexCreditsBalance: codexCreditsBalance,
            accountScope: scope.rawValue,
            planType: Self.planMark(snapshot.account.planType)
        )

        do {
            return try withExclusiveFileLock {
                removeExpiredDamagedCopyLocked(now: now)
                let stored = try readSamplesLocked()
                let known = addingUnsaved(to: stored)
                let takesOverReadings = holdsEarlierReadings(known, of: scope)
                var assigned = assigningEarlierReadings(in: known, to: scope)
                var samples = trim(assigned, now: now)
                let existing = samples.last { $0.accountScope == newSample.accountScope }
                if shouldSkipAppend(existing: existing, incoming: newSample) == false {
                    keepUntilSaved(newSample)
                    assigned.append(newSample)
                    samples = trim(assigned, now: now)
                }
                // A repeated reading adds nothing, but what has expired still has to leave the file. While the
                // clock is behind, a repeated reading deletes nothing.
                let clockIsBehind = stored.contains { $0.capturedAt > now.addingTimeInterval(futureTolerance) }
                let hasExpiredReadings = clockIsBehind == false && samples != stored
                if takesOverReadings || unsavedSamples.isEmpty == false || hasExpiredReadings {
                    let kept = samples + readingsAheadOfClock(in: assigned, now: now)
                    guard saveLocked(kept, assigned: assigned, now: now) else {
                        return appendWithoutSaving(newSample, to: cached?.samples ?? stored, now: now)
                    }
                } else {
                    persistenceFailureDescription = nil
                }
                return samples.filter { $0.accountScope == newSample.accountScope }
            }
        } catch {
            recordPersistenceFailure(error, operation: "add to")
            return appendWithoutSaving(newSample, to: cached?.samples ?? [], now: now)
        }
    }

    /// The series of the new reading's account when it could not be saved. Earlier readings stay unassigned:
    /// the file may still offer them to another workspace.
    private func appendWithoutSaving(
        _ newSample: CodexUsageHistorySample,
        to stored: [CodexUsageHistorySample],
        now: Date
    ) -> [CodexUsageHistorySample] {
        var samples = addingUnsaved(to: stored).filter { $0.accountScope == newSample.accountScope }
        if shouldSkipAppend(existing: samples.last, incoming: newSample) == false {
            keepUntilSaved(newSample)
            samples.append(newSample)
        }
        return trim(samples, now: now, includeSavedLatest: true)
    }

    func persistenceFailure() -> String? {
        persistenceFailureDescription ?? damageReport
    }

    /// Does nothing while the store is closed.
    func clear() throws {
        guard enter() else { return }
        unsavedSamples.removeAll()
        try withExclusiveFileLock {
            cached = nil
            for url in [fileURL, damagedFileURL] where fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
            try CodexSecureAtomicFile.removeUnfinishedWrites(to: fileURL)
        }
        damageReport = nil
        persistenceFailureDescription = nil
    }

    private func takeFailure() -> String? {
        defer { damageReport = nil }
        return persistenceFailure()
    }

    private var unassignedCount: Int {
        cached?.samples.lazy.filter { $0.accountScope == nil }.count ?? 0
    }

    private static func planMark(_ planType: String?) -> String? {
        CodexPlanMark.normalized(planType)
    }

    private func keepUntilSaved(_ sample: CodexUsageHistorySample) {
        unsavedSamples.append(sample)
        if unsavedSamples.count > unsavedSampleCap {
            unsavedSamples.removeFirst(unsavedSamples.count - unsavedSampleCap)
        }
    }

    /// A save can fail after it has replaced the file, so an unsaved reading may be stored already.
    private func addingUnsaved(to stored: [CodexUsageHistorySample]) -> [CodexUsageHistorySample] {
        guard unsavedSamples.isEmpty == false else { return stored }
        let storedIDs = Set(stored.map(\.id))
        return stored + unsavedSamples.filter { storedIDs.contains($0.id) == false }
    }

    private func holdsEarlierReadings(_ samples: [CodexUsageHistorySample], of scope: CodexAccountScope) -> Bool {
        guard let earlierMark = scope.legacyRawValue else { return false }
        return samples.contains { $0.accountScope == earlierMark }
    }

    /// Readings from before workspaces were told apart belong to the first workspace that is seen
    /// with the same email address. They change their mark, so no later workspace can take them. Use the
    /// result only once it is saved: until then another workspace, store or launch still finds the old mark.
    private func assigningEarlierReadings(
        in samples: [CodexUsageHistorySample],
        to scope: CodexAccountScope?
    ) -> [CodexUsageHistorySample] {
        guard let scope, holdsEarlierReadings(samples, of: scope) else { return samples }
        return samples.map { sample in
            sample.accountScope == scope.legacyRawValue
                ? sample.copy(id: sample.id, accountScope: scope.rawValue)
                : sample
        }
    }

    private func shouldSkipAppend(
        existing: CodexUsageHistorySample?,
        incoming: CodexUsageHistorySample
    ) -> Bool {
        guard let existing else { return false }
        guard Self.asStored(existing.fiveHour) == Self.asStored(incoming.fiveHour),
              Self.asStored(existing.weekly) == Self.asStored(incoming.weekly),
              Self.planMark(existing.planType) == Self.planMark(incoming.planType),
              existing.codexCreditsBalance == incoming.codexCreditsBalance else {
            return false
        }
        let gap = Self.asStored(existing.capturedAt).timeIntervalSince(Self.asStored(incoming.capturedAt))
        return abs(gap) < duplicateSampleInterval
    }

    /// The file keeps whole seconds. Duplicates are compared that way, so the decision does not depend
    /// on whether the earlier reading is still in memory or was read back.
    private static func asStored(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private static func asStored(_ window: CodexUsageHistoryWindow?) -> CodexUsageHistoryWindow? {
        window.map {
            CodexUsageHistoryWindow(
                usedPercent: $0.usedPercent,
                windowDurationMinutes: $0.windowDurationMinutes,
                resetsAt: $0.resetsAt.map(asStored)
            )
        }
    }

    private func readSamplesLocked() throws -> [CodexUsageHistorySample] {
        guard let mark = try historyFileMark() else {
            cached = nil
            return []
        }
        if let cached, cached.mark == mark { return cached.samples }

        let data: Data
        do {
            data = try readHistoryDataSafely()
        } catch is CodexOversizedHistoryError {
            return try replaceDamagedFileLocked(keeping: [])
        }
        let decoder = JSONDecoder.codexHistoryDecoder
        do {
            let samples = try decoder.decode([CodexUsageHistorySample].self, from: data)
            cached = (mark: mark, samples: samples)
            return samples
        } catch {
            let entries = (try? decoder.decode([CodexRescuedHistoryEntry].self, from: data)) ?? []
            return try replaceDamagedFileLocked(keeping: entries.compactMap(\.sample))
        }
    }

    /// Keeps the unreadable file as a copy and goes on with the readings that could be decoded.
    private func replaceDamagedFileLocked(
        keeping samples: [CodexUsageHistorySample]
    ) throws -> [CodexUsageHistorySample] {
        if fileManager.fileExists(atPath: damagedFileURL.path) {
            try fileManager.removeItem(at: damagedFileURL)
        }
        // The damaged file keeps its name until the new one replaces it, so a crash in between loses nothing.
        try fileManager.linkItem(at: fileURL, to: damagedFileURL)
        try writeLocked(samples)
        damageReport = "The usage history file was damaged. It was kept as a copy and a new history was started."
        codexUsageHistoryLog.error("usage history was damaged, rescued=\(samples.count, privacy: .public)")
        return samples
    }

    /// Every reading in the copy is older than its last change, so the copy expires with that date.
    private func removeExpiredDamagedCopyLocked(now: Date) {
        guard let attributes = try? fileManager.attributesOfItem(atPath: damagedFileURL.path),
              let changedAt = attributes[.modificationDate] as? Date,
              changedAt < now.addingTimeInterval(-retention) else { return }
        try? fileManager.removeItem(at: damagedFileURL)
    }

    /// False when the samples may not have been stored.
    private func saveLocked(
        _ samples: [CodexUsageHistorySample], assigned: [CodexUsageHistorySample], now: Date
    ) -> Bool {
        do {
            try writeLocked(samples, fallback: (assigned, now))
            unsavedSamples.removeAll()
            persistenceFailureDescription = nil
            return true
        } catch {
            recordPersistenceFailure(error, operation: "save")
            return false
        }
    }

    private func writeLocked(
        _ samples: [CodexUsageHistorySample],
        fallback: (assigned: [CodexUsageHistorySample], now: Date)? = nil
    ) throws {
        try? CodexSecureAtomicFile.removeUnfinishedWrites(to: fileURL)
        let data = try JSONEncoder.codexHistoryEncoder.encode(samples)
        guard UInt64(data.count) <= maximumHistoryFileBytes else {
            if let fallback { try writeWithoutWaitingLocked(fallback.assigned, now: fallback.now) }
            throw NSError(
                domain: "CodexUsageHistoryStore",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Usage history has reached its size limit."]
            )
        }
        try CodexSecureAtomicFile.write(
            data,
            to: fileURL,
            secureParentDirectory: secureParentDirectory
        )
        cached = (try? historyFileMark()).map { (mark: $0, samples: samples) }
    }

    /// The new readings wait for a save that fits. What was stored is saved without them, so that expired
    /// readings leave the file and a workspace keeps the earlier readings that it took over.
    private func writeWithoutWaitingLocked(_ samples: [CodexUsageHistorySample], now: Date) throws {
        // A save can fail after it has replaced the file, so a waiting reading may be stored already.
        let waiting = Set(unsavedSamples.map(\.id)).subtracting(cached?.samples.map(\.id) ?? [])
        // Compact again without the rejected readings so they cannot displace a saved window.
        let durable = samples.filter { waiting.contains($0.id) == false }
        guard durable.count < samples.count else { return }
        let stored = trim(durable, now: now) + readingsAheadOfClock(in: durable, now: now)
        guard stored != cached?.samples else { return }
        try writeLocked(stored)
    }

    /// Nil when there is no file.
    private func historyFileMark() throws -> CodexUsageHistoryFileMark? {
        var fileInfo = stat()
        let result: Int32 = fileURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.lstat(path, &fileInfo)
        }
        guard result == 0 else {
            if errno == ENOENT { return nil }
            throw historyPOSIXError("inspect history")
        }
        return CodexUsageHistoryFileMark(
            device: fileInfo.st_dev,
            inode: fileInfo.st_ino,
            size: fileInfo.st_size,
            modifiedSeconds: fileInfo.st_mtimespec.tv_sec,
            modifiedNanoseconds: fileInfo.st_mtimespec.tv_nsec
        )
    }

    private func withExclusiveFileLock<T>(_ operation: () throws -> T) throws -> T {
        // POSIX record locks coordinate processes, but record locks owned by
        // the same process do not block each other. Pair them with one
        // path-scoped process lock so separate store actors also merge safely.
        let processLock = CodexUsageHistoryProcessLockRegistry.shared.lock(
            for: fileURL.standardizedFileURL.path
        )
        processLock.lock()
        defer { processLock.unlock() }

        let directoryURL = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        if secureParentDirectory {
            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o700)],
                ofItemAtPath: directoryURL.path
            )
        }
        let lockURL = directoryURL.appendingPathComponent(".\(fileURL.lastPathComponent).lock")
        let descriptor: Int32 = lockURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            while true {
                let result = Darwin.open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
                if result < 0, errno == EINTR { continue }
                return result
            }
        }
        guard descriptor >= 0 else { throw historyPOSIXError("open history lock") }
        defer { _ = Darwin.close(descriptor) }
        guard Darwin.fchmod(descriptor, mode_t(0o600)) == 0 else {
            throw historyPOSIXError("secure history lock")
        }
        var lock = Darwin.flock(
            l_start: 0,
            l_len: 0,
            l_pid: 0,
            l_type: Int16(F_WRLCK),
            l_whence: Int16(SEEK_SET)
        )
        while Darwin.fcntl(descriptor, F_SETLKW, &lock) != 0 {
            guard errno == EINTR else { throw historyPOSIXError("lock history") }
        }
        defer {
            lock.l_type = Int16(F_UNLCK)
            while Darwin.fcntl(descriptor, F_SETLK, &lock) != 0, errno == EINTR {}
        }
        return try operation()
    }

    private func readHistoryDataSafely() throws -> Data {
        let descriptor: Int32 = fileURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            while true {
                let result = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                if result < 0, errno == EINTR { continue }
                return result
            }
        }
        guard descriptor >= 0 else { throw historyPOSIXError("open history") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var fileInfo = stat()
        guard fstat(descriptor, &fileInfo) == 0 else {
            throw historyPOSIXError("inspect history")
        }
        guard fileInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              fileInfo.st_size >= 0 else {
            throw NSError(
                domain: "CodexUsageHistoryStore",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Usage history is not a regular file."]
            )
        }
        guard UInt64(fileInfo.st_size) <= maximumHistoryFileBytes else { throw CodexOversizedHistoryError() }

        var data = Data()
        data.reserveCapacity(Int(fileInfo.st_size))
        while true {
            let remaining = Int(maximumHistoryFileBytes) + 1 - data.count
            guard remaining > 0 else { throw CodexOversizedHistoryError() }
            guard let chunk = try handle.read(upToCount: min(64 * 1_024, remaining)),
                  chunk.isEmpty == false else {
                break
            }
            data.append(chunk)
        }
        guard UInt64(data.count) <= maximumHistoryFileBytes else { throw CodexOversizedHistoryError() }
        return data
    }

    private func historyPOSIXError(_ operation: String) -> NSError {
        let code = errno
        return NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: "Could not \(operation): \(String(cString: strerror(code)))"]
        )
    }

    /// Foundation's own texts name files, folders and volumes. This text reaches the diagnostics
    /// copy, so it gives only the system's reason.
    private func failureReason(_ error: Error, operation: String) -> String {
        let error = error as NSError
        guard error.domain == NSCocoaErrorDomain else { return error.localizedDescription }
        let causes = error.underlyingErrors.map { $0 as NSError }
        guard let cause = causes.first(where: { $0.domain == NSPOSIXErrorDomain }) else {
            return "Could not \(operation) usage history (error \(error.code))"
        }
        return "Could not \(operation) usage history: \(String(cString: strerror(Int32(cause.code))))"
    }

    private func recordPersistenceFailure(_ error: Error, operation: String) {
        persistenceFailureDescription = failureReason(error, operation: operation)
        codexUsageHistoryLog.error(
            "usage history \(operation, privacy: .public) failed message=\(error.localizedDescription, privacy: .private)"
        )
    }

    /// Readings of any owner that are later than the clock. The clock is behind then, so they are neither
    /// shown nor used, but they stay stored until it is right again.
    private func readingsAheadOfClock(in samples: [CodexUsageHistorySample], now: Date) -> [CodexUsageHistorySample] {
        let futureCutoff = now.addingTimeInterval(futureTolerance)
        return samples.filter { $0.capturedAt > futureCutoff }.sorted { $0.capturedAt < $1.capturedAt }
    }

    /// Retention and compaction run per owner so one account's peaks never absorb another's.
    private func trim(_ samples: [CodexUsageHistorySample], now: Date, includeSavedLatest: Bool = false) -> [CodexUsageHistorySample] {
        // The usual history has one owner and needs no groups.
        guard let first = samples.first, samples.contains(where: { $0.accountScope != first.accountScope }) else {
            return trimSingleOwner(samples, now: now, includeSavedLatest: includeSavedLatest)
        }
        var order: [String?] = []
        var groups: [String?: [CodexUsageHistorySample]] = [:]
        for sample in samples {
            if groups[sample.accountScope] == nil { order.append(sample.accountScope) }
            groups[sample.accountScope, default: []].append(sample)
        }
        let merged = order.flatMap { trimSingleOwner(groups[$0] ?? [], now: now, includeSavedLatest: includeSavedLatest) }
        return merged.sorted { $0.capturedAt < $1.capturedAt }
    }

    private func trimSingleOwner(_ samples: [CodexUsageHistorySample], now: Date, includeSavedLatest: Bool) -> [CodexUsageHistorySample] {
        let cutoff = now.addingTimeInterval(-self.retention)
        let futureCutoff = now.addingTimeInterval(self.futureTolerance)
        var retained = samples.filter { $0.capturedAt >= cutoff && $0.capturedAt <= futureCutoff }
        if zip(retained, retained.dropFirst()).contains(where: { pair in
            pair.0.capturedAt > pair.1.capturedAt
        }) {
            retained.sort { $0.capturedAt < $1.capturedAt }
        }

        // The newest reading of each window is the one the app calls latest. A bucket keeps it beside its
        // peaks, because a reset can leave it lower than an earlier reading of the same half hour. The newest
        // saved one is kept as well: a waiting reading may never be saved.
        let waiting = Set(unsavedSamples.map(\.id))
        let seriesToKeep = includeSavedLatest ? [retained, retained.filter { !waiting.contains($0.id) }] : [retained]
        let newest = seriesToKeep.flatMap { series in
            [series.last { $0.fiveHour != nil }, series.last { $0.weekly != nil }].compactMap { $0 }
        }

        let fullResolutionCutoff = now.addingTimeInterval(-fullResolutionRetention)
        var compacted: [CodexUsageHistorySample] = []
        var bucket: [CodexUsageHistorySample] = []
        var bucketIndex: Int64?

        func flushBucket() {
            guard bucket.isEmpty == false else { return }
            let fiveHourPeak = bucket
                .filter { $0.fiveHour != nil }
                .max { ($0.fiveHour?.usedPercent ?? -1) < ($1.fiveHour?.usedPercent ?? -1) }
            let weeklyPeak = bucket
                .filter { $0.weekly != nil }
                .max { ($0.weekly?.usedPercent ?? -1) < ($1.weekly?.usedPercent ?? -1) }
            var peaks = [fiveHourPeak, weeklyPeak].compactMap { $0 }
            if peaks.isEmpty {
                peaks = [bucket[bucket.count - 1]]
            }
            peaks += bucket.filter(newest.contains)
            var kept: [CodexUsageHistorySample] = []
            for sample in peaks.sorted(by: { $0.capturedAt < $1.capturedAt }) where kept.contains(sample) == false {
                kept.append(sample)
            }
            // Only now: a reading with a new ID would no longer equal its other copies.
            var seenIDs = Set<UUID>()
            compacted += kept.map { sample in
                seenIDs.insert(sample.id).inserted
                    ? sample
                    : sample.copy(id: UUID(), accountScope: sample.accountScope)
            }
            bucket.removeAll(keepingCapacity: true)
        }

        for sample in retained {
            // A reading that no save has stored takes no other one's place yet.
            guard sample.capturedAt < fullResolutionCutoff, waiting.contains(sample.id) == false else {
                flushBucket()
                bucketIndex = nil
                compacted.append(sample)
                continue
            }
            let index = Int64(floor(sample.capturedAt.timeIntervalSince1970 / compactedBucketDuration))
            if let bucketIndex, bucketIndex != index { flushBucket() }
            bucketIndex = index
            bucket.append(sample)
        }
        flushBucket()

        guard compacted.count > hardSampleCap else { return compacted }
        return Array(compacted.suffix(hardSampleCap))
    }
}

private extension JSONDecoder {
    static var codexHistoryDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private extension JSONEncoder {
    static var codexHistoryEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
