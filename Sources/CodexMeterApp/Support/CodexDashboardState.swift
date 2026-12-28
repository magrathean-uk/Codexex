import Foundation
import CodexMeterCore

enum CodexLocalUsageLoadState: Sendable, Equatable {
    case idle
    case loading
    case available
    case unavailable(String)
}

struct CodexDashboardState {
    var snapshot: CodexSnapshot?
    var isRefreshing = false
    var lastError: String?
    var lastUpdatedAt: Date?
    var usageHistory: [CodexUsageHistorySample] = []
    /// Why history could not be read or saved, if it could not. Nil when history is healthy.
    var usageHistoryFailure: String?
    /// Stored readings that name no account. They are not part of `usageHistory`.
    var unassignedHistoryCount = 0
    var usageInsights: CodexUsageInsights?
    var localUsageSummary: CodexLocalUsageSummary?
    /// The folder `localUsageSummary` was read from. Nil for sample data, which has no folder.
    var localUsageSourceKey: String?
    var localUsageLoadState: CodexLocalUsageLoadState = .idle

    mutating func setHistory(_ state: CodexHistoryRepositoryState) {
        usageHistory = state.samples
        usageHistoryFailure = state.failure
        unassignedHistoryCount = state.unassignedCount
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

    mutating func applySnapshot(_ snapshot: CodexSnapshot, historyState: CodexHistoryRepositoryState) {
        self.snapshot = snapshot
        lastUpdatedAt = snapshot.capturedAt
        lastError = nil
        usageHistory = historyState.samples
        usageHistoryFailure = historyState.failure
        unassignedHistoryCount = historyState.unassignedCount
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
            unassignedHistoryCount = 0
        }
        if keepLocalUsage == false {
            clearLocalUsage()
        }
        refreshInsights(now: now)
    }

    mutating func clearLocalUsage() {
        localUsageSummary = nil
        localUsageSourceKey = nil
        localUsageLoadState = .idle
    }

    /// The forecast stays as it is: a failed check changes none of its inputs.
    mutating func setError(_ message: String?) {
        lastError = message
    }

    mutating func applyPreview(now: Date) {
        snapshot = CodexPreviewData.snapshot(now: now)
        usageHistory = CodexPreviewData.history(now: now)
        usageHistoryFailure = nil
        unassignedHistoryCount = 0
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
            historyFailure: usageHistoryFailure,
            now: resetPassed ? now : snapshot?.capturedAt ?? lastUpdatedAt ?? now
        )
    }
}
