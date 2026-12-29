#if os(macOS)
import Foundation
import CodexMeterCore

/// One allowance line of the popup: amount first, then where the period resets.
struct PopupAllowanceRow: Equatable, Identifiable {
    enum Period: String, Equatable {
        case fiveHour
        case weekly
        /// A valid reading that is neither 5-hour nor weekly. Never shown as either.
        case unknown
    }

    let period: Period
    let title: String
    /// "13% used" / "87% left", from the shared percent formatter.
    let amountText: String
    /// 0...1 fill in the displayed direction.
    let fraction: Double
    let accessibilityAmount: String
    /// "Today 3:00 PM · in 2 h", or the shared unavailable / passed wording.
    let resetText: String
    let resetStatus: CodexResetStatus
    /// Nothing is left of this period, and its reset has not passed yet.
    let isExhausted: Bool

    var id: String { period.rawValue }
}

struct PopupAllowanceSummary: Equatable {
    let rows: [PopupAllowanceRow]
    /// Earliest reset that is still in the future, across every row.
    let nextReset: Date?
    let credits: CodexCredits?

    /// "Next reset" is only worth its own line when more than one row resets.
    var nextResetLabel: String? { nextReset == nil || rows.count < 2 ? nil : "Next reset" }

    var isEmpty: Bool { rows.isEmpty && credits == nil }

    /// `upcomingText` replaces the popup's "Today 3:00 PM · in 2 h" for a surface that is redrawn less often.
    static func make(
        snapshot: CodexSnapshot,
        direction: CodexQuotaDisplayDirection,
        now: Date,
        timeZone: TimeZone = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent,
        upcomingText: ((Date) -> String)? = nil
    ) -> PopupAllowanceSummary {
        func row(
            _ period: PopupAllowanceRow.Period, _ title: String, _ window: CodexQuotaWindow
        ) -> PopupAllowanceRow {
            Self.row(period, title, window, direction, now, timeZone, locale, upcomingText)
        }
        let limit = snapshot.codexLimit
        let periods = limit?.resolvedPeriods
        var rows: [PopupAllowanceRow] = []
        if let window = periods?.fiveHour {
            rows.append(row(.fiveHour, "5-hour", window))
        }
        if let window = periods?.weekly {
            rows.append(row(.weekly, "Weekly", window))
        }
        if let window = periods?.unknown {
            let title = window.otherPeriodName ?? "Allowance"
            rows.append(row(.unknown, title, window))
        }
        let nextReset = rows.compactMap { row -> Date? in
            if case .upcoming(let date) = row.resetStatus { return date }
            return nil
        }.min()
        return PopupAllowanceSummary(
            rows: rows,
            nextReset: nextReset,
            credits: CodexQuotaPresentationRules.visibleCredits(limit?.credits)
        )
    }

    private static func row(
        _ period: PopupAllowanceRow.Period,
        _ title: String,
        _ window: CodexQuotaWindow,
        _ direction: CodexQuotaDisplayDirection,
        _ now: Date,
        _ timeZone: TimeZone,
        _ locale: Locale,
        _ upcomingText: ((Date) -> String)?
    ) -> PopupAllowanceRow {
        let status = CodexResetStatus(resetAt: window.resetsAt, now: now)
        let resetText: String
        switch status {
        case .upcoming(let date):
            resetText = upcomingText?(date)
                ?? "\(CodexTimeText.dayAndClock(date, now: now, timeZone: timeZone, locale: locale)) · \(CodexTimeText.relativeDuration(from: now, to: date))"
        case .unavailable, .passed:
            resetText = CodexTimeText.resetLine(status, now: now, timeZone: timeZone, locale: locale)
        }
        return PopupAllowanceRow(
            period: period,
            title: title,
            amountText: CodexQuotaPercentFormatter.labeledText(usedPercent: window.usedPercent, direction: direction),
            fraction: CodexQuotaPercentFormatter.fraction(usedPercent: window.usedPercent, direction: direction) ?? 0,
            accessibilityAmount: CodexQuotaPercentFormatter.accessibilityText(usedPercent: window.usedPercent, direction: direction),
            resetText: resetText,
            resetStatus: status,
            isExhausted: window.usedPercent >= 100 && status.isPassed == false
        )
    }
}
#endif
