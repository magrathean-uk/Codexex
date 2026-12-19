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

    init(
        samples: [CodexUsageHistorySample],
        forecastSamples: [CodexUsageHistorySample],
        insights: CodexUsageInsights?,
        failure: String? = nil
    ) {
        self.samples = samples
        self.forecastSamples = forecastSamples
        self.insights = insights
        self.failure = failure
    }
}

actor CodexHistoryRepository {
    private let store: CodexUsageHistoryStore

    init(store: CodexUsageHistoryStore = CodexUsageHistoryStore()) {
        self.store = store
    }

    func load(
        snapshot: CodexSnapshot?,
        now: Date = Date()
    ) async -> CodexHistoryRepositoryState {
        let result = await store.loadResult(now: now, scope: snapshot?.accountScope)
        return state(snapshot: snapshot, samples: result.samples, failure: result.failure, now: now)
    }

    /// Samples for an account that is known before any snapshot has arrived (for example after a restore).
    func load(scope: CodexAccountScope?, now: Date = Date()) async -> CodexHistoryRepositoryState {
        let result = await store.loadResult(now: now, scope: scope)
        return state(snapshot: nil, samples: result.samples, failure: result.failure, now: now)
    }

    func append(
        snapshot: CodexSnapshot,
        now: Date = Date()
    ) async -> CodexHistoryRepositoryState {
        let result = await store.appendResult(snapshot: snapshot, now: now)
        return state(snapshot: snapshot, samples: result.samples, failure: result.failure, now: snapshot.capturedAt)
    }

    private func state(
        snapshot: CodexSnapshot?,
        samples: [CodexUsageHistorySample],
        failure: String?,
        now: Date
    ) -> CodexHistoryRepositoryState {
        let forecastSamples = samples.filter { sample in
            sample.fiveHour != nil || sample.weekly != nil
        }
        return CodexHistoryRepositoryState(
            samples: samples,
            forecastSamples: forecastSamples,
            insights: CodexUsageHistoryAnalytics.insights(
                snapshot: snapshot,
                samples: forecastSamples,
                now: snapshot?.capturedAt ?? now
            ),
            failure: failure
        )
    }
}
#endif
