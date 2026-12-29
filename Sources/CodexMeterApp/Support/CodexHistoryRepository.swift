#if os(macOS)
import Foundation
import CodexMeterCore

struct CodexHistoryRepositoryState: Equatable {
    let samples: [CodexUsageHistorySample]
    let insights: CodexUsageInsights?
    /// Set when history could not be read or saved. The samples are then incomplete, and an empty
    /// series means "unavailable", not "first use".
    let failure: String?
    /// Stored readings that name no account. They are not part of `samples`.
    let unassignedCount: Int

    init(
        samples: [CodexUsageHistorySample],
        insights: CodexUsageInsights?,
        failure: String? = nil,
        unassignedCount: Int = 0
    ) {
        self.samples = samples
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

    nonisolated var generation: Int { store.generation }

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
        let result = await store.launchResult(now: now, scope: scope)
        return state(snapshot: nil, result: result, now: now)
    }

    func append(
        snapshot: CodexSnapshot,
        now: Date = Date(),
        generation: Int? = nil
    ) async -> CodexHistoryRepositoryState {
        let result = await store.appendResult(snapshot: snapshot, now: now, generation: generation)
        return state(snapshot: snapshot, result: result, now: snapshot.capturedAt)
    }

    private func state(
        snapshot: CodexSnapshot?,
        result: CodexUsageHistoryResult,
        now: Date
    ) -> CodexHistoryRepositoryState {
        CodexHistoryRepositoryState(
            samples: result.samples,
            insights: CodexUsageHistoryAnalytics.insights(
                snapshot: snapshot,
                samples: result.samples,
                historyFailure: result.failure,
                now: snapshot?.capturedAt ?? now
            ),
            failure: result.failure,
            unassignedCount: result.unassignedCount
        )
    }
}
#endif
