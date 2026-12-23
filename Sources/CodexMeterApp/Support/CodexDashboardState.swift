import Foundation
import CodexMeterCore

enum CodexLocalUsageLoadState: Sendable, Equatable {
    case idle
    case loading
    case available
    case unavailable(String)

    var statusText: String {
        switch self {
        case .idle: return "Not checked"
        case .loading: return "Indexing local sessions"
        case .available: return "Available"
        case .unavailable(let message): return message
        }
    }
}

struct CodexDashboardState {
    var snapshot: CodexSnapshot?
    var isRefreshing = false
    var lastError: String?
    var lastUpdatedAt: Date?
    var usageHistory: [CodexUsageHistorySample] = []
    /// Why history could not be read or saved, if it could not. Nil when history is healthy.
    var usageHistoryFailure: String?
    var usageInsights: CodexUsageInsights?
    var localUsageSummary: CodexLocalUsageSummary?
    /// The folder `localUsageSummary` was read from. Nil for sample data, which has no folder.
    var localUsageSourceKey: String?
    var localUsageLoadState: CodexLocalUsageLoadState = .idle

    mutating func setHistory(_ history: [CodexUsageHistorySample], now: Date = Date()) {
        usageHistory = history
        usageHistoryFailure = nil
        refreshInsights(now: now)
    }

    mutating func setHistory(_ state: CodexHistoryRepositoryState) {
        usageHistory = state.samples
        usageHistoryFailure = state.failure
        usageInsights = state.insights
    }

    /// A scan of `source` starts. A summary read from another folder leaves at once, so a new
    /// location is never shown with the previous folder's coverage.
    mutating func beginLocalUsageLoad(source: String) {
        if localUsageSourceKey != source {
            localUsageSummary = nil
            localUsageSourceKey = nil
        }
        localUsageLoadState = .loading
    }

    mutating func applyLocalUsageResult(_ result: CodexLocalUsageFetchResult, source: String) {
        switch result {
        case .available(let summary):
            localUsageSummary = summary
            localUsageSourceKey = source
            localUsageLoadState = .available
        case .unavailable(let message):
            if localUsageSourceKey != source {
                localUsageSummary = nil
                localUsageSourceKey = nil
            }
            localUsageLoadState = .unavailable(message)
        }
    }

    mutating func applySnapshot(_ snapshot: CodexSnapshot, history: [CodexUsageHistorySample]) {
        self.snapshot = snapshot
        lastUpdatedAt = snapshot.capturedAt
        lastError = nil
        usageHistory = history
        usageHistoryFailure = nil
        refreshInsights(now: snapshot.capturedAt)
    }

    mutating func applySnapshot(_ snapshot: CodexSnapshot, historyState: CodexHistoryRepositoryState) {
        self.snapshot = snapshot
        lastUpdatedAt = snapshot.capturedAt
        lastError = nil
        usageHistory = historyState.samples
        usageHistoryFailure = historyState.failure
        usageInsights = historyState.insights
    }

    mutating func clearSnapshot(
        keepHistory: Bool = true,
        keepLocalUsage: Bool = true,
        now: Date = Date()
    ) {
        snapshot = nil
        lastUpdatedAt = nil
        lastError = nil
        if keepHistory == false {
            usageHistory = []
            usageHistoryFailure = nil
        }
        if keepLocalUsage == false {
            localUsageSummary = nil
            localUsageSourceKey = nil
            localUsageLoadState = .idle
        }
        refreshInsights(now: now)
    }

    mutating func setError(_ message: String?, now: Date = Date()) {
        lastError = message
        refreshInsights(now: now)
    }

    mutating func applyPreview(now: Date) {
        snapshot = CodexPreviewData.snapshot(now: now)
        usageHistory = CodexPreviewData.history(now: now)
        localUsageSummary = CodexPreviewData.localUsageSummary(now: now)
        localUsageSourceKey = nil
        localUsageLoadState = .available
        lastUpdatedAt = now
        lastError = nil
        refreshInsights(now: now)
    }

    /// A reading is judged at its own moment until one of its windows resets. After that it
    /// describes a finished window, so it is judged against the present.
    mutating func refreshInsights(now: Date = Date()) {
        let periods = snapshot?.codexLimit?.resolvedPeriods
        let resetPassed = CodexQuotaFreshness(observedAt: snapshot?.capturedAt)
            .anyResetPassed([periods?.fiveHour?.resetsAt, periods?.weekly?.resetsAt], at: now)
        usageInsights = CodexUsageHistoryAnalytics.insights(
            snapshot: snapshot,
            samples: usageHistory,
            now: resetPassed ? now : snapshot?.capturedAt ?? lastUpdatedAt ?? now
        )
    }
}
