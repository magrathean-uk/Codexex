import Foundation

/// Everything a Live Activity presentation needs, derived once so the Lock Screen, expanded,
/// compact and minimal views agree. In discreet mode no row, text or accessibility string carries a figure.
public struct CodexLiveActivityDisplay: Equatable, Sendable {
    public enum Treatment: Equatable, Sendable {
        case live
        /// The reading is old or the last refresh failed.
        case stale
        /// A reset has passed since the reading, so the reading predates a refill.
        case passed
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: CodexQuotaPeriod { period }
        public let period: CodexQuotaPeriod
        public let name: String
        /// "5h" / "Wk" for slots too narrow for the name.
        public let shortName: String
        /// "68%" or "<1%"; nil in discreet mode.
        public let amountText: String?
        /// "left" or "used".
        public let direction: String
        public let fraction: Double
        /// Used share whatever the display direction, so the needle cannot move with that setting; 0 in discreet mode.
        let usedFraction: Double
        public let resetStatus: CodexResetStatus
        public let resetText: String
        public let treatment: Treatment

        /// "68% left" or nil when discreet.
        public var amountWithDirection: String? { amountText.map { "\($0) \(direction)" } }
    }

    public let rows: [Row]
    public let limiting: Row?
    public let isDiscreet: Bool
    public let level: CodexDiscreetLevel
    public let treatment: Treatment
    /// The age cue: "Update needed", "Reset passed" or nil while live.
    public let staleCue: String?
    public let checkedText: String?
    public let showsUsedQuota: Bool

    public init(
        state: CodexLiveActivityAttributes.ContentState,
        isStale: Bool,
        now: Date,
        timeZone: TimeZone = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) {
        let direction = state.displayDirection
        let discreet = state.discreetEnabled
        func row(_ period: CodexQuotaPeriod, name: String, short: String, used: Double?, resetAt: Date?) -> Row? {
            guard let used else { return nil }
            let status = CodexResetStatus(resetAt: resetAt, now: now)
            let text: String
            switch status {
            case .unavailable: text = "Reset unknown"
            case .passed: text = "Reset passed"
            case .upcoming(let date):
                // Always the weekday and date: iOS does not redraw an activity at midnight, so "Tomorrow" would be wrong then.
                text = "Resets \(CodexTimeText.dayAndClock(date, now: .distantPast, timeZone: timeZone, locale: locale))"
            }
            return Row(
                period: period, name: name, shortName: short,
                amountText: discreet ? nil : CodexQuotaPercentFormatter.text(usedPercent: used, direction: direction),
                direction: direction.label,
                fraction: discreet ? 0 : (CodexQuotaPercentFormatter.fraction(usedPercent: used, direction: direction) ?? 0),
                usedFraction: discreet ? 0 : (CodexQuotaPercentFormatter.fraction(usedPercent: used, direction: .used) ?? 0),
                resetStatus: status, resetText: text,
                treatment: status.isPassed ? .passed : (isStale ? .stale : .live)
            )
        }
        let all = [
            row(.fiveHour, name: "5-hour", short: "5h", used: state.fiveHourUsedPercent, resetAt: state.fiveHourResetAt),
            row(.weekly, name: "Weekly", short: "Wk", used: state.weeklyUsedPercent, resetAt: state.weeklyResetAt)
        ].compactMap { $0 }
        rows = all
        // Highest used share among periods whose reset has not passed; shorter period wins a tie.
        func rank(_ r: Row, _ index: Int) -> (Int, Double, Int) {
            let used = CodexQuotaPercentFormatter.value(usedPercent: r.period == .fiveHour ? state.fiveHourUsedPercent : state.weeklyUsedPercent, direction: .used) ?? 0
            return (r.resetStatus.isPassed ? 0 : 1, used, -index)
        }
        limiting = all.enumerated().max { rank($0.element, $0.offset) < rank($1.element, $1.offset) }?.element
        isDiscreet = discreet
        let anyPassed = all.contains { $0.resetStatus.isPassed }
        treatment = isStale ? .stale : (anyPassed ? .passed : .live)
        level = .level(usedPercents: all.map { $0.period == .fiveHour ? state.fiveHourUsedPercent : state.weeklyUsedPercent },
                       isStale: isStale || anyPassed)
        switch treatment {
        case .stale: staleCue = "Update needed"
        case .passed: staleCue = "Reset passed"
        case .live: staleCue = nil
        }
        checkedText = state.lastUpdatedAt.map { "Checked \(CodexTimeText.clock($0, timeZone: timeZone, locale: locale))" }
        showsUsedQuota = state.displaysUsedQuota
    }

    /// "Update needed · Checked 14:32", or nil while live. An old reading keeps the time it was taken.
    public var staleText: String? {
        staleCue.map { cue in [cue, checkedText].compactMap { $0 }.joined(separator: " · ") }
    }

    /// Symbol for compact and minimal slots where no text fits. Needle follows the used share of
    /// the limiting period; a stale or passed reading shows a refresh glyph instead of a number-like cue.
    public var glyphName: String {
        if isDiscreet { return level.systemImage }
        if treatment != .live { return "arrow.triangle.2.circlepath" }
        switch limiting?.usedFraction ?? 0 {
        case ..<0.17: return "gauge.with.dots.needle.0percent"
        case ..<0.42: return "gauge.with.dots.needle.33percent"
        case ..<0.58: return "gauge.with.dots.needle.50percent"
        case ..<0.84: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    /// Spoken/readable summary. Discreet mode names only the state and reset times.
    public var accessibilitySummary: String {
        var parts: [String] = []
        if isDiscreet {
            parts.append(level.title)
            parts.append(contentsOf: rows.map { "\($0.name) \($0.resetText.lowercasedFirst)" })
        } else {
            for row in rows {
                parts.append("\(row.amountWithDirection ?? "") of \(row.name.lowercased()) quota. \(row.resetText)")
            }
        }
        if let staleCue { parts.append(staleCue) } else { parts.append("Up to date") }
        if let checkedText { parts.append(checkedText) }
        return parts.joined(separator: ". ")
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
