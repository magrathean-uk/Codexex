#if os(macOS)
import Foundation
import CodexMeterCore

struct CodexHistoryRepositoryState: Equatable {
    let samples: [CodexUsageHistorySample]
    let forecastSamples: [CodexUsageHistorySample]
    let insights: CodexUsageInsights?
    /// Set when history could not be read or saved. The samples are then incomplete, and an empty
    /// series means "unavailable", not "first use".
    let failure: String?
    /// Stored readings that name no account. They are not part of `samples`.
    let unassignedCount: Int

    init(
        samples: [CodexUsageHistorySample],
        forecastSamples: [CodexUsageHistorySample],
        insights: CodexUsageInsights?,
        failure: String? = nil,
        unassignedCount: Int = 0
    ) {
        self.samples = samples
        self.forecastSamples = forecastSamples
        self.insights = insights
        self.failure = failure
        self.unassignedCount = unassignedCount
    }
}

actor CodexHistoryRepository {
    private let store: CodexUsageHistoryStore

    init(store: CodexUsageHistoryStore = CodexUsageHistoryStore()) {
        self.store = store
    }

    /// Stops every use of the history file before a reset deletes it. Reverse it with `reopen` if the reset fails.
    nonisolated func close() { store.close() }

    nonisolated func reopen(discardingUnsaved: Bool) { store.reopen(discardingUnsaved: discardingUnsaved) }

    /// After `close()`, returns once a write that was already running has ended.
    nonisolated func finishRunningWrite() async { await store.finishRunningCall() }

    func load(
        snapshot: CodexSnapshot?,
        now: Date = Date()
    ) async -> CodexHistoryRepositoryState {
        let result = await store.loadResult(now: now, scope: snapshot?.accountScope)
        return state(snapshot: snapshot, result: result, now: now)
    }

    /// The stored series of an account whose reading is not known yet, such as before the first check of a launch.
    func load(
        scope: CodexAccountScope?,
        now: Date = Date()
    ) async -> CodexHistoryRepositoryState {
        let result = CodexUsageHistoryResult(
            samples: await store.load(now: now, scope: scope),
            // `loadResult` hands out the report of a damaged file only once. It is left for the first check.
            failure: scope == nil ? nil : await store.persistenceFailure(),
            unassignedCount: await store.loadResult(now: now, scope: nil).unassignedCount
        )
        return state(snapshot: nil, result: result, now: now)
    }

    func append(
        snapshot: CodexSnapshot,
        now: Date = Date()
    ) async -> CodexHistoryRepositoryState {
        let result = await store.appendResult(snapshot: snapshot, now: now)
        return state(snapshot: snapshot, result: result, now: snapshot.capturedAt)
    }

    private func state(
        snapshot: CodexSnapshot?,
        result: CodexUsageHistoryResult,
        now: Date
    ) -> CodexHistoryRepositoryState {
        let forecastSamples = result.samples.filter { sample in
            sample.fiveHour != nil || sample.weekly != nil
        }
        return CodexHistoryRepositoryState(
            samples: result.samples,
            forecastSamples: forecastSamples,
            insights: CodexUsageHistoryAnalytics.insights(
                snapshot: snapshot,
                samples: forecastSamples,
                now: snapshot?.capturedAt ?? now
            ),
            failure: result.failure,
            unassignedCount: result.unassignedCount
        )
    }
}
#endif
