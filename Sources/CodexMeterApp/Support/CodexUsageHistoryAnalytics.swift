import Foundation
import SwiftUI
import CodexMeterCore

enum CodexUsageHistorySeries {
    case fiveHour
    case weekly
}

enum CodexUsageInsightTone: Equatable {
    case safe
    case caution
    case danger

    var color: Color {
        switch self {
        case .safe:
            .green
        case .caution:
            .orange
        case .danger:
            .red
        }
    }

    init(_ tone: CodexUsageForecast.Tone) {
        switch tone {
        case .safe:
            self = .safe
        case .caution:
            self = .caution
        case .danger:
            self = .danger
        }
    }
}

struct CodexUsageInsightRow: Equatable {
    let title: String
    let message: String
    let detail: String?
    let tone: CodexUsageInsightTone
    /// Without a running window the tone is caution by construction and describes no pressure.
    var evidence: CodexForecastEvidence = .currentCycle
}

struct CodexUsageInsights: Equatable {
    let weeklyPace: CodexUsageForecast
    let fiveHourPressure: CodexUsageInsightRow
    let recentPeaks: CodexUsageInsightRow
}

struct CodexUsageHistoryPoint: Identifiable, Equatable {
    let id: String
    let date: Date
    let usedPercent: Double
    let resetsAt: Date?
    let windowDurationMinutes: Int?
}

struct CodexMonthlyUsageHistory: Equatable {
    let peakPercent: Double
    let averageDailyPeakPercent: Double
    let dayCount: Int
    let sampleCount: Int

    var headline: String {
        "Peak \(Int(peakPercent.rounded()))%"
    }

    var detail: String {
        let dayWord = dayCount == 1 ? "day" : "days"
        return "30d avg \(Int(averageDailyPeakPercent.rounded()))% · \(dayCount) \(dayWord)"
    }
}

enum CodexForecastConfidence: Equatable {
    case tooEarly
    case learning
    case estimatedFromHistory
    case patternMatched
    case machineLearned
    case stable
    case volatile

    var label: String {
        switch self {
        case .tooEarly:
            return "Too early"
        case .learning:
            return "Learning"
        case .estimatedFromHistory:
            return "Early estimate"
        case .patternMatched:
            return "Pattern matched"
        case .machineLearned:
            return "Past-cycle range"
        case .stable:
            return "Stable"
        case .volatile:
            return "Volatile"
        }
    }
}

/// Whether a forecast rests on a reading from the cycle that is active now.
enum CodexForecastEvidence: Equatable {
    case currentCycle
    /// No reading for the active cycle: the window is absent, its reset is missing or
    /// passed, or the stored readings belong to an older cycle.
    case noCurrentCycle
    /// History could not be read or saved, so readings can be missing and nothing is estimated.
    case historyUnavailable
}

struct CodexUsageForecast: Equatable {
    enum Tone {
        case safe
        case caution
        case danger

        var color: Color {
            switch self {
            case .safe:
                .green
            case .caution:
                .orange
            case .danger:
                .red
            }
        }
    }

    let message: String
    let tone: Tone
    let confidence: CodexForecastConfidence
    let currentPercent: Double?
    let projectedPercentAtReset: Double?
    let paceVariancePercent: Double?
    let sampleCount: Int
    let resetAt: Date?
    let detail: String?
    let likelyLowerPercent: Double?
    let likelyUpperPercent: Double?
    let modelReadiness: CodexForecastModelReadiness?
    let evidence: CodexForecastEvidence

    init(
        message: String,
        tone: Tone,
        confidence: CodexForecastConfidence,
        currentPercent: Double?,
        projectedPercentAtReset: Double?,
        paceVariancePercent: Double?,
        sampleCount: Int = 0,
        resetAt: Date? = nil,
        detail: String? = nil,
        likelyLowerPercent: Double? = nil,
        likelyUpperPercent: Double? = nil,
        modelReadiness: CodexForecastModelReadiness? = nil,
        evidence: CodexForecastEvidence = .currentCycle
    ) {
        self.evidence = evidence
        self.message = message
        self.tone = tone
        self.confidence = confidence
        self.currentPercent = currentPercent
        self.projectedPercentAtReset = projectedPercentAtReset
        self.paceVariancePercent = paceVariancePercent
        self.sampleCount = sampleCount
        self.resetAt = resetAt
        self.detail = detail
        self.likelyLowerPercent = likelyLowerPercent
        self.likelyUpperPercent = likelyUpperPercent
        self.modelReadiness = modelReadiness
    }

    /// The tone describes use only when this cycle has a projection. Without one it is caution by
    /// construction and must not raise a severity.
    var isMeasured: Bool { evidence == .currentCycle && projectedPercentAtReset != nil }

    /// Nothing is left until the reset, so there is no pace to describe.
    var isUsedUp: Bool { isMeasured && (currentPercent ?? 0) >= 100 }

    /// True only for a measured zero: a current reading and a projection both exist and both are
    /// (almost) nothing. A missing value is never treated as zero.
    var isMeasuredZeroPressure: Bool {
        guard evidence == .currentCycle,
              let current = currentPercent,
              let projected = projectedPercentAtReset else {
            return false
        }
        return max(current, projected) < 0.5
    }

    /// "likely 60-75% used by reset Thu 14:00". Nil without a projection and a reset time.
    func likelyUseSentence(now: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String? {
        guard evidence == .currentCycle,
              let projected = projectedPercentAtReset,
              let resetAt else { return nil }
        let range: String
        if let lower = likelyLowerPercent, let upper = likelyUpperPercent,
           Int(upper.rounded()) - Int(lower.rounded()) >= 2 {
            range = "\(CodexQuotaPercentFormatter.projectionText(usedPercent: lower).replacingOccurrences(of: "%", with: ""))-\(CodexQuotaPercentFormatter.projectionText(usedPercent: upper))"
        } else {
            range = CodexQuotaPercentFormatter.projectionText(usedPercent: projected)
        }
        let when = CodexTimeText.dayAndClock(resetAt, now: now, timeZone: timeZone)
        return "likely \(range) used by reset \(when)"
    }
}

/// How much the stored history can support an estimate right now.
enum CodexHistoryAvailability: Equatable {
    /// History loaded fine and holds nothing yet.
    case firstUse
    /// History could not be read or saved; the current quota is unaffected.
    case unavailable
    /// Readings exist but not enough for this cycle.
    case learning
    /// A projection backed by readings in the active cycle.
    case supportedEstimate
    /// Only earlier cycles (or too little of this one) back the estimate.
    case olderEstimate

    static func resolve(
        sampleCount: Int,
        forecast: CodexUsageForecast?,
        failure: String?
    ) -> CodexHistoryAvailability {
        if failure != nil { return .unavailable }
        if sampleCount == 0 { return .firstUse }
        guard let forecast else { return .learning }
        if forecast.evidence == .noCurrentCycle { return .olderEstimate }
        if forecast.projectedPercentAtReset != nil {
            return forecast.confidence == .estimatedFromHistory ? .olderEstimate : .supportedEstimate
        }
        return .learning
    }

    var explanation: String {
        switch self {
        case .firstUse:
            return "No history yet. It builds each time quota is checked; estimates need a few readings in one cycle."
        case .unavailable:
            return "Usage history could not be read or saved, so estimates are paused. Current quota is unaffected."
        case .learning:
            return "Learning this cycle. An estimate appears after a few readings."
        case .supportedEstimate:
            return "Estimate from readings in this cycle."
        case .olderEstimate:
            return "Based on earlier cycles; this cycle has too little data to confirm it."
        }
    }
}

struct CodexForecastModelReadiness: Equatable {
    let historyDays: Int
    let sampleCount: Int
    let cycleCount: Int
    let requiredHistoryDays: Int
    let requiredSamples: Int
    let requiredCycles: Int

    var isReady: Bool {
        historyDays >= requiredHistoryDays
            && sampleCount >= requiredSamples
            && cycleCount >= requiredCycles
    }
}

enum CodexUsageHistoryAnalytics {
    static let resetSkewTolerance: TimeInterval = 5 * 60
    private static let mlRequiredHistoryDays = 30
    private static let mlRequiredSamples = 40
    private static let mlRequiredWeeklyCycles = 4
    private static let mlRequiredFiveHourCycles = 20

    struct Observation: Equatable {
        let date: Date
        let usedPercent: Double
        let resetsAt: Date?
        let windowDurationMinutes: Int?
        let planType: String?
    }

    private struct HistoricalProjection {
        let projectedPercent: Double
        let cycleCount: Int
    }

    private struct PatternProjection {
        let projectedPercent: Double
    }

    private struct ForecastRange {
        let lowerPercent: Double
        let upperPercent: Double
    }

    private struct MachineLearnedProjection {
        let projectedPercent: Double
        let margin: Double
        let trainingSampleCount: Int
        let cycleCount: Int
    }

    // MARK: - Preparation

    /// Sorted, resolved observations for both series, built from one pass over the samples.
    struct PreparedHistory: Equatable {
        let fiveHour: [Observation]
        let weekly: [Observation]

        func observations(for series: CodexUsageHistorySeries) -> [Observation] {
            switch series {
            case .fiveHour: fiveHour
            case .weekly: weekly
            }
        }

        /// Whether the newest reading that `now` has reached names a weekly reset. One with a 5-hour
        /// window alone does not.
        func newestReadingNamesWeeklyReset(at now: Date) -> Bool {
            guard let latestWeekly = weekly.last(where: { $0.date <= now }), latestWeekly.resetsAt != nil else {
                return false
            }
            let latestFiveHour = fiveHour.last { $0.date <= now }
            return latestFiveHour.map { $0.date <= latestWeekly.date } ?? true
        }
    }

    /// Count of insight evaluations, for tests. Read deltas, never absolute values.
    final class Diagnostics: @unchecked Sendable {
        private let lock = NSLock()
        private var fiveHourPreparations = 0
        private var insightEvaluations = 0

        var fiveHourPreparationCount: Int { lock.lock(); defer { lock.unlock() }; return fiveHourPreparations }
        var insightEvaluationCount: Int { lock.lock(); defer { lock.unlock() }; return insightEvaluations }
        func recordFiveHourPreparation() { lock.lock(); fiveHourPreparations += 1; lock.unlock() }
        func recordInsightEvaluation() { lock.lock(); insightEvaluations += 1; lock.unlock() }
    }

    static let diagnostics = Diagnostics()

    /// For callers that use both series. A caller of one series takes `resolvedObservations`.
    static func prepare(samples: [CodexUsageHistorySample]) -> PreparedHistory {
        diagnostics.recordFiveHourPreparation()
        var fiveHour: [Observation] = []
        var weekly: [Observation] = []
        for sample in samples where sample.fiveHour != nil || sample.weekly != nil {
            let planType = CodexPlanMark.normalized(sample.planType)
            if let window = sample.fiveHour {
                fiveHour.append(Observation(
                    date: sample.capturedAt,
                    usedPercent: window.usedPercent,
                    resetsAt: window.resetsAt,
                    windowDurationMinutes: window.windowDurationMinutes,
                    planType: planType
                ))
            }
            if let window = sample.weekly {
                weekly.append(Observation(
                    date: sample.capturedAt,
                    usedPercent: window.usedPercent,
                    resetsAt: window.resetsAt,
                    windowDurationMinutes: window.windowDurationMinutes,
                    planType: planType
                ))
            }
        }
        return PreparedHistory(
            fiveHour: fiveHour.sorted { $0.date < $1.date },
            weekly: weekly.sorted { $0.date < $1.date }
        )
    }

    // MARK: - Insights

    /// Weekly pace needs a stored reading for the active account's current weekly cycle, unless the
    /// snapshot itself shows a full allowance. Samples of other accounts are ignored, and stored
    /// readings of an older cycle never drive the result.
    /// With a `historyFailure` readings can be missing, so the weekly estimate pauses everywhere, as the
    /// history itself says. What the current reading alone shows stays: a full allowance and the 5-hour use.
    static func insights(
        snapshot: CodexSnapshot?,
        samples: [CodexUsageHistorySample],
        historyFailure: String? = nil,
        now: Date = Date()
    ) -> CodexUsageInsights? {
        diagnostics.recordInsightEvaluation()
        guard let codexLimit = snapshot?.limits.first(where: { $0.bucket == .codex }) else {
            return nil
        }

        // The store keeps readings from a few minutes ahead of the clock. They wait until `now` reaches them.
        let scope = snapshot?.accountScope?.rawValue
        let accountSamples = samples.filter { sample in
            sample.capturedAt <= now
                && (scope == nil || sample.accountScope == nil || sample.accountScope == scope)
        }
        let weeklyWindow = codexLimit.weeklyWindow
        let weeklyPace: CodexUsageForecast
        if let weeklyWindow, let resetAt = weeklyWindow.resetsAt, resetAt > now {
            let historyPace = forecast(
                observations: resolvedObservations(from: accountSamples, series: .weekly),
                series: .weekly,
                expectedResetAt: resetAt
            )
            // The snapshot alone proves a full allowance, even when history lacks that reading.
            if weeklyWindow.clampedUsedPercent >= 100, historyFailure != nil || historyPace.isUsedUp == false {
                weeklyPace = usedUpForecast(
                    paceVariancePercent: nil,
                    sampleCount: historyPace.sampleCount,
                    resetAt: resetAt,
                    modelReadiness: historyPace.modelReadiness
                )
            } else if historyFailure != nil {
                weeklyPace = pausedForecast(currentPercent: weeklyWindow.clampedUsedPercent, resetAt: resetAt)
            } else {
                weeklyPace = historyPace
            }
        } else {
            weeklyPace = noCurrentCycleForecast(
                currentPercent: weeklyWindow?.clampedUsedPercent,
                resetAt: weeklyWindow?.resetsAt,
                resetPassed: weeklyWindow?.resetsAt.map { $0 <= now } ?? false
            )
        }

        return CodexUsageInsights(
            weeklyPace: weeklyPace,
            fiveHourPressure: self.fiveHourPressure(
                from: codexLimit.fiveHourWindow,
                now: now
            ),
            recentPeaks: self.recentPeaks(from: accountSamples, now: now)
        )
    }

    private static func noCurrentCycleForecast(
        currentPercent: Double?,
        resetAt: Date?,
        resetPassed: Bool = false,
        modelReadiness: CodexForecastModelReadiness? = nil
    ) -> CodexUsageForecast {
        CodexUsageForecast(
            message: resetPassed ? "Reset passed · check again" : "Need reset data",
            tone: .caution,
            confidence: .tooEarly,
            currentPercent: currentPercent,
            projectedPercentAtReset: nil,
            paceVariancePercent: nil,
            sampleCount: 0,
            resetAt: resetAt,
            detail: nil,
            modelReadiness: modelReadiness,
            evidence: .noCurrentCycle
        )
    }

    /// Says that there is no estimate, and why. It carries no projection and no severity.
    private static func pausedForecast(currentPercent: Double, resetAt: Date) -> CodexUsageForecast {
        CodexUsageForecast(
            message: "Estimates paused",
            tone: .caution,
            confidence: .tooEarly,
            currentPercent: currentPercent,
            projectedPercentAtReset: nil,
            paceVariancePercent: nil,
            sampleCount: 0,
            resetAt: resetAt,
            detail: "Usage history could not be read or saved.",
            modelReadiness: nil,
            evidence: .historyUnavailable
        )
    }

    /// A full allowance can neither rise nor fall before the reset, so no pace is projected.
    private static func usedUpForecast(
        paceVariancePercent: Double?,
        sampleCount: Int,
        resetAt: Date,
        modelReadiness: CodexForecastModelReadiness?
    ) -> CodexUsageForecast {
        CodexUsageForecast(
            message: "Used up until reset",
            tone: .danger,
            confidence: .stable,
            currentPercent: 100,
            projectedPercentAtReset: 100,
            paceVariancePercent: paceVariancePercent,
            sampleCount: sampleCount,
            resetAt: resetAt,
            modelReadiness: modelReadiness
        )
    }

    // MARK: - Date domain and plotted points

    /// The one interval shared by plotted days and monthly statistics: the last `dayCount`
    /// calendar days including today.
    static func trailingDomain(
        dayCount: Int = 30,
        now: Date,
        calendar: Calendar
    ) -> CodexHistoryDateDomain {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(max(dayCount, 1) - 1), to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        return CodexHistoryDateDomain(start: start, end: end, bucket: .day)
    }

    static func monthlyHistory(
        from samples: [CodexUsageHistorySample],
        series: CodexUsageHistorySeries,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> CodexMonthlyUsageHistory? {
        monthlyHistory(
            observations: resolvedObservations(from: samples, series: series),
            now: now,
            calendar: calendar
        )
    }

    static func monthlyHistory(
        observations all: [Observation],
        now: Date,
        calendar: Calendar
    ) -> CodexMonthlyUsageHistory? {
        let domain = trailingDomain(now: now, calendar: calendar)
        let observations = all.filter { $0.date >= domain.start && $0.date <= now }

        guard observations.isEmpty == false else { return nil }

        let dailyPeaks = Dictionary(grouping: observations) { observation in
            calendar.startOfDay(for: observation.date)
        }
        .values
        .compactMap { dayObservations in
            dayObservations
                .map { $0.usedPercent.clamped(to: 0 ... 100) }
                .max()
        }

        guard dailyPeaks.isEmpty == false,
              let peak = dailyPeaks.max() else {
            return nil
        }

        let average = dailyPeaks.reduce(0, +) / Double(dailyPeaks.count)
        return CodexMonthlyUsageHistory(
            peakPercent: peak,
            averageDailyPeakPercent: average,
            dayCount: dailyPeaks.count,
            sampleCount: observations.count
        )
    }

    /// One point per observed day (that day's peak). With `now`, only days inside the trailing
    /// `limit`-day domain are kept, the same interval `monthlyHistory` uses.
    static func points(
        from samples: [CodexUsageHistorySample],
        series: CodexUsageHistorySeries,
        limit: Int = 30,
        now: Date? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [CodexUsageHistoryPoint] {
        points(
            observations: resolvedObservations(from: samples, series: series),
            series: series,
            limit: limit,
            now: now,
            calendar: calendar
        )
    }

    static func points(
        observations all: [Observation],
        series: CodexUsageHistorySeries,
        limit: Int = 30,
        now: Date? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [CodexUsageHistoryPoint] {
        guard limit > 0 else { return [] }

        var observations = all
        if let now {
            let domain = trailingDomain(dayCount: limit, now: now, calendar: calendar)
            observations = all.filter { $0.date >= domain.start && $0.date <= now }
        }
        guard observations.isEmpty == false else { return [] }

        let grouped = Dictionary(grouping: observations) { observation in
            calendar.startOfDay(for: observation.date)
        }

        return grouped
            .keys
            .sorted()
            .suffix(limit)
            .compactMap { day in
                guard let dayObservations = grouped[day] else { return nil }
                let selected = dayObservations.max { lhs, rhs in
                    if lhs.usedPercent != rhs.usedPercent {
                        return lhs.usedPercent < rhs.usedPercent
                    }
                    return lhs.date < rhs.date
                }
                guard let selected else { return nil }

                let suffix = series == .fiveHour ? "h" : "w"
                return CodexUsageHistoryPoint(
                    id: "\(day.timeIntervalSince1970)-\(suffix)",
                    date: day,
                    usedPercent: selected.usedPercent,
                    resetsAt: selected.resetsAt,
                    windowDurationMinutes: selected.windowDurationMinutes
                )
            }
    }

    /// The newest reading inside the domain, at its own instant. A daily point holds that day's
    /// peak, so it never stands in for the latest reading.
    static func latestPoint(
        observations: [Observation],
        in domain: CodexHistoryDateDomain,
        now: Date
    ) -> CodexUsageHistoryPoint? {
        guard let latest = observations.last(where: { $0.date <= now }), latest.date >= domain.start else {
            return nil
        }
        return CodexUsageHistoryPoint(
            id: "\(latest.date.timeIntervalSince1970)-latest",
            date: latest.date,
            usedPercent: latest.usedPercent,
            resetsAt: latest.resetsAt,
            windowDurationMinutes: latest.windowDurationMinutes
        )
    }

    // MARK: - Forecast

    static func forecast(
        from samples: [CodexUsageHistorySample],
        series: CodexUsageHistorySeries,
        expectedResetAt: Date? = nil,
        now: Date? = nil
    ) -> CodexUsageForecast {
        forecast(
            observations: resolvedObservations(from: samples, series: series),
            series: series,
            expectedResetAt: expectedResetAt,
            now: now
        )
    }

    /// With `expectedResetAt` (the active account's current reset) or `now`, a latest stored cycle
    /// that does not match or has already ended yields no projection instead of an old one. The same
    /// goes for a current reading without a reset (`currentResetIsMissing`): the reset of an earlier
    /// reading says nothing about it. Readings later than `now` do not count.
    static func forecast(
        observations all: [Observation],
        series: CodexUsageHistorySeries,
        expectedResetAt: Date? = nil,
        currentResetIsMissing: Bool = false,
        now: Date? = nil
    ) -> CodexUsageForecast {
        let stored = all
        let allObservations = currentPlanObservations(in: now.map { reached(stored, at: $0) } ?? stored)
        let modelReadiness = self.modelReadiness(observations: allObservations, series: series)
        let observations = currentCycleObservations(from: allObservations)
        if let latestReset = observations.last?.resetsAt {
            let mismatched = expectedResetAt.map { resetTimesMatch(latestReset, $0) == false } ?? false
            let ended = now.map { latestReset <= $0 } ?? false
            if mismatched || ended || currentResetIsMissing {
                return noCurrentCycleForecast(
                    currentPercent: nil,
                    resetAt: expectedResetAt,
                    resetPassed: ended && !mismatched && !currentResetIsMissing,
                    modelReadiness: modelReadiness
                )
            }
        }
        guard let latest = observations.last, let resetAt = latest.resetsAt else {
            return CodexUsageForecast(
                message: "Need reset data",
                tone: .caution,
                confidence: .tooEarly,
                currentPercent: nil,
                projectedPercentAtReset: nil,
                paceVariancePercent: nil,
                sampleCount: 0,
                resetAt: nil,
                detail: nil,
                modelReadiness: modelReadiness
            )
        }

        guard let durationMinutes = latest.windowDurationMinutes, durationMinutes > 0 else {
            return CodexUsageForecast(
                message: "Need window data",
                tone: .caution,
                confidence: .tooEarly,
                currentPercent: latest.usedPercent,
                projectedPercentAtReset: nil,
                paceVariancePercent: nil,
                sampleCount: observations.count,
                resetAt: resetAt,
                detail: nil,
                modelReadiness: modelReadiness
            )
        }

        let cycleDuration = TimeInterval(durationMinutes * 60)
        let cycleStart = resetAt.addingTimeInterval(-cycleDuration)
        let elapsedSeconds = latest.date.timeIntervalSince(cycleStart)
        let elapsedFraction = (elapsedSeconds / cycleDuration).clamped(to: 0 ... 1)
        let currentPercent = latest.usedPercent.clamped(to: 0 ... 100)
        let expectedPercentNow = (elapsedFraction * 100).clamped(to: 0 ... 100)
        let variance = currentPercent - expectedPercentNow

        if currentPercent >= 100 {
            return usedUpForecast(
                paceVariancePercent: variance,
                sampleCount: observations.count,
                resetAt: resetAt,
                modelReadiness: modelReadiness
            )
        }

        let rawPaceProjectedPercentAtReset = max(currentPercent, currentPercent / max(elapsedFraction, 0.05))
        let priorCycles = priorCycles(
            in: allObservations,
            excludingResetAt: resetAt,
            durationMinutes: durationMinutes
        )
        let finishedCycles = priorCycles.filter { wasSeen($0, inLast: 0.15, of: cycleDuration) }
        let historicalProjection = historicalProjection(from: finishedCycles)

        guard observations.count >= 3, elapsedFraction >= 0.12 else {
            if let hotStartForecast = earlyHotStartForecast(
                observations: observations,
                currentPercent: currentPercent,
                elapsedFraction: elapsedFraction,
                rawPaceProjection: rawPaceProjectedPercentAtReset,
                historicalProjection: historicalProjection,
                variance: variance,
                resetAt: resetAt,
                modelReadiness: modelReadiness
            ) {
                return hotStartForecast
            }

            // Earlier weeks stand in only while this one is too young to show a pace of its own.
            // Weeks without a known end are the last resort, when fewer than two finished ones exist.
            // Weeks seen only in their first quarter do not count, because their peak is no final use.
            if elapsedFraction < 0.12,
               let historicalProjection = historicalProjection ?? self.historicalProjection(
                   from: priorCycles.filter { wasSeen($0, inLast: 0.75, of: cycleDuration) }
               ) {
                let projectedPercentAtReset = max(
                    currentPercent,
                    historicalProjection.projectedPercent.clamped(to: 0 ... 100)
                )
                let cycleWord = historicalProjection.cycleCount == 1 ? "cycle" : "cycles"

                return CodexUsageForecast(
                    message: "Early estimate \(Int(projectedPercentAtReset.rounded()))% by reset",
                    tone: tone(for: projectedPercentAtReset),
                    confidence: .estimatedFromHistory,
                    currentPercent: currentPercent,
                    projectedPercentAtReset: projectedPercentAtReset,
                    paceVariancePercent: nil,
                    sampleCount: observations.count,
                    resetAt: resetAt,
                    detail: "From \(historicalProjection.cycleCount) prior \(cycleWord)",
                    likelyLowerPercent: projectedPercentAtReset,
                    likelyUpperPercent: projectedPercentAtReset,
                    modelReadiness: modelReadiness
                )
            }

            let confidence: CodexForecastConfidence = observations.count <= 1 && elapsedFraction < 0.06
                ? .tooEarly
                : .learning
            let message = confidence == .tooEarly ? "Too early to call" : "Learning this cycle"

            return CodexUsageForecast(
                message: message,
                tone: .caution,
                confidence: confidence,
                currentPercent: currentPercent,
                projectedPercentAtReset: nil,
                paceVariancePercent: nil,
                sampleCount: observations.count,
                resetAt: resetAt,
                detail: learningDetail(
                    sampleCount: observations.count,
                    elapsedFraction: elapsedFraction,
                    cycleDuration: cycleDuration
                ),
                modelReadiness: modelReadiness
            )
        }

        let isVolatile = isVolatile(
            observations: observations,
            cycleStart: cycleStart,
            cycleDuration: cycleDuration
        )
        let paceProjectedPercentAtReset = temperedPaceProjection(
            rawProjection: rawPaceProjectedPercentAtReset,
            currentPercent: currentPercent,
            elapsedFraction: elapsedFraction,
            historicalProjection: historicalProjection,
            isVolatile: isVolatile
        )
        let patternProjection = matchingPatternProjection(
            finishedCycles: finishedCycles,
            series: series,
            timeLeft: resetAt.timeIntervalSince(latest.date),
            currentPercent: currentPercent
        )
        var projectedPercentAtReset = patternAdjustedProjection(
            paceProjection: paceProjectedPercentAtReset,
            patternProjection: patternProjection?.projectedPercent,
            currentPercent: currentPercent
        )
        let mlProjection = machineLearnedProjection(
            finishedCycles: finishedCycles,
            series: series,
            cycleDuration: cycleDuration,
            currentPercent: currentPercent,
            elapsedFraction: elapsedFraction,
            rawPaceProjection: rawPaceProjectedPercentAtReset,
            // This week's own pace, not the one pulled towards earlier weeks: when those differ
            // widely, that one would cut a correct high prediction.
            upperLimit: max(rawPaceProjectedPercentAtReset, patternProjection?.projectedPercent ?? 0),
            modelReadiness: modelReadiness
        )
        if let mlProjection {
            projectedPercentAtReset = max(
                currentPercent,
                (mlProjection.projectedPercent * 0.7) + (projectedPercentAtReset * 0.3)
            )
        }
        let confidence: CodexForecastConfidence
        if isVolatile {
            confidence = .volatile
        } else if mlProjection != nil {
            confidence = .machineLearned
        } else if projectedPercentAtReset > paceProjectedPercentAtReset + 1 {
            confidence = .patternMatched
        } else {
            confidence = .stable
        }
        let range = forecastRange(
            projection: projectedPercentAtReset,
            currentPercent: currentPercent,
            confidence: confidence,
            modelMargin: mlProjection?.margin
        )

        return CodexUsageForecast(
            message: "Projected \(Int(projectedPercentAtReset.rounded()))% by reset",
            tone: tone(for: projectedPercentAtReset),
            confidence: confidence,
            currentPercent: currentPercent,
            projectedPercentAtReset: projectedPercentAtReset,
            paceVariancePercent: variance,
            sampleCount: observations.count,
            resetAt: resetAt,
            detail: forecastDetail(
                variance: variance,
                sampleCount: observations.count,
                confidence: confidence,
                mlProjection: mlProjection
            ),
            likelyLowerPercent: range.lowerPercent,
            likelyUpperPercent: range.upperPercent,
            modelReadiness: modelReadiness
        )
    }

    private static func earlyHotStartForecast(
        observations: [Observation],
        currentPercent: Double,
        elapsedFraction: Double,
        rawPaceProjection: Double,
        historicalProjection: HistoricalProjection?,
        variance: Double,
        resetAt: Date,
        modelReadiness: CodexForecastModelReadiness
    ) -> CodexUsageForecast? {
        let minimumCoverage = 0.04
        let minimumCurrentPercent = 12.0
        let minimumVariance = 8.0

        guard observations.count >= 3,
              elapsedFraction >= minimumCoverage,
              currentPercent >= minimumCurrentPercent,
              variance >= minimumVariance else {
            return nil
        }

        let projectedPercentAtReset = temperedPaceProjection(
            rawProjection: rawPaceProjection,
            currentPercent: currentPercent,
            elapsedFraction: elapsedFraction,
            historicalProjection: historicalProjection,
            isVolatile: false
        )

        guard tone(for: projectedPercentAtReset) != .safe else {
            return nil
        }

        let confidence = CodexForecastConfidence.volatile
        let range = forecastRange(
            projection: projectedPercentAtReset,
            currentPercent: currentPercent,
            confidence: confidence
        )

        return CodexUsageForecast(
            message: "Projected \(Int(projectedPercentAtReset.rounded()))% by reset",
            tone: tone(for: projectedPercentAtReset),
            confidence: confidence,
            currentPercent: currentPercent,
            projectedPercentAtReset: projectedPercentAtReset,
            paceVariancePercent: variance,
            sampleCount: observations.count,
            resetAt: resetAt,
            detail: forecastDetail(
                variance: variance,
                sampleCount: observations.count,
                confidence: confidence
            ),
            likelyLowerPercent: range.lowerPercent,
            likelyUpperPercent: range.upperPercent,
            modelReadiness: modelReadiness
        )
    }

    static func modelReadiness(
        from samples: [CodexUsageHistorySample],
        series: CodexUsageHistorySeries
    ) -> CodexForecastModelReadiness {
        modelReadiness(observations: resolvedObservations(from: samples, series: series), series: series)
    }

    static func modelReadiness(
        observations: [Observation],
        series: CodexUsageHistorySeries
    ) -> CodexForecastModelReadiness {
        let dates = observations.map(\.date)
        let historyDays: Int
        if let first = dates.min(), let last = dates.max() {
            historyDays = max(0, Int((last.timeIntervalSince(first) / 86_400).rounded(.down)))
        } else {
            historyDays = 0
        }

        var cycleCount = 0
        var cycleReset: Date?
        for resetAt in observations.compactMap(\.resetsAt).sorted() {
            if let cycleReset, resetTimesMatch(resetAt, cycleReset) { continue }
            cycleReset = resetAt
            cycleCount += 1
        }
        let requiredCycles = series == .weekly ? mlRequiredWeeklyCycles : mlRequiredFiveHourCycles
        return CodexForecastModelReadiness(
            historyDays: historyDays,
            sampleCount: observations.count,
            cycleCount: cycleCount,
            requiredHistoryDays: mlRequiredHistoryDays,
            requiredSamples: mlRequiredSamples,
            requiredCycles: requiredCycles
        )
    }

    static func currentCyclePoints(
        observations all: [Observation],
        series: CodexUsageHistorySeries
    ) -> [CodexUsageHistoryPoint] {
        currentCycleObservations(from: all).map { observation in
            let suffix = series == .fiveHour ? "hc" : "wc"
            return CodexUsageHistoryPoint(
                id: "\(observation.date.timeIntervalSince1970)-\(suffix)",
                date: observation.date,
                usedPercent: observation.usedPercent,
                resetsAt: observation.resetsAt,
                windowDurationMinutes: observation.windowDurationMinutes
            )
        }
    }

    static func resolvedObservations(
        from samples: [CodexUsageHistorySample],
        series: CodexUsageHistorySeries
    ) -> [Observation] {
        if series == .fiveHour { diagnostics.recordFiveHourPreparation() }
        return samples.compactMap { sample -> Observation? in
            let window = switch series {
            case .fiveHour:
                sample.fiveHour
            case .weekly:
                sample.weekly
            }

            guard let window else { return nil }
            return Observation(
                date: sample.capturedAt,
                usedPercent: window.usedPercent,
                resetsAt: window.resetsAt,
                windowDurationMinutes: window.windowDurationMinutes,
                planType: CodexPlanMark.normalized(sample.planType)
            )
        }
        .sorted { $0.date < $1.date }
    }

    /// The readings made under the plan of the newest one: a percentage of another plan's allowance
    /// says nothing about this one. Readings without a plan were stored before plans were, so they
    /// count as the plan of the next reading that names one.
    private static func currentPlanObservations(in observations: [Observation]) -> [Observation] {
        guard let currentPlan = observations.last(where: { $0.planType != nil })?.planType else {
            return observations
        }
        var plan = currentPlan
        var kept: [Observation] = []
        for observation in observations.reversed() {
            plan = observation.planType ?? plan
            if plan == currentPlan { kept.append(observation) }
        }
        return kept.reversed()
    }

    /// The part of the sorted `observations` that `now` has reached.
    static func reached(_ observations: [Observation], at now: Date) -> [Observation] {
        Array(observations.prefix { $0.date <= now })
    }

    static func currentCycleObservations(from observations: [Observation]) -> [Observation] {
        guard let latestReset = observations.last(where: { $0.resetsAt != nil })?.resetsAt else {
            return []
        }
        return observations.filter { resetTimesMatch($0.resetsAt, latestReset) }
    }

    private static func forecastDetail(
        variance: Double,
        sampleCount: Int,
        confidence: CodexForecastConfidence,
        mlProjection: MachineLearnedProjection? = nil
    ) -> String {
        if let mlProjection {
            return "Range from \(mlProjection.cycleCount) earlier cycles · \(mlProjection.trainingSampleCount) samples"
        }

        if confidence == .patternMatched {
            return "Pattern matched · \(sampleCount) samples"
        }

        let roundedVariance = Int(variance.rounded())
        let paceText: String
        if roundedVariance > 0 {
            paceText = "\(roundedVariance)% over pace"
        } else if roundedVariance < 0 {
            paceText = "\(-roundedVariance)% under pace"
        } else {
            paceText = "On pace"
        }
        if confidence == .volatile {
            return "Volatile · \(paceText.lowercased()) · \(sampleCount) samples"
        }
        return "\(paceText) · \(sampleCount) samples"
    }

    private static func learningDetail(
        sampleCount: Int,
        elapsedFraction: Double,
        cycleDuration: TimeInterval
    ) -> String {
        let minimumSamples = 3
        let minimumCoverage = 0.12
        let missingSamples = max(0, minimumSamples - sampleCount)
        let missingCoverageSeconds = max(0, minimumCoverage - elapsedFraction) * cycleDuration

        let coverageText: String? = missingCoverageSeconds > 0
            ? "\(compactDuration(seconds: missingCoverageSeconds)) more cycle data"
            : nil

        let samplesText: String? = missingSamples > 0
            ? "\(missingSamples) more \(missingSamples == 1 ? "sample" : "samples")"
            : nil

        let missing = [samplesText, coverageText].compactMap { $0 }
        guard missing.isEmpty == false else { return "Waiting for a few more samples" }
        return "Need \(missing.joined(separator: " and "))"
    }

    /// The readings of each earlier cycle that has the same length as the current one. As in the
    /// current cycle, reset times that differ only by the tolerated skew belong to one cycle;
    /// otherwise one week would count several times or lose its end.
    private static func priorCycles(
        in observations: [Observation],
        excludingResetAt currentResetAt: Date,
        durationMinutes: Int
    ) -> [[Observation]] {
        let prior = observations.filter { observation in
            observation.resetsAt != nil
                && resetTimesMatch(observation.resetsAt, currentResetAt) == false
                && observation.windowDurationMinutes == durationMinutes
        }
        .sorted { ($0.resetsAt ?? .distantPast, $0.date) < ($1.resetsAt ?? .distantPast, $1.date) }

        var cycles: [[Observation]] = []
        for observation in prior {
            if let cycleReset = cycles.last?.first?.resetsAt, resetTimesMatch(observation.resetsAt, cycleReset) {
                cycles[cycles.count - 1].append(observation)
            } else {
                cycles.append([observation])
            }
        }
        return cycles
    }

    /// A cycle that was last seen early says nothing about its end, unless it was already full.
    /// `share` is the last part of the cycle in which a reading has to lie.
    private static func wasSeen(_ cycle: [Observation], inLast share: Double, of cycleDuration: TimeInterval) -> Bool {
        cycle.contains { observation in
            guard let resetAt = observation.resetsAt else { return false }
            return observation.usedPercent >= 100
                || resetAt.timeIntervalSince(observation.date) <= cycleDuration * share
        }
    }

    private static func historicalProjection(from cycles: [[Observation]]) -> HistoricalProjection? {
        let priorCyclePeaks = cycles.compactMap { $0.lazy.map(\.usedPercent).max() }

        guard priorCyclePeaks.count >= 2 else {
            return nil
        }

        return HistoricalProjection(
            projectedPercent: median(priorCyclePeaks),
            cycleCount: priorCyclePeaks.count
        )
    }

    private static func temperedPaceProjection(
        rawProjection: Double,
        currentPercent: Double,
        elapsedFraction: Double,
        historicalProjection: HistoricalProjection?,
        isVolatile: Bool
    ) -> Double {
        var projection = rawProjection

        if let historicalProjection,
           historicalProjection.projectedPercent < rawProjection {
            let historicalFloor = max(currentPercent, historicalProjection.projectedPercent.clamped(to: 0 ... 100))
            let paceWeight = (elapsedFraction * 1.4).clamped(to: 0.35 ... 0.75)
            projection = (rawProjection * paceWeight) + (historicalFloor * (1 - paceWeight))
        } else if isVolatile {
            projection = currentPercent + ((rawProjection - currentPercent) * 0.85)
        }

        return max(currentPercent, projection)
    }

    private static func patternAdjustedProjection(
        paceProjection: Double,
        patternProjection: Double?,
        currentPercent: Double
    ) -> Double {
        guard let patternProjection,
              patternProjection > paceProjection else {
            return max(currentPercent, paceProjection)
        }

        let weightedPatternProjection = paceProjection + ((patternProjection - paceProjection) * 0.75)
        return max(currentPercent, weightedPatternProjection)
    }

    private static func forecastRange(
        projection: Double,
        currentPercent: Double,
        confidence: CodexForecastConfidence,
        modelMargin: Double? = nil
    ) -> ForecastRange {
        let confidenceMargin = switch confidence {
        case .machineLearned:
            7.0
        case .patternMatched:
            9.0
        case .volatile:
            18.0
        case .stable:
            8.0
        case .estimatedFromHistory:
            12.0
        case .tooEarly, .learning:
            0.0
        }
        let margin = modelMargin ?? confidenceMargin

        return ForecastRange(
            lowerPercent: max(currentPercent, projection - margin),
            upperPercent: max(currentPercent, projection + margin)
        )
    }

    /// `upperLimit` is the highest end that the pace or the matching pattern supports: a linear model
    /// does not know that almost nothing can be added shortly before the reset.
    private static func machineLearnedProjection(
        finishedCycles: [[Observation]],
        series: CodexUsageHistorySeries,
        cycleDuration: TimeInterval,
        currentPercent: Double,
        elapsedFraction: Double,
        rawPaceProjection: Double,
        upperLimit: Double,
        modelReadiness: CodexForecastModelReadiness
    ) -> MachineLearnedProjection? {
        guard series == .weekly, modelReadiness.isReady else { return nil }

        var trainingRows: [[Double]] = []
        var trainingTargets: [Double] = []
        var highestTargetPercent = 0.0
        var cycleCount = 0

        for cycleObservations in finishedCycles {
            guard let resetAt = cycleObservations.first?.resetsAt, cycleObservations.count >= 3 else { continue }
            let targetPercent = cycleObservations
                .map { $0.usedPercent.clamped(to: 0 ... 100) }
                .max() ?? 0
            guard targetPercent > 0 else { continue }

            let cycleStart = resetAt.addingTimeInterval(-cycleDuration)
            highestTargetPercent = max(highestTargetPercent, targetPercent)
            cycleCount += 1

            for observation in cycleObservations {
                let elapsed = (observation.date.timeIntervalSince(cycleStart) / cycleDuration).clamped(to: 0 ... 1)
                guard elapsed >= 0.06, elapsed <= 0.96 else { continue }
                let used = observation.usedPercent.clamped(to: 0 ... 100)
                let naiveProjection = max(used, used / max(elapsed, 0.05)).clamped(to: 0 ... 140)
                trainingRows.append(regressionFeatures(
                    currentPercent: used,
                    elapsedFraction: elapsed,
                    rawPaceProjection: naiveProjection
                ))
                trainingTargets.append(targetPercent / 100)
            }
        }

        guard cycleCount >= mlRequiredWeeklyCycles,
              trainingRows.count >= mlRequiredSamples,
              let weights = ridgeRegressionWeights(rows: trainingRows, targets: trainingTargets) else {
            return nil
        }

        let features = regressionFeatures(
            currentPercent: currentPercent,
            elapsedFraction: elapsedFraction,
            rawPaceProjection: rawPaceProjection.clamped(to: 0 ... 140)
        )
        let predicted = dot(weights, features) * 100
        // A week above everything the model has seen, or above its own prediction, is outside its training.
        guard currentPercent <= highestTargetPercent, predicted >= currentPercent else { return nil }
        let residuals = zip(trainingRows, trainingTargets).map { row, target in
            (dot(weights, row) - target) * 100
        }
        let rmse = sqrt(residuals.map { $0 * $0 }.reduce(0, +) / Double(max(residuals.count, 1)))
        guard rmse.isFinite, rmse <= 18 else { return nil }

        return MachineLearnedProjection(
            projectedPercent: min(predicted, upperLimit, 120),
            margin: max(6, min(18, rmse * 1.4)),
            trainingSampleCount: trainingRows.count,
            cycleCount: cycleCount
        )
    }

    private static func regressionFeatures(
        currentPercent: Double,
        elapsedFraction: Double,
        rawPaceProjection: Double
    ) -> [Double] {
        [
            1,
            currentPercent.clamped(to: 0 ... 100) / 100,
            elapsedFraction.clamped(to: 0 ... 1),
            rawPaceProjection.clamped(to: 0 ... 140) / 100
        ]
    }

    private static func ridgeRegressionWeights(rows: [[Double]], targets: [Double]) -> [Double]? {
        guard let featureCount = rows.first?.count,
              rows.allSatisfy({ $0.count == featureCount }),
              rows.count == targets.count else {
            return nil
        }

        let lambda = 0.08
        var matrix = Array(
            repeating: Array(repeating: 0.0, count: featureCount),
            count: featureCount
        )
        var vector = Array(repeating: 0.0, count: featureCount)

        for (row, target) in zip(rows, targets) {
            for i in 0..<featureCount {
                vector[i] += row[i] * target
                for j in 0..<featureCount {
                    matrix[i][j] += row[i] * row[j]
                }
            }
        }

        for index in 0..<featureCount {
            matrix[index][index] += lambda
        }

        return solveLinearSystem(matrix: matrix, vector: vector)
    }

    private static func solveLinearSystem(matrix: [[Double]], vector: [Double]) -> [Double]? {
        let count = vector.count
        guard matrix.count == count,
              matrix.allSatisfy({ $0.count == count }) else {
            return nil
        }

        var augmented = matrix.enumerated().map { index, row in
            row + [vector[index]]
        }

        for pivotIndex in 0..<count {
            var bestRow = pivotIndex
            for rowIndex in pivotIndex..<count where abs(augmented[rowIndex][pivotIndex]) > abs(augmented[bestRow][pivotIndex]) {
                bestRow = rowIndex
            }
            guard abs(augmented[bestRow][pivotIndex]) > 0.000_001 else { return nil }
            if bestRow != pivotIndex {
                augmented.swapAt(bestRow, pivotIndex)
            }

            let pivot = augmented[pivotIndex][pivotIndex]
            for columnIndex in pivotIndex...count {
                augmented[pivotIndex][columnIndex] /= pivot
            }

            for rowIndex in 0..<count where rowIndex != pivotIndex {
                let factor = augmented[rowIndex][pivotIndex]
                guard factor != 0 else { continue }
                for columnIndex in pivotIndex...count {
                    augmented[rowIndex][columnIndex] -= factor * augmented[pivotIndex][columnIndex]
                }
            }
        }

        return augmented.map { $0[count] }
    }

    private static func dot(_ lhs: [Double], _ rhs: [Double]) -> Double {
        zip(lhs, rhs).map(*).reduce(0, +)
    }

    /// The present reading plus what earlier weeks still added from the same distance to their
    /// reset, so earlier weeks count for less and less as the reset comes near.
    private static func matchingPatternProjection(
        finishedCycles: [[Observation]],
        series: CodexUsageHistorySeries,
        timeLeft: TimeInterval,
        currentPercent: Double
    ) -> PatternProjection? {
        guard series == .weekly else { return nil }

        let remainingRises = finishedCycles.compactMap { cycle -> Double? in
            guard let resetAt = cycle.first?.resetsAt else { return nil }
            let sameMoment = resetAt.addingTimeInterval(-timeLeft)
            guard let closest = cycle.min(by: {
                      abs($0.date.timeIntervalSince(sameMoment)) < abs($1.date.timeIntervalSince(sameMoment))
                  }),
                  abs(closest.date.timeIntervalSince(sameMoment)) <= 2 * 60 * 60,
                  let peak = cycle.lazy.map(\.usedPercent).max() else {
                return nil
            }
            return peak - closest.usedPercent
        }

        guard remainingRises.count >= 2 else { return nil }

        return PatternProjection(
            projectedPercent: min(100, currentPercent + median(remainingRises))
        )
    }

    private static func resetTimesMatch(_ lhs: Date?, _ rhs: Date) -> Bool {
        guard let lhs else { return false }
        return abs(lhs.timeIntervalSince(rhs)) <= resetSkewTolerance
    }

    private static func isVolatile(
        observations: [Observation],
        cycleStart: Date,
        cycleDuration: TimeInterval
    ) -> Bool {
        guard let latest = observations.last else { return false }

        // Only the last day counts: the first hours give no usable pace, and a pace that settled
        // since the start of the week is not a swing.
        let projections = observations.compactMap { observation -> Double? in
            let elapsedFraction = observation.date.timeIntervalSince(cycleStart) / cycleDuration
            guard elapsedFraction >= 0.12,
                  latest.date.timeIntervalSince(observation.date) <= 24 * 60 * 60 else {
                return nil
            }
            return observation.usedPercent.clamped(to: 0 ... 100) / min(elapsedFraction, 1)
        }

        guard projections.count >= 4,
              let minProjection = projections.min(),
              let maxProjection = projections.max() else {
            return false
        }

        return (maxProjection - minProjection) >= 18
    }

    private static func tone(for projectedPercentAtReset: Double) -> CodexUsageForecast.Tone {
        if projectedPercentAtReset > 100 {
            return .danger
        }
        if projectedPercentAtReset >= 85 {
            return .caution
        }
        return .safe
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let midpoint = sorted.count / 2

        if sorted.count.isMultiple(of: 2) {
            return (sorted[midpoint - 1] + sorted[midpoint]) / 2
        }
        return sorted[midpoint]
    }

    private static func compactDuration(seconds: TimeInterval) -> String {
        let roundedMinutes = max(1, Int((seconds / 60).rounded(.up)))
        if roundedMinutes >= 60 {
            let roundedHours = Int((Double(roundedMinutes) / 60).rounded(.up))
            return "\(roundedHours)h"
        }
        return "\(roundedMinutes)m"
    }

    private static func fiveHourPressure(
        from window: CodexQuotaWindow?,
        now: Date
    ) -> CodexUsageInsightRow {
        guard let window else {
            return CodexUsageInsightRow(
                title: "5-hour pressure",
                message: "Building history",
                detail: nil,
                tone: .caution,
                evidence: .noCurrentCycle
            )
        }

        let usedPercent = window.clampedUsedPercent
        guard let resetAt = window.resetsAt else {
            return CodexUsageInsightRow(
                title: "5-hour pressure",
                message: CodexQuotaPercentFormatter.labeledText(usedPercent: usedPercent, direction: .used),
                detail: CodexFormatting.relativeResetText(now: now, resetAt: nil),
                tone: .caution,
                evidence: .noCurrentCycle
            )
        }

        let secondsToReset = Int(resetAt.timeIntervalSince(now).rounded())
        let tone: CodexUsageInsightTone

        if secondsToReset <= 0 {
            tone = .caution
        } else if usedPercent >= 100
            || (usedPercent >= 90 && secondsToReset > 30 * 60)
            || (usedPercent >= 80 && secondsToReset > 120 * 60) {
            tone = .danger
        } else if (usedPercent >= 70 && secondsToReset > 30 * 60) || (usedPercent >= 50 && secondsToReset > 120 * 60) {
            tone = .caution
        } else {
            tone = .safe
        }

        return CodexUsageInsightRow(
            title: "5-hour pressure",
            message: CodexQuotaPercentFormatter.labeledText(usedPercent: usedPercent, direction: .used),
            detail: CodexFormatting.relativeResetText(now: now, resetAt: resetAt),
            tone: tone,
            evidence: secondsToReset <= 0 ? .noCurrentCycle : .currentCycle
        )
    }

    private static func recentPeaks(
        from samples: [CodexUsageHistorySample],
        now: Date
    ) -> CodexUsageInsightRow {
        let fiveHourCutoff = now.addingTimeInterval(-(24 * 60 * 60))
        let weeklyCutoff = now.addingTimeInterval(-(7 * 24 * 60 * 60))

        let fiveHourPeak = samples.lazy
            .filter { $0.capturedAt >= fiveHourCutoff }
            .compactMap(\.fiveHour?.usedPercent)
            .max()

        let weeklyPeak = samples.lazy
            .filter { $0.capturedAt >= weeklyCutoff }
            .compactMap(\.weekly?.usedPercent)
            .max()

        guard let fiveHourPeak, let weeklyPeak else {
            return CodexUsageInsightRow(
                title: "Recent peaks",
                message: "Building history",
                detail: nil,
                tone: .caution
            )
        }

        let maxPeak = max(fiveHourPeak, weeklyPeak)
        let tone: CodexUsageInsightTone
        if maxPeak >= 90 {
            tone = .danger
        } else if maxPeak >= 70 {
            tone = .caution
        } else {
            tone = .safe
        }

        return CodexUsageInsightRow(
            title: "Recent peaks",
            message: "5H \(Int(fiveHourPeak.rounded()))% · W \(Int(weeklyPeak.rounded()))%",
            detail: "Last 24h / 7d",
            tone: tone
        )
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Shared date domain

/// The interval a chart and its statistics cover. Every plotted position comes from a real date
/// inside this domain, so two series line up on matching dates and a long unobserved stretch
/// stays visibly empty.
struct CodexHistoryDateDomain: Equatable {
    enum Bucket: Equatable {
        /// Points are calendar-day buckets; they are plotted at mid-day.
        case day
        /// Points are plotted at their own instant.
        case instant
    }

    struct Tick: Equatable {
        let date: Date
        let fraction: Double
        let label: String
    }

    let start: Date
    let end: Date
    let bucket: Bucket

    var duration: TimeInterval { max(end.timeIntervalSince(start), 1) }

    /// Position of a point's date from 0 (start) to 1 (end).
    func fraction(for date: Date) -> Double {
        let plotted = bucket == .day ? date.addingTimeInterval(43_200) : date
        return min(max(plotted.timeIntervalSince(start) / duration, 0), 1)
    }

    /// Width of one calendar day as a share of the domain.
    var dayFraction: Double { min(86_400 / duration, 1) }

    /// Date ticks, newest first kept so the latest day is always labelled, thinned to `maxCount`.
    func ticks(maxCount: Int, calendar: Calendar, locale: Locale = .autoupdatingCurrent) -> [Tick] {
        guard maxCount > 0 else { return [] }
        var days: [Date] = []
        switch bucket {
        case .day:
            var day = calendar.startOfDay(for: start)
            while day < end {
                days.append(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        case .instant:
            var day = calendar.startOfDay(for: start)
            if day < start, let next = calendar.date(byAdding: .day, value: 1, to: day) { day = next }
            while day <= end {
                days.append(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        guard days.isEmpty == false else { return [] }

        var step = 1
        while (days.count - 1) / step + 1 > maxCount { step += 1 }
        let picked = stride(from: days.count - 1, through: 0, by: -step).map { days[$0] }.reversed()

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(duration <= 8 * 86_400 ? "EEE" : "d MMM")
        return picked.map { day in
            Tick(date: day, fraction: fraction(for: day), label: formatter.string(from: day))
        }
    }
}

// MARK: - Per-mode results

enum CodexHistoryViewMode: Equatable, Hashable {
    case dailyPeaks
    case cycle
    case monthly
}

struct CodexHistoryChart: Equatable {
    let domain: CodexHistoryDateDomain
    let fiveHourPoints: [CodexUsageHistoryPoint]
    let weeklyPoints: [CodexUsageHistoryPoint]
    let latestFiveHour: CodexUsageHistoryPoint?
    let latestWeekly: CodexUsageHistoryPoint?

    var weeklyPeak: Double? { weeklyPoints.lazy.map(\.usedPercent).max() }
    var fiveHourPeak: Double? { fiveHourPoints.lazy.map(\.usedPercent).max() }
    var isEmpty: Bool { fiveHourPoints.isEmpty && weeklyPoints.isEmpty }
}

struct CodexHistoryViewModel: Equatable {
    let mode: CodexHistoryViewMode
    let chart: CodexHistoryChart
    let weeklyForecast: CodexUsageForecast
    let monthly: CodexMonthlyUsageHistory?
    let sampleCount: Int

    func availability(failure: String?) -> CodexHistoryAvailability {
        CodexHistoryAvailability.resolve(sampleCount: sampleCount, forecast: weeklyForecast, failure: failure)
    }
}

/// Prepares sorted observations once per history change and derives only the selected mode.
/// Not thread-safe: own one per view and call it from the main actor.
final class CodexHistoryViewCache {
    struct Inputs {
        var samples: [CodexUsageHistorySample]
        var accountScope: String?
        var mode: CodexHistoryViewMode
        var showFiveHour: Bool
        /// The active account's current weekly reset, when known.
        var expectedResetAt: Date?
        /// Whether a check supplied `expectedResetAt`. Nil then means that its reading names no reset.
        var hasCurrentReading: Bool
        var now: Date
        var calendar: Calendar

        init(
            samples: [CodexUsageHistorySample],
            accountScope: String? = nil,
            mode: CodexHistoryViewMode,
            showFiveHour: Bool,
            expectedResetAt: Date? = nil,
            hasCurrentReading: Bool = false,
            now: Date = Date(),
            calendar: Calendar = .autoupdatingCurrent
        ) {
            self.samples = samples
            self.accountScope = accountScope
            self.mode = mode
            self.showFiveHour = showFiveHour
            self.expectedResetAt = expectedResetAt
            self.hasCurrentReading = hasCurrentReading
            self.now = now
            self.calendar = calendar
        }
    }

    private struct PreparedKey: Hashable {
        let accountScope: String?
        let calendarIdentifier: Calendar.Identifier
        let timeZoneIdentifier: String
    }

    private struct ResultKey: Hashable {
        let prepared: PreparedKey
        let mode: CodexHistoryViewMode
        let showFiveHour: Bool
        let expectedResetAt: Date?
        let hasCurrentReading: Bool
        let day: Date
        let cycleEnded: Bool
        /// The newest readings that `now` has reached. The store keeps readings from a few minutes ahead,
        /// and one of them becomes the latest without a change of the samples.
        let latestWeekly: Date?
        let latestFiveHour: Date?
    }

    private(set) var preparationCount = 0
    private(set) var derivationCount = 0

    private var preparedKey: PreparedKey?
    private var preparedSamples: [CodexUsageHistorySample] = []
    private var prepared: CodexUsageHistoryAnalytics.PreparedHistory?
    private var resultKey: ResultKey?
    private var result: CodexHistoryViewModel?

    func view(_ inputs: Inputs) -> CodexHistoryViewModel {
        let samples = inputs.samples
        let newPreparedKey = PreparedKey(
            accountScope: inputs.accountScope,
            calendarIdentifier: inputs.calendar.identifier,
            timeZoneIdentifier: inputs.calendar.timeZone.identifier
        )
        // An unchanged array shares its storage, which compares at once. Readings are compared one by one
        // only for another array, such as after a reload.
        if newPreparedKey != preparedKey || samples != preparedSamples || prepared == nil {
            let fresh = CodexUsageHistoryAnalytics.prepare(samples: samples)
            preparationCount += 1
            prepared = fresh
            preparedKey = newPreparedKey
            preparedSamples = samples
            resultKey = nil
            result = nil
        } else {
            // Equal readings can come in another array. The next comparison is then with this one.
            preparedSamples = samples
        }
        guard let prepared else {
            preconditionFailure("prepared history is set above")
        }

        let now = inputs.now
        let latestReset = prepared.weekly.last { $0.date <= now && $0.resetsAt != nil }?.resetsAt
        let newResultKey = ResultKey(
            prepared: newPreparedKey,
            mode: inputs.mode,
            showFiveHour: inputs.showFiveHour,
            expectedResetAt: inputs.expectedResetAt,
            hasCurrentReading: inputs.hasCurrentReading,
            day: inputs.calendar.startOfDay(for: now),
            cycleEnded: latestReset.map { $0 <= now } ?? false,
            latestWeekly: prepared.weekly.last { $0.date <= now }?.date,
            latestFiveHour: prepared.fiveHour.last { $0.date <= now }?.date
        )
        if let result, newResultKey == resultKey { return result }

        let derived = Self.derive(prepared: prepared, inputs: inputs, sampleCount: samples.count)
        derivationCount += 1
        resultKey = newResultKey
        result = derived
        return derived
    }

    private static func derive(
        prepared: CodexUsageHistoryAnalytics.PreparedHistory,
        inputs: Inputs,
        sampleCount: Int
    ) -> CodexHistoryViewModel {
        let calendar = inputs.calendar
        let now = inputs.now
        let forecast = CodexUsageHistoryAnalytics.forecast(
            observations: prepared.weekly,
            series: .weekly,
            expectedResetAt: inputs.expectedResetAt,
            // Before the first check the newest stored reading is the current one.
            currentResetIsMissing: inputs.expectedResetAt == nil
                && (inputs.hasCurrentReading || prepared.newestReadingNamesWeeklyReset(at: now) == false),
            now: now
        )
        let domain = CodexUsageHistoryAnalytics.trailingDomain(now: now, calendar: calendar)

        switch inputs.mode {
        case .dailyPeaks:
            let chart = CodexHistoryChart(
                domain: domain,
                fiveHourPoints: inputs.showFiveHour
                    ? CodexUsageHistoryAnalytics.points(observations: prepared.fiveHour, series: .fiveHour, now: now, calendar: calendar)
                    : [],
                weeklyPoints: CodexUsageHistoryAnalytics.points(observations: prepared.weekly, series: .weekly, now: now, calendar: calendar),
                latestFiveHour: inputs.showFiveHour
                    ? CodexUsageHistoryAnalytics.latestPoint(observations: prepared.fiveHour, in: domain, now: now)
                    : nil,
                latestWeekly: CodexUsageHistoryAnalytics.latestPoint(observations: prepared.weekly, in: domain, now: now)
            )
            return CodexHistoryViewModel(mode: .dailyPeaks, chart: chart, weeklyForecast: forecast, monthly: nil, sampleCount: sampleCount)
        case .monthly:
            let chart = CodexHistoryChart(
                domain: domain,
                fiveHourPoints: [],
                weeklyPoints: CodexUsageHistoryAnalytics.points(observations: prepared.weekly, series: .weekly, now: now, calendar: calendar),
                latestFiveHour: nil,
                latestWeekly: CodexUsageHistoryAnalytics.latestPoint(observations: prepared.weekly, in: domain, now: now)
            )
            return CodexHistoryViewModel(
                mode: .monthly,
                chart: chart,
                weeklyForecast: forecast,
                monthly: CodexUsageHistoryAnalytics.monthlyHistory(observations: prepared.weekly, now: now, calendar: calendar),
                sampleCount: sampleCount
            )
        case .cycle:
            let chart = cycleChart(prepared: prepared, forecast: forecast, inputs: inputs)
            return CodexHistoryViewModel(mode: .cycle, chart: chart, weeklyForecast: forecast, monthly: nil, sampleCount: sampleCount)
        }
    }

    /// The active weekly cycle on its real dates, with 5-hour peaks per day on the same axis.
    /// A cycle that has ended, or that is not the expected one, plots nothing.
    private static func cycleChart(
        prepared: CodexUsageHistoryAnalytics.PreparedHistory,
        forecast: CodexUsageForecast,
        inputs: Inputs
    ) -> CodexHistoryChart {
        let now = inputs.now
        let calendar = inputs.calendar
        let reachedWeekly = CodexUsageHistoryAnalytics.reached(prepared.weekly, at: now)
        let cycle = CodexUsageHistoryAnalytics.currentCycleObservations(from: reachedWeekly)
        guard forecast.evidence == .currentCycle,
              let latest = cycle.last,
              let resetAt = latest.resetsAt else {
            let fallback = CodexHistoryDateDomain(
                start: now.addingTimeInterval(-7 * 86_400),
                end: now,
                bucket: .instant
            )
            return CodexHistoryChart(
                domain: fallback,
                fiveHourPoints: [],
                weeklyPoints: [],
                latestFiveHour: nil,
                latestWeekly: nil
            )
        }

        let start: Date
        if let minutes = latest.windowDurationMinutes, minutes > 0 {
            start = resetAt.addingTimeInterval(-TimeInterval(minutes * 60))
        } else {
            start = cycle.first?.date ?? latest.date
        }
        let domain = CodexHistoryDateDomain(start: start, end: max(resetAt, start.addingTimeInterval(1)), bucket: .instant)
        let weekly = CodexUsageHistoryAnalytics.currentCyclePoints(observations: reachedWeekly, series: .weekly)
        var fiveHour: [CodexUsageHistoryPoint] = []
        if inputs.showFiveHour {
            let inCycle = prepared.fiveHour.filter { $0.date >= domain.start && $0.date <= min(now, domain.end) }
            let byDay = Dictionary(grouping: inCycle) { calendar.startOfDay(for: $0.date) }
            fiveHour = byDay.keys.sorted().compactMap { day -> CodexUsageHistoryPoint? in
                guard let peak = byDay[day]?.max(by: { $0.usedPercent < $1.usedPercent }) else { return nil }
                return CodexUsageHistoryPoint(
                    id: "\(day.timeIntervalSince1970)-hc",
                    date: peak.date,
                    usedPercent: peak.usedPercent,
                    resetsAt: peak.resetsAt,
                    windowDurationMinutes: peak.windowDurationMinutes
                )
            }
        }
        return CodexHistoryChart(
            domain: domain,
            fiveHourPoints: fiveHour,
            weeklyPoints: weekly,
            latestFiveHour: inputs.showFiveHour
                ? CodexUsageHistoryAnalytics.latestPoint(observations: prepared.fiveHour, in: domain, now: now)
                : nil,
            latestWeekly: CodexUsageHistoryAnalytics.latestPoint(observations: cycle, in: domain, now: now)
        )
    }
}
