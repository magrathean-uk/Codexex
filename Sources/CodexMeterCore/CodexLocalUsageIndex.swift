import Foundation

public enum CodexLocalUsageIndex {
    /// Version 7 and earlier stored a missing limit percentage as zero.
    public static let currentVersion = 8

    public static func plan(
        previous: CodexLocalUsageFileState?,
        current: CodexLocalUsageFileState
    ) -> CodexLocalUsageReadPlan {
        guard let previous else { return .fullRead }
        guard previous.inode == current.inode else { return .fullRead }
        if current.size < previous.size { return .fullRead }
        if current.size > previous.size {
            guard previous.appendFingerprint != nil else { return .fullRead }
            return .append(fromOffset: previous.size)
        }
        // The saved index rounds dates by a fraction of a microsecond, so an equal date can differ slightly.
        if abs(current.modifiedAt.timeIntervalSince(previous.modifiedAt)) > 0.001 { return .fullRead }
        return .skip
    }
}

public struct CodexLocalUsageIndexSnapshot: Codable, Sendable, Equatable {
    public let version: Int
    public let capturedAt: Date
    public let rootPath: String
    public let files: [String: CodexLocalUsageFileState]
    public let parserStates: [String: CodexLocalUsageParserState]
    public let entries: [CodexLocalUsageEntry]
    public let omittedEntryCountsByFile: [String: Int]

    public init(
        version: Int = CodexLocalUsageIndex.currentVersion,
        capturedAt: Date,
        rootPath: String = "",
        files: [String: CodexLocalUsageFileState],
        parserStates: [String: CodexLocalUsageParserState] = [:],
        entries: [CodexLocalUsageEntry],
        omittedEntryCountsByFile: [String: Int] = [:]
    ) {
        self.version = version
        self.capturedAt = capturedAt
        self.rootPath = rootPath
        self.files = files
        self.parserStates = parserStates
        self.entries = entries
        self.omittedEntryCountsByFile = omittedEntryCountsByFile.reduce(into: [:]) { result, pair in
            let count = max(0, pair.value)
            if count > 0 {
                result[pair.key] = count
            }
        }
    }
}

public actor CodexLocalUsageIndexStore {
    private static let maximumIndexBytes = 64 * 1_024 * 1_024
    private static let saveInterval: TimeInterval = 30 * 60
    private let fileURL: URL
    private let secureParentDirectory: Bool
    private var cachedSnapshot: CodexLocalUsageIndexSnapshot?
    private var cachedSummary: CodexLocalUsageSummary?
    private var didAttemptLoad = false
    private var hasUnsavedChanges = false
    private var hasSavedCompleteIndex = false
    private var lastSaveAt: Date?

    public init(fileURL: URL, secureParentDirectory: Bool = false) {
        self.fileURL = fileURL
        self.secureParentDirectory = secureParentDirectory
    }

    public func load() -> CodexLocalUsageIndexSnapshot? {
        if didAttemptLoad {
            return cachedSnapshot
        }
        didAttemptLoad = true
        guard let data = try? CodexSecureAtomicFile.read(
            from: fileURL,
            maximumBytes: Self.maximumIndexBytes
        ) else {
            return nil
        }
        cachedSnapshot = try? decoder.decode(CodexLocalUsageIndexSnapshot.self, from: data)
        return cachedSnapshot
    }

    public func summary(
        in rootURL: URL,
        capturedAt: Date = Date(),
        maximumFiles: Int = CodexLocalUsageDirectoryReader.defaultMaximumFiles,
        maximumBytes: UInt64 = CodexLocalUsageDirectoryReader.defaultMaximumBytesPerScan,
        maximumRetainedEntries: Int = CodexLocalUsageDirectoryReader.defaultMaximumRetainedEntries
    ) throws -> CodexLocalUsageSummary {
        // A scan that was cancelled before the index was deleted must not build the index again.
        try Task.checkCancellation()
        let stored = load()
        let previous = stored?.version == CodexLocalUsageIndex.currentVersion
            && stored?.rootPath == rootURL.path ? stored : nil
        if previous == nil {
            cachedSummary = nil
            hasSavedCompleteIndex = false
            lastSaveAt = nil
        }
        let result = try CodexLocalUsageDirectoryReader.incrementalSummary(
            in: rootURL,
            previous: previous,
            previousSummary: cachedSummary,
            capturedAt: capturedAt,
            maximumFiles: maximumFiles,
            maximumBytes: maximumBytes,
            maximumRetainedEntries: maximumRetainedEntries
        )
        if result.index.files != previous?.files
            || result.index.parserStates != previous?.parserStates
            || result.index.entries != previous?.entries
            || result.index.omittedEntryCountsByFile != previous?.omittedEntryCountsByFile {
            hasUnsavedChanges = true
        }
        cachedSnapshot = result.index
        cachedSummary = result.summary

        // An older index on disk is harmless: the next launch reads on from where it ends.
        let isComplete = result.summary.coverage.isSelectedSetIndexed
        let isSaveDue = lastSaveAt.map { abs(capturedAt.timeIntervalSince($0)) >= Self.saveInterval } ?? true
        if hasUnsavedChanges, isSaveDue || (isComplete && hasSavedCompleteIndex == false) {
            lastSaveAt = capturedAt
            hasSavedCompleteIndex = isComplete || hasSavedCompleteIndex
            // The figures are complete even when the index cannot be saved.
            try? write(result.index)
        }
        return result.summary
    }

    public func save(_ snapshot: CodexLocalUsageIndexSnapshot) throws {
        cachedSnapshot = snapshot
        cachedSummary = nil
        didAttemptLoad = true
        try write(snapshot)
    }

    /// Deletes the saved index and forgets everything that was read. Cancel a scan before this call:
    /// a cancelled scan that has not started yet then ends without a new index.
    public func deleteIndex() throws {
        cachedSnapshot = nil
        cachedSummary = nil
        didAttemptLoad = true
        hasUnsavedChanges = false
        try? CodexSecureAtomicFile.removeUnfinishedWrites(to: fileURL)
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
            // Nothing was saved.
        }
    }

    private func write(_ snapshot: CodexLocalUsageIndexSnapshot) throws {
        let data = try encoder.encode(snapshot)
        guard data.count <= Self.maximumIndexBytes else {
            throw NSError(
                domain: "CodexLocalUsageIndexStore",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Local usage index exceeds its safe size limit."]
            )
        }
        try? CodexSecureAtomicFile.removeUnfinishedWrites(to: fileURL)
        try CodexSecureAtomicFile.write(
            data,
            to: fileURL,
            secureParentDirectory: secureParentDirectory
        )
        hasUnsavedChanges = false
    }

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}
