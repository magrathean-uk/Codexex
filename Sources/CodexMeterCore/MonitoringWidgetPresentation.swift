import Foundation

/// Where a widget tap should land. Parsed by the app's `onOpenURL`, built by the widgets.
public enum MonitoringWidgetLink: String, Sendable, Equatable, CaseIterable {
    case subscription
    case api
    case connectSubscription = "connect-subscription"
    case connectAPI = "connect-api"

    public static let scheme = "codexex"

    public var url: URL { URL(string: "\(Self.scheme)://\(rawValue)")! }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, let host = url.host, let link = Self(rawValue: host) else { return nil }
        self = link
    }

    public var isConnectionRecovery: Bool { self == .connectSubscription || self == .connectAPI }
}

/// One reported allowance period as a widget shows it. Built only from reported periods, so a
/// single-period snapshot has one row and never an empty second track.
public struct MonitoringQuotaRow: Equatable, Sendable, Identifiable {
    public var id: CodexQuotaPeriod { period }
    public let period: CodexQuotaPeriod
    public let name: String
    /// "5h" / "Wk" for slots too narrow for the name.
    public var shortName: String { period == .fiveHour ? "5h" : "Wk" }
    public let usedPercent: Double
    public let leftText: String
    public let resetStatus: CodexResetStatus
    /// "Resets 3:40 PM", "Resets Tomorrow 9:00 AM", "Reset passed" or "Reset unknown".
    public let resetShortText: String
    /// Day + clock + relative, e.g. "Resets Today 3:40 PM · in 2 h 05 m".
    public let resetLongText: String

    public var leftFraction: Double { CodexQuotaPercentFormatter.fraction(usedPercent: usedPercent, direction: .left) ?? 0 }
    public var isExhausted: Bool { usedPercent >= 100 }
}

public struct MonitoringQuotaPresentation: Equatable, Sendable {
    /// Five-hour first, then weekly; only reported periods.
    public let rows: [MonitoringQuotaRow]
    public let limiting: MonitoringQuotaRow?
    public let checkedText: String
    public let observedAt: Date?
    public let isStale: Bool
    public let isPreview: Bool
    public let isDiscreet: Bool
    public let level: CodexDiscreetLevel

    public var hasValue: Bool { !rows.isEmpty }

    /// "Sample" or "Stale": what qualifies the reading, for layouts without a footer.
    public var readingMark: String? {
        if isPreview { return "Sample" }
        return isStale && observedAt != nil ? "Stale" : nil
    }

    /// What the circular widget writes, or nil when it shows only a symbol: without a reading and in discreet mode.
    public var circular: MonitoringCircularReading? {
        guard !isDiscreet, let limiting else { return nil }
        return .init(periodText: limiting.shortName, leftText: limiting.leftText,
                     leftFraction: limiting.leftFraction, mark: readingMark)
    }
}

/// The mark stands beside the period and never replaces it: "20%" alone does not say which allowance it is.
public struct MonitoringCircularReading: Equatable, Sendable {
    public let periodText: String
    public let leftText: String
    public let leftFraction: Double
    public let mark: String?
}

public struct MonitoringAPIPresentation: Equatable, Sendable {
    public let amountText: String?
    public let unit: String
    public let checkedText: String
    public let observedAt: Date?
    public let isStale: Bool
    public let isPreview: Bool
    public let isDiscreet: Bool

    public var hasValue: Bool { amountText != nil }
    /// A hidden balance is never "zero": a fresh, hidden balance reads "Balance hidden".
    public var discreetTitle: String { (hasValue && !isStale) ? "Balance hidden" : CodexDiscreetLevel.checkNeeded.title }
    public var discreetDetail: String { (hasValue && !isStale) ? "Open Codexex for detail" : CodexDiscreetLevel.checkNeeded.detail }
}

extension MonitoringWidgetSnapshot {
    public func quotaPresentation(
        now: Date,
        timeZone: TimeZone = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> MonitoringQuotaPresentation {
        func row(_ period: CodexQuotaPeriod, name: String, used: Double?, left: Int?, resetAt: Date?) -> MonitoringQuotaRow? {
            // Legacy snapshots carry only the rounded remainder.
            let usedPercent = used ?? left.map { Double(100 - $0) }
            guard let usedPercent else { return nil }
            let status = CodexResetStatus(resetAt: resetAt, now: now)
            let short: String
            switch status {
            case .unavailable: short = "Reset unknown"
            case .passed: short = "Reset passed"
            case .upcoming(let date): short = "Resets \(Self.resetClock(date, now: now, timeZone: timeZone, locale: locale))"
            }
            return MonitoringQuotaRow(
                period: period, name: name, usedPercent: usedPercent,
                leftText: CodexQuotaPercentFormatter.text(usedPercent: usedPercent, direction: .left),
                resetStatus: status, resetShortText: short,
                resetLongText: status == .unavailable
                    ? "Reset unknown"
                    : CodexTimeText.resetLine(status, now: now, timeZone: timeZone, locale: locale)
            )
        }
        let rows = [
            row(.fiveHour, name: "5-hour", used: fiveHourUsedPercent, left: fiveHourPercentLeft, resetAt: fiveHourResetAt),
            row(.weekly, name: "Weekly", used: weeklyUsedPercent, left: weeklyPercentLeft, resetAt: weeklyResetAt)
        ].compactMap { $0 }
        let stale = quotaIsStale(at: now)
        return MonitoringQuotaPresentation(
            rows: rows,
            limiting: Self.limiting(rows),
            checkedText: CodexTimeText.checkedText(quotaUpdatedAt, now: now, timeZone: timeZone, locale: locale),
            observedAt: quotaUpdatedAt,
            isStale: stale,
            isPreview: isPreview,
            isDiscreet: isDiscreet,
            level: .level(usedPercents: rows.map(\.usedPercent), isStale: stale || rows.isEmpty)
        )
    }

    public func apiPresentation(
        now: Date,
        timeZone: TimeZone = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> MonitoringAPIPresentation {
        MonitoringAPIPresentation(
            amountText: apiRemainingUSD.map(OpenAIAPIFormatting.compactBalance),
            unit: "USD",
            checkedText: CodexTimeText.checkedText(apiUpdatedAt, now: now, timeZone: timeZone, locale: locale),
            observedAt: apiUpdatedAt,
            isStale: apiIsStale(at: now),
            isPreview: isPreview,
            isDiscreet: isDiscreet
        )
    }

    /// The period most likely to stop work first: a period whose reset has not passed beats one whose
    /// reading predates its reset, then the higher used share wins; a tie keeps the shorter period.
    static func limiting(_ rows: [MonitoringQuotaRow]) -> MonitoringQuotaRow? {
        rows.enumerated().max { lhs, rhs in
            let l = (lhs.element.resetStatus.isPassed ? 0 : 1, lhs.element.usedPercent, -lhs.offset)
            let r = (rhs.element.resetStatus.isPassed ? 0 : 1, rhs.element.usedPercent, -rhs.offset)
            return l < r
        }?.element
    }

    /// Clock for today's reset; day and clock otherwise.
    static func resetClock(_ date: Date, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        CodexTimeText.calendar(timeZone: timeZone).isDate(date, inSameDayAs: now)
            ? CodexTimeText.clock(date, timeZone: timeZone, locale: locale)
            : CodexTimeText.dayAndClock(date, now: now, timeZone: timeZone, locale: locale)
    }

    /// The link a quota widget opens: recovery when nothing is connected, otherwise the dashboard.
    public var quotaLink: MonitoringWidgetLink { quotaUpdatedAt == nil ? .connectSubscription : .subscription }
    public var apiLink: MonitoringWidgetLink { apiUpdatedAt == nil || apiRemainingUSD == nil ? .connectAPI : .api }
}

/// Timeline entry dates. Entries only re-render cached data; they never change the observation time.
public enum MonitoringWidgetTimeline {
    public static let rerenderStep: TimeInterval = 15 * 60
    public static let rerenderCount = 12

    /// When to ask for the next timeline: at the last regular entry, because only the app brings new data.
    /// Not at the end of the entries, since the last one can be a weekly reset days away.
    public static func reloadDate(now: Date) -> Date {
        now.addingTimeInterval(rerenderStep * Double(rerenderCount))
    }

    public static func entryDates(for value: MonitoringWidgetSnapshot, now: Date) -> [Date] {
        var dates: Set<Date> = [now]
        var cursor = now
        while let next = value.nextQuotaDeadline(after: cursor) {
            dates.insert(next)
            cursor = next
        }
        if let api = value.apiUpdatedAt {
            let deadline = api.addingTimeInterval(value.effectiveAgeLimit)
            if deadline > now { dates.insert(deadline) }
        }
        // A reading from slightly ahead of the clock is shown as old only until the clock has caught up.
        for observedAt in [value.quotaUpdatedAt, value.apiUpdatedAt] {
            if let date = CodexQuotaFreshness(observedAt: observedAt).becomesPlausible(after: now) { dates.insert(date) }
        }
        for step in 1...rerenderCount { dates.insert(now.addingTimeInterval(rerenderStep * Double(step))) }
        return dates.sorted()
    }
}
