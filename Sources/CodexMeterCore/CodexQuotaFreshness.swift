import Foundation

/// Per-period reset state. A passed reset only says the reading predates the reset; it never
/// implies a refill and never touches the other period.
public enum CodexResetStatus: Sendable, Equatable {
    case unavailable
    case upcoming(Date)
    case passed(Date)

    public init(resetAt: Date?, now: Date) {
        guard let resetAt else {
            self = .unavailable
            return
        }
        self = resetAt > now ? .upcoming(resetAt) : .passed(resetAt)
    }

    public var date: Date? {
        switch self {
        case .unavailable: return nil
        case .upcoming(let date), .passed(let date): return date
        }
    }

    public var isPassed: Bool {
        if case .passed = self { return true }
        return false
    }
}

/// How old the observation is, independent of refresh failures and of reset times.
public enum CodexObservationAge: Sendable, Equatable {
    case never
    case fresh(age: TimeInterval)
    case aged(age: TimeInterval)
    /// The check is later than this device's clock allows; the clock or the reading is wrong.
    case implausiblyFuture(ahead: TimeInterval)
}

/// One shared model of observation age, refresh failure and per-period expiry.
/// Mac, iOS, widget and Live Activity presentations all derive staleness from it.
public struct CodexQuotaFreshness: Sendable, Equatable {
    public static let defaultAgeLimit: TimeInterval = 30 * 60
    public static let futureTolerance: TimeInterval = 60

    public let observedAt: Date?
    public let ageLimit: TimeInterval
    public let refreshFailed: Bool

    public init(observedAt: Date?, ageLimit: TimeInterval = defaultAgeLimit, refreshFailed: Bool = false) {
        self.observedAt = observedAt
        self.ageLimit = ageLimit
        self.refreshFailed = refreshFailed
    }

    public func observation(at now: Date) -> CodexObservationAge {
        guard let observedAt else { return .never }
        let age = now.timeIntervalSince(observedAt)
        if age < -Self.futureTolerance { return .implausiblyFuture(ahead: -age) }
        return age >= ageLimit ? .aged(age: max(0, age)) : .fresh(age: max(0, age))
    }

    public func observationIsExpired(at now: Date) -> Bool {
        switch observation(at: now) {
        case .never, .fresh: return false
        case .aged, .implausiblyFuture: return true
        }
    }

    public func anyResetPassed(_ resetDates: [Date?], at now: Date) -> Bool {
        resetDates.contains { $0.map { $0 <= now } ?? false }
    }

    /// Stale for external presentations: failure, old observation, or any reset already behind us.
    public func isStale(at now: Date, resetDates: [Date?] = []) -> Bool {
        refreshFailed || observationIsExpired(at: now) || anyResetPassed(resetDates, at: now)
    }

    /// The earliest later instant at which `isStale` can change without new data.
    public func nextDeadline(after now: Date, resetDates: [Date?] = []) -> Date? {
        var candidates = resetDates.compactMap { $0 }.filter { $0 > now }
        if let observedAt {
            let ageDeadline = observedAt.addingTimeInterval(ageLimit)
            if ageDeadline > now { candidates.append(ageDeadline) }
        }
        return candidates.min()
    }

    /// When a reading from ahead of the clock comes within the tolerance, if that is still to come.
    /// Kept apart from `nextDeadline`, whose callers treat each deadline as the end of a reading.
    public func becomesPlausible(after now: Date) -> Date? {
        guard let date = observedAt?.addingTimeInterval(-Self.futureTolerance), date > now else { return nil }
        return date
    }
}

/// Local day + clock + relative duration text. Every function takes the zone and calendar
/// explicitly so a time-zone change re-renders the same instant instead of shifting it.
public enum CodexTimeText {
    public static func calendar(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = timeZone
        return calendar
    }

    public static func clock(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// "Today", "Yesterday", "Tomorrow", otherwise weekday and date.
    public static func dayLabel(_ date: Date, now: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        let calendar = calendar(timeZone: timeZone)
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        let startOfToday = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return formatter.string(from: date)
    }

    public static func dayAndClock(_ date: Date, now: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        "\(dayLabel(date, now: now, timeZone: timeZone, locale: locale)) \(clock(date, timeZone: timeZone, locale: locale))"
    }

    /// Direction-explicit duration: "in 47 h", "in 12 min", "3 h 05 m ago". Hours are kept up to 48 h.
    public static func relativeDuration(from now: Date, to date: Date) -> String {
        let delta = Int(date.timeIntervalSince(now).rounded())
        if abs(delta) < 60 { return "now" }
        let text = magnitude(seconds: abs(delta))
        return delta > 0 ? "in \(text)" : "\(text) ago"
    }

    private static func magnitude(seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 10 {
            let remainder = minutes % 60
            return remainder == 0 ? "\(hours) h" : "\(hours) h \(String(format: "%02d", remainder)) m"
        }
        if hours < 48 { return "\(hours) h" }
        let days = hours / 24
        let remainingHours = hours % 24
        return remainingHours == 0 ? "\(days) d" : "\(days) d \(remainingHours) h"
    }

    public static let resetUnavailable = "Reset time unavailable"
    public static let resetPassed = "Reset passed · check again"

    public static func resetLine(_ status: CodexResetStatus, now: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        switch status {
        case .unavailable:
            return resetUnavailable
        case .passed:
            return resetPassed
        case .upcoming(let date):
            return "Resets \(dayAndClock(date, now: now, timeZone: timeZone, locale: locale)) · \(relativeDuration(from: now, to: date))"
        }
    }

    /// Check-age text that stays recognisable across days and clock errors.
    public static func checkedText(_ observedAt: Date?, now: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        guard let observedAt else { return "Not checked yet" }
        let when = dayAndClock(observedAt, now: now, timeZone: timeZone, locale: locale)
        if observedAt.timeIntervalSince(now) > CodexQuotaFreshness.futureTolerance {
            return "Checked \(when) · later than this device's clock"
        }
        return "Checked \(when) · \(relativeDuration(from: now, to: observedAt))"
    }
}
