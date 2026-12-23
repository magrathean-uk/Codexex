#if os(macOS)
import Foundation
import CodexMeterCore

/// What the Local activity section is showing. Each case is a different statement about the
/// selected folder, so loading, recent indexing, complete indexing, no sessions, sessions without
/// token usage and unavailable never read as one another.
enum CodexLocalUsageState: Equatable {
    case notChecked
    case loading
    case recent
    case complete
    /// No session reports token usage; `filesFound` tells whether there are session files at all.
    case noSessions(filesFound: Bool)
    case unavailable(String)
}

struct CodexLocalUsagePresentation: Equatable {
    let state: CodexLocalUsageState
    /// Whether a summary read from the selected folder is shown.
    let showsSummary: Bool

    static func resolve(
        summary: CodexLocalUsageSummary?,
        loadState: CodexLocalUsageLoadState
    ) -> CodexLocalUsagePresentation {
        if case .unavailable(let message) = loadState {
            return CodexLocalUsagePresentation(state: .unavailable(message), showsSummary: summary != nil)
        }
        guard let summary else {
            if case .loading = loadState {
                return CodexLocalUsagePresentation(state: .loading, showsSummary: false)
            }
            return CodexLocalUsagePresentation(state: .notChecked, showsSummary: false)
        }
        let coverage = summary.coverage
        if summary.sessions.isEmpty, coverage.isSelectedSetIndexed || coverage.isKnown == false {
            return CodexLocalUsagePresentation(
                state: .noSessions(filesFound: coverage.discoveredFileCount > 0),
                showsSummary: false
            )
        }
        return CodexLocalUsagePresentation(
            state: coverage.isComplete ? .complete : .recent,
            showsSummary: true
        )
    }

    /// Short trailing text for the collapsed row; the full coverage wraps in the detail.
    var scopeText: String {
        switch state {
        case .notChecked: "Not checked"
        case .loading: "Indexing…"
        case .recent: "Recent sessions"
        case .complete: "All sessions"
        case .noSessions(let filesFound): filesFound ? "No token usage" : "No sessions"
        case .unavailable: "Unavailable"
        }
    }

    var message: String? {
        switch state {
        case .notChecked: "Local activity has not been read yet."
        case .loading: "Indexing local sessions in the selected folder."
        case .noSessions(filesFound: false): "No Codex sessions were found in the selected folder."
        case .noSessions(filesFound: true): "Session files were found, but none of them reports token usage."
        case .unavailable(let message): message
        case .recent, .complete: nil
        }
    }

    /// Every failure and empty folder offers exactly one folder action.
    var showsFolderAction: Bool {
        switch state {
        case .notChecked, .noSessions(filesFound: false), .unavailable: true
        case .loading, .recent, .complete, .noSessions(filesFound: true): false
        }
    }

    static let separationNote =
        "Counted from session files on this Mac. This is not your subscription allowance."
}

/// Counts for the Local activity card. The exact figure behind a compact one is always available
/// in detail.
enum CodexLocalUsageText {
    /// Every Git worktree is a folder of its own, so the count says folders and not projects.
    static func headerSummary(sessions: Int, folders: Int) -> String {
        "\(count(sessions, "session")) · \(count(folders, "folder"))"
    }

    static func count(_ value: Int, _ noun: String) -> String {
        value == 1 ? "1 \(noun)" : "\(exact(value)) \(noun)s"
    }

    static func exact(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    static func compactTokens(_ value: Int) -> String {
        CodexLocalUsageAggregator.compactTokens(value)
    }
}
#endif
