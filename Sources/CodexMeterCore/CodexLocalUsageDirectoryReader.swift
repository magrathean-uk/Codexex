import Darwin
import CryptoKit
import Foundation

public enum CodexLocalUsageDirectoryReader {
    public static let defaultMaximumFiles = 120
    public static let defaultMaximumBytesPerScan: UInt64 = 64 * 1_024 * 1_024
    public static let defaultMaximumRetainedEntries = 20_000
    private static let readChunkBytes = 64 * 1_024
    private static let maximumBufferedLineBytes = 8 * 1_024 * 1_024
    private static let retainedEntryTrimBatch = 4_096
    private static let fingerprintSampleBytes = 4 * 1_024

    public struct IncrementalResult: Sendable, Equatable {
        public let summary: CodexLocalUsageSummary
        public let index: CodexLocalUsageIndexSnapshot
    }

    /// `previousSummary` is the summary that came with `previous`. It is used again when no session
    /// file has changed.
    public static func incrementalSummary(
        in rootURL: URL,
        previous: CodexLocalUsageIndexSnapshot?,
        previousSummary: CodexLocalUsageSummary? = nil,
        capturedAt: Date = Date(),
        maximumFiles: Int = defaultMaximumFiles,
        maximumBytes: UInt64 = defaultMaximumBytesPerScan,
        maximumRetainedEntries: Int = defaultMaximumRetainedEntries
    ) throws -> IncrementalResult {
        let previous = previous?.version == CodexLocalUsageIndex.currentVersion ? previous : nil
        let selection = try sessionFileSelection(
            in: rootURL,
            maximumFiles: maximumFiles,
            previousFiles: previous?.files ?? [:]
        )
        let selected = selection.selected
        if let previous,
           let previousSummary,
           selection.folderError == nil,
           previous.files.count == selected.count,
           previous.entries.count <= max(0, maximumRetainedEntries),
           selected.allSatisfy({
               CodexLocalUsageIndex.plan(
                   previous: previous.files[$0.url.path],
                   current: $0.state,
                   pendingLineByteCount: previous.parserStates[$0.url.path]?.pendingLineByteCount ?? 0
               ) == .skip
                   && hasOmittedRowThatFits(
                       omittedRows(of: $0.url.path, in: previous),
                       into: previous.entries,
                       limit: maximumRetainedEntries
                   ) == false
           }) {
            let coverage = CodexLocalUsageCoverage(
                indexedFileCount: previousSummary.coverage.indexedFileCount,
                selectedFileCount: selected.count,
                discoveredFileCount: selection.discoveredFileCount,
                bytesRead: 0,
                retainedEntryCount: previousSummary.coverage.retainedEntryCount,
                omittedEntryCount: previousSummary.coverage.omittedEntryCount
            )
            return IncrementalResult(
                summary: summary(
                    of: previous,
                    in: rootURL,
                    capturedAt: capturedAt,
                    coverage: coverage,
                    summaryOfSameEntries: previousSummary
                ),
                index: previous
            )
        }

        let previousEntries = Dictionary(grouping: previous?.entries ?? [], by: \.sourcePath)
        let retentionLimit = max(0, maximumRetainedEntries)

        var nextFiles: [String: CodexLocalUsageFileState] = [:]
        var nextParserStates: [String: CodexLocalUsageParserState] = [:]
        var nextEntries: [CodexLocalUsageEntry] = []
        var nextOmittedRows: [String: OmittedRows] = [:]
        var bytesRead: UInt64 = 0
        var pendingPaths: Set<String> = []
        var readError = selection.folderError

        // Carries over what an earlier scan read from a file that this scan does not read.
        func keepPreviousRead(of path: String) {
            guard let oldFile = previous?.files[path] else { return }
            nextFiles[path] = oldFile
            nextParserStates[path] = previous?.parserStates[path] ?? CodexLocalUsageParserState()
            nextEntries.append(contentsOf: previousEntries[path] ?? [])
            nextOmittedRows[path] = omittedRows(of: path, in: previous)
        }

        func readFromStart(_ candidate: SessionFileCandidate) throws -> StreamReadResult {
            try streamEntries(
                from: candidate.url,
                startingAt: 0,
                fileSize: candidate.state.size,
                expectedInode: candidate.state.inode,
                maximumBytes: maximumBytes - bytesRead,
                maximumRetainedEntries: retentionLimit,
                initialState: CodexLocalUsageParserState()
            )
        }

        /// `oldEntries` are the rows that are known from the same content, and the read began after
        /// `readLineCount` lines. When a file is read again from its start, the rows behind the place
        /// where the read stopped stay until a later read gets there.
        func record(
            _ read: StreamReadResult,
            of candidate: SessionFileCandidate,
            after oldEntries: [CodexLocalUsageEntry] = [],
            readLineCount: Int = 0,
            omitted: OmittedRows? = nil
        ) {
            let path = candidate.url.path
            bytesRead += read.bytesRead
            nextFiles[path] = CodexLocalUsageFileState(
                path: path,
                inode: candidate.state.inode,
                size: read.committedOffset,
                modifiedAt: candidate.state.modifiedAt,
                appendFingerprint: read.appendFingerprint
            )
            nextParserStates[path] = read.parserState
            let reachedEnd = read.committedOffset + UInt64(max(0, read.parserState.pendingLineByteCount))
                >= candidate.state.size
            nextEntries.append(contentsOf: oldEntries.filter { entry in
                let line = lineNumber(of: entry)
                return line <= readLineCount
                    || (reachedEnd == false && line > read.parserState.parsedLineCount)
            })
            nextEntries.append(contentsOf: read.entries)
            nextOmittedRows[path] = OmittedRows.sum(omitted, read.omitted)
        }

        /// Reads on from `file`, or from the start when the content that was read before has changed.
        func readOn(
            _ candidate: SessionFileCandidate,
            from offset: UInt64,
            of file: CodexLocalUsageFileState?,
            state: CodexLocalUsageParserState,
            after oldEntries: [CodexLocalUsageEntry],
            omitted: OmittedRows?
        ) throws {
            do {
                let read = try streamEntries(
                    from: candidate.url,
                    startingAt: offset,
                    fileSize: candidate.state.size,
                    expectedInode: candidate.state.inode,
                    maximumBytes: maximumBytes - bytesRead,
                    maximumRetainedEntries: retentionLimit,
                    initialState: state,
                    expectedPreviousFingerprint: file.flatMap { file in
                        file.appendFingerprint.map { (file.size, $0) }
                    }
                )
                record(
                    read,
                    of: candidate,
                    after: oldEntries,
                    readLineCount: state.parsedLineCount,
                    omitted: omitted
                )
            } catch SessionFileReadError.fingerprintMismatch {
                record(try readFromStart(candidate), of: candidate)
            }
        }

        func sortAndTrimEntries() {
            nextEntries.sort(by: isOlder)
            trimOldestEntries(
                &nextEntries,
                to: retentionLimit,
                parserStates: nextParserStates,
                omittedRows: &nextOmittedRows
            )
        }

        func scan(_ candidate: SessionFileCandidate) throws {
            let path = candidate.url.path
            let oldFile = previous?.files[path]
            let oldParserState = previous?.parserStates[path] ?? CodexLocalUsageParserState()
            let plan = CodexLocalUsageIndex.plan(
                previous: oldFile,
                current: candidate.state,
                pendingLineByteCount: oldParserState.pendingLineByteCount
            )

            switch plan {
            case .skip:
                keepPreviousRead(of: path)

            case .fullRead:
                guard maximumBytes > bytesRead else {
                    keepPreviousRead(of: path)
                    pendingPaths.insert(path)
                    return
                }
                record(try readFromStart(candidate), of: candidate)

            case .append(let offset):
                guard maximumBytes > bytesRead else {
                    keepPreviousRead(of: path)
                    return
                }
                try readOn(
                    candidate,
                    from: offset,
                    of: oldFile,
                    state: oldParserState,
                    after: previousEntries[path] ?? [],
                    omitted: omittedRows(of: path, in: previous)
                )
            }
        }

        for candidate in selected {
            try Task.checkCancellation()
            do {
                try scan(candidate)
            } catch let error as CancellationError {
                throw error
            } catch {
                // One file that cannot be read must not hide the others.
                keepPreviousRead(of: candidate.url.path)
                pendingPaths.insert(candidate.url.path)
                readError = error
            }
        }
        sortAndTrimEntries()

        // A deleted or rewritten file can leave room for rows that were left out before. The file with
        // the newest of them comes first, because it can fill the room without the others.
        let filesWithOmittedRows = selected
            .compactMap { candidate in nextOmittedRows[candidate.url.path].map { (candidate, $0) } }
            .sorted { $0.1.newest > $1.1.newest }
            .map(\.0)
        for candidate in filesWithOmittedRows {
            try Task.checkCancellation()
            let path = candidate.url.path
            guard pendingPaths.contains(path) == false,
                  let file = nextFiles[path],
                  hasOmittedRowThatFits(nextOmittedRows[path], into: nextEntries, limit: retentionLimit)
            else { continue }
            guard maximumBytes > bytesRead else {
                pendingPaths.insert(path)
                continue
            }
            let entriesBefore = nextEntries
            nextEntries.removeAll { $0.sourcePath == path }
            do {
                try readOn(
                    candidate,
                    from: 0,
                    of: file,
                    state: CodexLocalUsageParserState(),
                    after: entriesBefore.filter { $0.sourcePath == path },
                    omitted: nil
                )
                sortAndTrimEntries()
            } catch let error as CancellationError {
                throw error
            } catch {
                nextEntries = entriesBefore
                pendingPaths.insert(path)
                readError = error
            }
        }
        // When the readable files hold no usage, the usage is unavailable and not zero.
        if nextEntries.isEmpty, let readError { throw readError }

        func isRead(_ candidate: SessionFileCandidate) -> Bool {
            let path = candidate.url.path
            // Only a file of a folder that cannot be listed comes with the mark of an earlier scan.
            guard pendingPaths.contains(path) == false,
                  candidate.state.isUnfinished != true,
                  let state = nextFiles[path],
                  let parserState = nextParserStates[path] else { return false }
            // An unfinished last line has been read as well, even if nothing ever completes it.
            return state.size + UInt64(max(0, parserState.pendingLineByteCount))
                >= candidate.state.size
                && parserState.isDiscardingOversizedLine == false
        }
        let indexedFileCount = selected.filter(isRead).count
        let coverage = CodexLocalUsageCoverage(
            indexedFileCount: indexedFileCount,
            selectedFileCount: selected.count,
            discoveredFileCount: selection.discoveredFileCount,
            bytesRead: bytesRead,
            retainedEntryCount: nextEntries.count,
            omittedEntryCount: nextOmittedRows.values.map(\.count).reduce(0, codexSaturatingNonnegativeAdd),
            hasUnlistedFolder: selection.folderError != nil
        )
        // Remembered for a later scan that cannot list the folder and so cannot see the size of the file.
        for candidate in selected {
            guard let state = nextFiles[candidate.url.path] else { continue }
            let isUnfinished = isRead(candidate) ? nil : true
            guard isUnfinished != state.isUnfinished else { continue }
            nextFiles[state.path] = CodexLocalUsageFileState(
                path: state.path,
                inode: state.inode,
                size: state.size,
                modifiedAt: state.modifiedAt,
                appendFingerprint: state.appendFingerprint,
                isUnfinished: isUnfinished
            )
        }
        let index = CodexLocalUsageIndexSnapshot(
            capturedAt: capturedAt,
            rootPath: rootURL.path,
            files: nextFiles,
            parserStates: nextParserStates,
            entries: nextEntries,
            omittedEntryCountsByFile: nextOmittedRows.mapValues(\.count),
            newestOmittedRowsByFile: nextOmittedRows.mapValues(\.newest)
        )
        return IncrementalResult(
            summary: summary(of: index, in: rootURL, capturedAt: capturedAt, coverage: coverage),
            index: index
        )
    }

    private static func summary(
        of index: CodexLocalUsageIndexSnapshot,
        in rootURL: URL,
        capturedAt: Date,
        coverage: CodexLocalUsageCoverage,
        summaryOfSameEntries: CodexLocalUsageSummary? = nil
    ) -> CodexLocalUsageSummary {
        let newestRecent = capturedAt.addingTimeInterval(CodexLocalUsageAggregator.futureTolerance)
        let configReport = CodexLocalConfigDoctor.report(
            hasSessionData: index.entries.isEmpty == false,
            sessionsPath: rootURL.path,
            latestSessionActivityAt: index.entries.lazy.map(\.timestamp).filter { $0 <= newestRecent }.max(),
            now: capturedAt
        )
        return CodexLocalUsageAggregator.snapshot(
            entries: entriesWithoutForkCopies(index),
            dataPath: rootURL.path,
            capturedAt: capturedAt,
            configReport: configReport,
            coverage: coverage,
            summaryOfSameEntries: summaryOfSameEntries
        )
    }

    /// A forked session starts with a copy of its parent's rows, with new times. They count once, for
    /// the parent. When the parent's rows are not in the index, the copies count for the fork.
    /// A row without a running total is a copy only at the start of the fork, and one row of the parent
    /// explains one copy, because a later request of the fork can have the same counts.
    private static func entriesWithoutForkCopies(
        _ index: CodexLocalUsageIndexSnapshot
    ) -> [CodexLocalUsageEntry] {
        struct RowCounts: Hashable {
            let cumulativeTotal: Int?
            let input: Int
            let cachedInput: Int
            let output: Int
            let total: Int

            init(_ entry: CodexLocalUsageEntry) {
                cumulativeTotal = entry.cumulativeTotalTokens
                input = entry.tokens.inputTokens
                cachedInput = entry.tokens.cachedInputTokens
                output = entry.tokens.outputTokens
                total = entry.tokens.totalTokens
            }
        }

        let parentIDs = index.parserStates.compactMapValues(\.forkedFromID)
        guard parentIDs.isEmpty == false else { return index.entries }
        let parents = Set(parentIDs.values)
        var parentRows: [String: [RowCounts: Int]] = [:]
        for entry in index.entries where parents.contains(entry.sessionID) {
            parentRows[entry.sessionID, default: [:]][RowCounts(entry), default: 0] += 1
        }
        var unmatchedRows: [String: [RowCounts: Int]] = [:]
        var pathsWithOwnRows: Set<String> = []
        return index.entries.filter { entry in
            let path = entry.sourcePath
            guard let parentID = parentIDs[path],
                  parentID != entry.sessionID,
                  let rows = parentRows[parentID] else { return true }
            let counts = RowCounts(entry)
            var isCopy = rows[counts] != nil
            if isCopy, counts.cumulativeTotal == nil {
                let unmatched = unmatchedRows[path, default: rows][counts] ?? 0
                isCopy = unmatched > 0 && pathsWithOwnRows.contains(path) == false
                if isCopy { unmatchedRows[path, default: rows][counts] = unmatched - 1 }
            }
            if isCopy == false { pathsWithOwnRows.insert(path) }
            return isCopy == false
        }
    }

    /// `previousFiles` are the files of the last scan. Those in a folder that cannot be listed now
    /// count as unchanged, because the failure does not show that they are gone.
    static func sessionFileSelection(
        in rootURL: URL,
        maximumFiles: Int,
        previousFiles: [String: CodexLocalUsageFileState] = [:]
    ) throws -> SessionFileSelection {
        let fileManager = FileManager.default
        // The enumerator passes over a folder that it cannot list, which would look like an empty one.
        _ = try fileManager.contentsOfDirectory(atPath: rootURL.path)
        var folderError: (any Error)?
        var unlistedPaths: [String] = []
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                // The other folders are still listed. A folder deleted during the scan is just gone.
                if (error as? CocoaError)?.code != .fileReadNoSuchFile {
                    folderError = error
                    unlistedPaths.append(url.path)
                }
                return true
            }
        ) else {
            throw sessionFileError("Sessions folder could not be listed.")
        }

        var candidates = SessionFileCandidateHeap(limit: max(0, maximumFiles))
        var discoveredFileCount = 0
        while let fileURL = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
            try Task.checkCancellation()
            guard fileURL.pathExtension == "jsonl" else { continue }
            var fileInfo = stat()
            guard lstat(fileURL.path, &fileInfo) == 0,
                  fileInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                continue
            }
            guard let values = try? fileURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .contentModificationDateKey,
                .fileSizeKey
            ]), values.isRegularFile == true else { continue }
            let state = CodexLocalUsageFileState(
                path: fileURL.path,
                inode: UInt64(fileInfo.st_ino),
                size: UInt64(max(0, values.fileSize ?? 0)),
                modifiedAt: values.contentModificationDate ?? .distantPast
            )
            discoveredFileCount = codexSaturatingNonnegativeAdd(discoveredFileCount, 1)
            candidates.insert(SessionFileCandidate(url: fileURL, state: state))
        }
        for state in previousFiles.values
        where unlistedPaths.contains(where: { state.path == $0 || state.path.hasPrefix($0 + "/") }) {
            discoveredFileCount = codexSaturatingNonnegativeAdd(discoveredFileCount, 1)
            candidates.insert(SessionFileCandidate(url: URL(fileURLWithPath: state.path), state: state))
        }

        return SessionFileSelection(
            selected: candidates.sortedCandidates,
            discoveredFileCount: discoveredFileCount,
            peakRetainedCandidateCount: candidates.peakRetainedCount,
            folderError: folderError
        )
    }

    private static func streamEntries(
        from fileURL: URL,
        startingAt offset: UInt64,
        fileSize: UInt64,
        expectedInode: UInt64,
        maximumBytes: UInt64,
        maximumRetainedEntries: Int,
        initialState: CodexLocalUsageParserState,
        expectedPreviousFingerprint: (size: UInt64, value: String)? = nil
    ) throws -> StreamReadResult {
        let handle = try openSessionFileForReading(fileURL, expectedInode: expectedInode)
        defer { try? handle.close() }
        if let expectedPreviousFingerprint {
            let actual = try appendFingerprint(
                descriptor: handle.fileDescriptor,
                committedSize: expectedPreviousFingerprint.size
            )
            guard actual == expectedPreviousFingerprint.value else {
                throw SessionFileReadError.fingerprintMismatch
            }
        }

        var parserState = initialState
        var entries: [CodexLocalUsageEntry] = []
        var omitted: OmittedRows?
        let replayByteCount = UInt64(
            min(max(0, parserState.pendingLineByteCount), maximumBufferedLineBytes)
        )
        parserState.pendingLineByteCount = 0
        var chunkStorage = [UInt8](repeating: 0, count: readChunkBytes)
        var buffer = Data()
        var searchedByteCount = 0
        var streamOffset = offset
        var committedOffset = offset
        var physicalBytesRead: UInt64 = 0
        let physicalReadLimit = maximumBytes.addingReportingOverflow(replayByteCount).overflow
            ? UInt64.max
            : maximumBytes + replayByteCount

        while physicalBytesRead < physicalReadLimit {
            try Task.checkCancellation()
            let remainingBudget = physicalReadLimit - physicalBytesRead
            let readCount = try readChunk(
                descriptor: handle.fileDescriptor,
                offset: streamOffset,
                maximumBytes: Int(min(UInt64(readChunkBytes), remainingBudget)),
                into: &chunkStorage
            )
            guard readCount > 0 else { break }
            let chunk = chunkStorage[..<readCount]
            let chunkStartOffset = streamOffset
            streamOffset += UInt64(chunk.count)
            physicalBytesRead += UInt64(chunk.count)

            var chunkToProcess = chunk
            if parserState.hasParsedUnterminatedLine {
                if chunkToProcess.first == 0x0A {
                    chunkToProcess.removeFirst()
                    committedOffset += 1
                }
                parserState.hasParsedUnterminatedLine = false
            }

            if parserState.isDiscardingOversizedLine {
                if let newline = chunkToProcess.firstIndex(of: 0x0A) {
                    parserState.parsedLineCount += 1
                    parserState.isDiscardingOversizedLine = false
                    let afterNewline = chunkToProcess.index(after: newline)
                    let consumed = chunkToProcess.distance(from: chunkToProcess.startIndex, to: afterNewline)
                    committedOffset = chunkStartOffset + UInt64(chunk.count - chunkToProcess.count + consumed)
                    buffer.append(contentsOf: chunkToProcess[afterNewline...])
                } else {
                    committedOffset = streamOffset
                    continue
                }
            } else {
                buffer.append(contentsOf: chunkToProcess)
            }

            var lineStart = buffer.startIndex
            var searchStart = buffer.index(lineStart, offsetBy: searchedByteCount)
            while let newline = buffer[searchStart...].firstIndex(of: 0x0A) {
                let lineRange = lineStart..<newline
                lineStart = buffer.index(after: newline)
                searchStart = lineStart
                committedOffset += UInt64(lineRange.count + 1)
                if lineRange.count >= maximumBufferedLineBytes {
                    parserState.parsedLineCount += 1
                    continue
                }
                var line = Data(buffer[lineRange])
                if line.last == 0x0D { line.removeLast() }
                if let entry = CodexLocalUsageTranscriptParser.consume(
                    lineData: line,
                    sourcePath: fileURL.path,
                    state: &parserState
                ) {
                    appendRetainedEntry(
                        entry,
                        to: &entries,
                        maximumRetainedEntries: maximumRetainedEntries,
                        omitted: &omitted
                    )
                }
            }
            buffer.removeSubrange(..<lineStart)

            if buffer.count >= maximumBufferedLineBytes {
                buffer.removeAll(keepingCapacity: false)
                parserState.isDiscardingOversizedLine = true
                committedOffset = streamOffset
            }
            // The bytes that are left hold no line end, so the next chunk is searched from its own start.
            searchedByteCount = buffer.count
        }

        if parserState.isDiscardingOversizedLine == false,
           buffer.isEmpty == false,
           streamOffset >= fileSize,
           (try? JSONSerialization.jsonObject(with: buffer)) != nil {
            if let entry = CodexLocalUsageTranscriptParser.consume(
                lineData: buffer,
                sourcePath: fileURL.path,
                state: &parserState
            ) {
                appendRetainedEntry(
                    entry,
                    to: &entries,
                    maximumRetainedEntries: maximumRetainedEntries,
                    omitted: &omitted
                )
            }
            buffer.removeAll(keepingCapacity: false)
            committedOffset = streamOffset
            parserState.hasParsedUnterminatedLine = true
        }
        parserState.pendingLineByteCount = buffer.count

        let replayedBytes = min(replayByteCount, physicalBytesRead)
        let bytesRead = physicalBytesRead - replayedBytes
        trimOldestEntries(
            &entries,
            to: maximumRetainedEntries,
            omitted: &omitted
        )

        let fingerprint = try appendFingerprint(
            descriptor: handle.fileDescriptor,
            committedSize: committedOffset
        )
        return StreamReadResult(
            entries: entries,
            parserState: parserState,
            committedOffset: committedOffset,
            bytesRead: bytesRead,
            omitted: omitted,
            appendFingerprint: fingerprint
        )
    }

    /// Fills one buffer again and again. The chunks of `FileHandle` can stay in memory until the
    /// whole scan has ended.
    private static func readChunk(
        descriptor: Int32,
        offset: UInt64,
        maximumBytes: Int,
        into storage: inout [UInt8]
    ) throws -> Int {
        while true {
            let result = storage.withUnsafeMutableBytes { bytes in
                Darwin.pread(descriptor, bytes.baseAddress, min(maximumBytes, bytes.count), off_t(offset))
            }
            if result < 0, errno == EINTR { continue }
            guard result >= 0 else { throw sessionFileError("Session file could not be read.") }
            return result
        }
    }

    private static func appendFingerprint(
        descriptor: Int32,
        committedSize: UInt64
    ) throws -> String {
        var sampled = Data()
        var encodedSize = committedSize.bigEndian
        withUnsafeBytes(of: &encodedSize) { sampled.append(contentsOf: $0) }

        let sampleLimit = UInt64(fingerprintSampleBytes)
        if committedSize <= sampleLimit * 2 {
            sampled.append(try readFingerprintBytes(
                descriptor: descriptor,
                offset: 0,
                count: Int(committedSize)
            ))
        } else {
            sampled.append(try readFingerprintBytes(
                descriptor: descriptor,
                offset: 0,
                count: fingerprintSampleBytes
            ))
            sampled.append(try readFingerprintBytes(
                descriptor: descriptor,
                offset: committedSize - sampleLimit,
                count: fingerprintSampleBytes
            ))
        }

        return SHA256.hash(data: sampled).map { String(format: "%02x", $0) }.joined()
    }

    private static func readFingerprintBytes(
        descriptor: Int32,
        offset: UInt64,
        count: Int
    ) throws -> Data {
        guard offset <= UInt64(Int64.max), count >= 0 else {
            throw SessionFileReadError.fingerprintMismatch
        }
        var data = Data(count: count)
        var totalRead = 0
        try data.withUnsafeMutableBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            while totalRead < count {
                let result = Darwin.pread(
                    descriptor,
                    baseAddress.advanced(by: totalRead),
                    count - totalRead,
                    off_t(offset) + off_t(totalRead)
                )
                if result < 0, errno == EINTR { continue }
                guard result > 0 else {
                    throw SessionFileReadError.fingerprintMismatch
                }
                totalRead += result
            }
        }
        return data
    }

    private static func appendRetainedEntry(
        _ entry: CodexLocalUsageEntry,
        to entries: inout [CodexLocalUsageEntry],
        maximumRetainedEntries: Int,
        omitted: inout OmittedRows?
    ) {
        guard maximumRetainedEntries > 0 else {
            omitted = .sum(omitted, OmittedRows(count: 1, newest: CodexLocalUsageRowPosition(entry)))
            return
        }
        entries.append(entry)
        guard maximumRetainedEntries != .max else { return }
        let (threshold, overflow) = maximumRetainedEntries.addingReportingOverflow(retainedEntryTrimBatch)
        if overflow == false, entries.count > threshold {
            trimOldestEntries(
                &entries,
                to: maximumRetainedEntries,
                omitted: &omitted
            )
        }
    }

    private static func trimOldestEntries(
        _ entries: inout [CodexLocalUsageEntry],
        to limit: Int,
        omitted: inout OmittedRows?
    ) {
        guard limit != .max, entries.count > limit else { return }
        entries.sort(by: isOlder)
        let removalCount = entries.count - limit
        omitted = .sum(omitted, OmittedRows(
            count: removalCount,
            newest: CodexLocalUsageRowPosition(entries[removalCount - 1])
        ))
        entries = Array(entries.dropFirst(removalCount))
    }

    /// `entries` are sorted, with the oldest first. A row behind the place where the read of its file
    /// stopped is read again later, so it is not counted yet.
    private static func trimOldestEntries(
        _ entries: inout [CodexLocalUsageEntry],
        to limit: Int,
        parserStates: [String: CodexLocalUsageParserState],
        omittedRows: inout [String: OmittedRows]
    ) {
        guard limit != .max, entries.count > limit else { return }
        let removalCount = entries.count - limit
        for entry in entries.prefix(removalCount)
        where lineNumber(of: entry) <= parserStates[entry.sourcePath]?.parsedLineCount ?? 0 {
            omittedRows[entry.sourcePath] = .sum(
                omittedRows[entry.sourcePath],
                OmittedRows(count: 1, newest: CodexLocalUsageRowPosition(entry))
            )
        }
        entries = Array(entries.dropFirst(removalCount))
    }

    private static func isOlder(_ lhs: CodexLocalUsageEntry, _ rhs: CodexLocalUsageEntry) -> Bool {
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
        return lhs.id < rhs.id
    }

    private static func omittedRows(
        of path: String,
        in index: CodexLocalUsageIndexSnapshot?
    ) -> OmittedRows? {
        guard let index, let count = index.omittedEntryCountsByFile[path] else { return nil }
        // Without a position the rows count as new, so that the file is read again.
        let newest = index.newestOmittedRowsByFile[path]
            ?? CodexLocalUsageRowPosition(timestamp: .distantFuture, id: "")
        return OmittedRows(count: count, newest: newest)
    }

    /// True when a scan without an index would keep a row that is left out now. `entries` are the rows
    /// that are kept, with the oldest first.
    private static func hasOmittedRowThatFits(
        _ omitted: OmittedRows?,
        into entries: [CodexLocalUsageEntry],
        limit: Int
    ) -> Bool {
        guard limit > 0, let omitted else { return false }
        guard entries.count >= limit, let oldest = entries.first else { return true }
        return omitted.newest > CodexLocalUsageRowPosition(oldest)
    }

    /// The transcript parser ends the ID of a row with its line number.
    private static func lineNumber(of entry: CodexLocalUsageEntry) -> Int {
        Int(Substring(entry.id.utf8.dropFirst(entry.sourcePath.utf8.count + 1))) ?? 0
    }

    /// The rows of a file that were read but are not kept.
    private struct OmittedRows {
        let count: Int
        let newest: CodexLocalUsageRowPosition

        static func sum(_ lhs: OmittedRows?, _ rhs: OmittedRows?) -> OmittedRows? {
            guard let lhs, let rhs else { return lhs ?? rhs }
            return OmittedRows(
                count: codexSaturatingNonnegativeAdd(lhs.count, rhs.count),
                newest: max(lhs.newest, rhs.newest)
            )
        }
    }

    private struct StreamReadResult {
        let entries: [CodexLocalUsageEntry]
        let parserState: CodexLocalUsageParserState
        let committedOffset: UInt64
        let bytesRead: UInt64
        let omitted: OmittedRows?
        let appendFingerprint: String
    }

    private enum SessionFileReadError: Error {
        case fingerprintMismatch
    }

    static func openSessionFileForReading(_ fileURL: URL, expectedInode: UInt64? = nil) throws -> FileHandle {
        let descriptor: Int32 = fileURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            while true {
                let result = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                if result < 0, errno == EINTR { continue }
                return result
            }
        }
        guard descriptor >= 0 else {
            throw sessionFileError("Session file could not be opened safely.")
        }

        var fileInfo = stat()
        guard fstat(descriptor, &fileInfo) == 0,
              fileInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              expectedInode.map({ UInt64(fileInfo.st_ino) == $0 }) ?? true else {
            Darwin.close(descriptor)
            throw sessionFileError("Session file changed before it could be read safely.")
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func sessionFileError(_ description: String) -> NSError {
        NSError(
            domain: "CodexLocalUsageDirectoryReader",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }

    public static func defaultSessionsURL() -> URL {
        defaultSessionsURL(codexHome: ProcessInfo.processInfo.environment["CODEX_HOME"])
    }

    static func defaultSessionsURL(codexHome: String?) -> URL {
        if let codexHome, codexHome.isEmpty == false {
            return URL(fileURLWithPath: codexHome).appending(path: "sessions", directoryHint: .isDirectory)
        }
        return defaultCodexHomeURL()
            .appending(path: ".codex", directoryHint: .isDirectory)
            .appending(path: "sessions", directoryHint: .isDirectory)
    }

    private static func defaultCodexHomeURL() -> URL {
        if let passwd = getpwuid(getuid()),
           let home = passwd.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }
}

struct SessionFileSelection {
    let selected: [SessionFileCandidate]
    let discoveredFileCount: Int
    let peakRetainedCandidateCount: Int
    let folderError: (any Error)?
}

struct SessionFileCandidate {
    let url: URL
    let state: CodexLocalUsageFileState
}

private struct SessionFileCandidateHeap {
    let limit: Int
    private(set) var peakRetainedCount = 0
    private var storage: [SessionFileCandidate] = []

    mutating func insert(_ candidate: SessionFileCandidate) {
        guard limit > 0 else { return }
        if storage.count < limit {
            storage.append(candidate)
            siftUp(from: storage.count - 1)
            peakRetainedCount = max(peakRetainedCount, storage.count)
            return
        }
        guard let worst = storage.first,
              sessionCandidateRanksBefore(candidate, worst) else {
            return
        }
        storage[0] = candidate
        siftDown(from: 0)
    }

    var sortedCandidates: [SessionFileCandidate] {
        storage.sorted(by: sessionCandidateRanksBefore)
    }

    private mutating func siftUp(from start: Int) {
        var child = start
        while child > 0 {
            let parent = (child - 1) / 2
            guard sessionCandidateIsWorse(storage[child], than: storage[parent]) else { return }
            storage.swapAt(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(from start: Int) {
        var parent = start
        while true {
            let left = parent * 2 + 1
            guard left < storage.count else { return }
            let right = left + 1
            let worseChild = right < storage.count
                && sessionCandidateIsWorse(storage[right], than: storage[left]) ? right : left
            guard sessionCandidateIsWorse(storage[worseChild], than: storage[parent]) else { return }
            storage.swapAt(parent, worseChild)
            parent = worseChild
        }
    }
}

private func sessionCandidateRanksBefore(
    _ lhs: SessionFileCandidate,
    _ rhs: SessionFileCandidate
) -> Bool {
    if lhs.state.modifiedAt != rhs.state.modifiedAt {
        return lhs.state.modifiedAt > rhs.state.modifiedAt
    }
    if lhs.state.size != rhs.state.size {
        return lhs.state.size > rhs.state.size
    }
    return lhs.url.path < rhs.url.path
}

private func sessionCandidateIsWorse(
    _ lhs: SessionFileCandidate,
    than rhs: SessionFileCandidate
) -> Bool {
    sessionCandidateRanksBefore(rhs, lhs)
}
