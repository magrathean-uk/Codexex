#if os(macOS)
import Foundation
import CodexMeterCore

/// What the Local activity section is showing. Each case is a different statement about the
/// selected folder, so loading, recent indexing, complete indexing, no sessions and unavailable
/// never read as one another.
enum CodexLocalUsageState: Equatable {
    case notChecked
    case loading
    case recent
    case complete
    case noSessions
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
            return CodexLocalUsagePresentation(state: .noSessions, showsSummary: false)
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
        case .noSessions: "No sessions"
        case .unavailable: "Unavailable"
        }
    }

    var message: String? {
        switch state {
        case .notChecked: "Local activity has not been read yet."
        case .loading: "Indexing local sessions in the selected folder."
        case .noSessions: "No Codex sessions were found in the selected folder."
        case .unavailable(let message): message
        case .recent, .complete: nil
        }
    }

    /// Every failure and empty result offers exactly one folder action.
    var showsFolderAction: Bool {
        switch state {
        case .notChecked, .noSessions, .unavailable: true
        case .loading, .recent, .complete: false
        }
    }

    static let separationNote =
        "Counted from session files on this Mac. This is not your subscription allowance."
}

/// Counts for the Local activity card. Compact forms keep three significant digits and never
/// round across a unit boundary; the exact figure is always available in detail.
enum CodexLocalUsageText {
    static func headerSummary(sessions: Int, projects: Int) -> String {
        "\(count(sessions, "session")) · \(count(projects, "project"))"
    }

    static func count(_ value: Int, _ noun: String) -> String {
        value == 1 ? "1 \(noun)" : "\(exact(value)) \(noun)s"
    }

    static func exact(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    static func compactTokens(_ value: Int) -> String {
        guard value >= 1_000 else { return String(max(value, 0)) }
        let units: [(suffix: String, size: Double)] = [("K", 1e3), ("M", 1e6), ("B", 1e9)]
        let index = value >= 1_000_000_000 ? 2 : value >= 1_000_000 ? 1 : 0
        let scaled = Double(value) / units[index].size
        let decimals = scaled < 10 ? 2 : scaled < 100 ? 1 : 0
        let factor = pow(10.0, Double(decimals))
        let rounded = (scaled * factor).rounded() / factor
        // Rounding up to 1000 would read as the next unit (1000K for 999,999). Keep the lower
        // unit and its extra digits instead.
        if rounded >= 1000 {
            let floored = (scaled * 1000).rounded(.down) / 1000
            return trimmed(floored, decimals: 3) + units[index].suffix
        }
        return trimmed(rounded, decimals: decimals) + units[index].suffix
    }

    private static func trimmed(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }
}
#endif
