import Foundation

// Pure presentation rules for the OpenAI API connection. Kept free of UI and storage so they can be tested.

/// Whether the cached-input counter was present in the provider's usage rows.
public enum OpenAICachedInputCoverage: Equatable, Sendable {
    /// The report contained no usage rows, so there is nothing to count.
    case noUsage
    /// No row carried the counter. This is not the same as zero cached tokens.
    case notReported
    /// Only some rows carried the counter; the total is a lower bound.
    case partial(reported: Int, of: Int)
    /// Every row carried the counter (the total may legitimately be zero).
    case complete
}

public enum OpenAIAPIFormatting {
    public static func count(_ value: Int64, locale: Locale = .current) -> String {
        value.formatted(.number.grouping(.automatic).locale(locale))
    }

    /// Grouped, localised amount with the ISO currency code, e.g. "USD 1,234.50", so the unit is never ambiguous.
    /// An amount below one cent is named as such, because it would otherwise round to zero.
    public static func currency(_ value: Decimal, code: String, locale: Locale = .current) -> String {
        let style = Decimal.FormatStyle.Currency(code: code.uppercased(), locale: locale).presentation(.isoCode).grouping(.automatic)
        let cent = Decimal(sign: .plus, exponent: -2, significand: 1)
        return value > 0 && value < cent ? "Less than " + cent.formatted(style) : value.formatted(style)
    }

    /// The dollars remaining, or words when the organisation never had prepaid credits.
    public static func balance(_ balance: OpenAICreditBalance, locale: Locale = .current) -> String {
        balance.hasNoPrepaidCredits ? "No prepaid credits" : currency(balance.remainingUSD, code: "USD", locale: locale)
    }

    /// A US dollar balance for the menu bar and the widgets, e.g. "$1,234.50" or "<$0.01".
    public static func compactBalance(_ value: Decimal) -> String {
        let style = Decimal.FormatStyle.Currency(code: "USD", locale: Locale(identifier: "en_US"))
        let cent = Decimal(sign: .plus, exponent: -2, significand: 1)
        return value > 0 && value < cent ? "<" + cent.formatted(style) : value.formatted(style)
    }

    public static func cachedInputText(_ usage: OpenAIAPIUsage, locale: Locale = .current) -> String {
        switch usage.cachedInputCoverage {
        case .noUsage: return "No usage rows"
        case .notReported: return "Not reported"
        case .partial(let reported, let total):
            return "At least \(count(usage.cachedInputTokens, locale: locale)) (reported in \(reported) of \(total) rows)"
        case .complete: return count(usage.cachedInputTokens, locale: locale)
        }
    }
}

/// Explicit interval and time-zone conventions for one report. Usage and cost windows differ.
public struct OpenAIReportIntervals: Equatable, Sendable {
    public let usage: String
    public let costs: String
    /// True when the two windows start at different instants, so the UI should say they are not interchangeable.
    public let windowsDiffer: Bool

    public init(report: OpenAIAPIReport, timeZone: TimeZone = .current, locale: Locale = .current) {
        let utc = TimeZone(secondsFromGMT: 0)!
        func stamp(_ date: Date, _ zone: TimeZone) -> String {
            // Always include the time: two windows can share dates and differ only in hours.
            date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: Calendar(identifier: .gregorian), timeZone: zone, capitalizationContext: .standalone))
        }
        let startZone = Self.zoneLabel(timeZone, at: report.usageStart)
        let endZone = Self.zoneLabel(timeZone, at: report.end)
        // Across a clock change one offset would place the start an hour off.
        let start = stamp(report.usageStart, timeZone) + (startZone == endZone ? "" : " (\(startZone))")
        usage = "\(start) – \(stamp(report.end, timeZone)) (\(endZone)), rolling 24 hours"
        costs = "\(stamp(report.costStart, utc)) – \(stamp(report.end, utc)) (UTC), whole UTC days from the first day touched by the usage window"
        windowsDiffer = report.usageStart != report.costStart
    }

    public static func zoneLabel(_ zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        if seconds == 0 { return "UTC" }
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        let text = minutes % 60 == 0 ? "\(minutes / 60)" : String(format: "%d:%02d", minutes / 60, minutes % 60)
        return "UTC\(sign)\(text)"
    }
}

public struct OpenAIConnectionStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case notConnected, saved, checking, connected, retained }
    public enum Capability: Equatable, Sendable {
        case standardAccess, adminReporting, balance, balanceOff, balanceUnavailable
        public var label: String {
            switch self {
            case .standardAccess: "Standard access verified (no reports or balance)"
            case .adminReporting: "Admin usage and costs"
            case .balance: "Prepaid balance (unofficial)"
            case .balanceOff: "Balance monitoring off"
            case .balanceUnavailable: "Balance unavailable"
            }
        }
    }
    public struct Input: Equatable, Sendable {
        public var hasKey, isValidated, isRefreshing, hasReport, hasBalance, balanceMonitoringEnabled, hasError: Bool
        public var kind: OpenAIAPIKeyKind
        public var lastSuccessfulCheck: Date?
        public init(hasKey: Bool, kind: OpenAIAPIKeyKind, isValidated: Bool, isRefreshing: Bool, hasReport: Bool, hasBalance: Bool,
                    balanceMonitoringEnabled: Bool, hasError: Bool, lastSuccessfulCheck: Date?) {
            self.hasKey = hasKey; self.kind = kind; self.isValidated = isValidated; self.isRefreshing = isRefreshing
            self.hasReport = hasReport; self.hasBalance = hasBalance; self.balanceMonitoringEnabled = balanceMonitoringEnabled
            self.hasError = hasError; self.lastSuccessfulCheck = lastSuccessfulCheck
        }
    }

    public let phase: Phase
    public let capabilities: [Capability]
    public let retainedCheckedAt: Date?

    public init(_ input: Input) {
        var caps: [Capability] = []
        if input.hasKey {
            switch input.kind {
            case .regular: caps.append(.standardAccess)
            case .admin: caps.append(.adminReporting)
            case .billingSession: break
            }
            if input.hasBalance { caps.append(.balance) }
            else if input.balanceMonitoringEnabled { caps.append(.balanceUnavailable) }
            else { caps.append(.balanceOff) }
        }
        capabilities = caps
        if !input.hasKey { phase = .notConnected }
        else if input.isRefreshing { phase = .checking }
        else if input.hasError && (input.hasReport || input.hasBalance) { phase = .retained }
        else { phase = input.isValidated ? .connected : .saved }
        retainedCheckedAt = phase == .retained ? input.lastSuccessfulCheck : nil
    }

    /// Leads with what is actually available, never with a missing balance.
    public var headline: String {
        switch phase {
        case .notConnected: return "Not connected"
        case .checking: return "Checking connection…"
        case .saved: return "Saved · not verified"
        case .retained: return "Update failed · showing previous result"
        case .connected:
            if let first = capabilities.first(where: { $0 != .balanceOff && $0 != .balanceUnavailable }) { return first.label }
            return "Connected"
        }
    }

    public var shortStatus: String {
        switch phase {
        case .notConnected: "Not connected"
        case .checking: "Checking"
        case .saved: "Saved"
        case .connected: "Connected"
        case .retained: "Retained"
        }
    }
}

public enum OpenAIReplacementImpact {
    public static func name(_ kind: OpenAIAPIKeyKind) -> String {
        switch kind {
        case .regular: "Standard API key"
        case .admin: "Organization Admin key"
        case .billingSession: "Billing session"
        }
    }
    private static func provides(_ kind: OpenAIAPIKeyKind) -> String {
        switch kind {
        case .regular: "verifies Models access only (no usage or cost reports, no balance)"
        case .admin: "organization usage and cost reports"
        case .billingSession: "an unofficial prepaid balance only (no usage or cost reports)"
        }
    }
    /// Shown before saving. Nil when nothing is saved yet, so there is nothing to replace.
    public static func describe(current: OpenAIAPIKeyKind?, new: OpenAIAPIKeyKind) -> String? {
        guard let current else { return nil }
        if current == new {
            return "This replaces the saved \(name(current)). Capabilities stay the same. The saved key remains in use until the new one verifies."
        }
        return "Replacing the \(name(current)) with a \(name(new)) changes what is monitored: \(name(current)) gave \(provides(current)); \(name(new)) gives \(provides(new)). The saved connection stays in use until the new one verifies."
    }
    public static func retainedNotice(current: OpenAIAPIKeyKind) -> String {
        "The \(name(current)) saved earlier is still connected and unchanged."
    }
}

public enum OpenAIBillingSignInOutcome: Equatable, Sendable {
    case idle, waitingForSignIn, cancelled, validating, succeeded, failed(String)
    public var title: String {
        switch self {
        case .idle: "Not started"
        case .waitingForSignIn: "Waiting for sign-in"
        case .cancelled: "Sign-in cancelled"
        case .validating: "Checking billing connection…"
        case .succeeded: "Billing connection verified"
        case .failed: "Billing connection failed"
        }
    }
    public var detail: String? {
        switch self {
        case .cancelled: "Nothing was saved. Any earlier connection is unchanged."
        case .validating: "Sign-in finished. Codexex is verifying the balance with OpenAI. You can close this window; the check continues."
        case .succeeded: "The balance was read and the credential was saved to this device’s Keychain."
        case .failed(let message): message
        default: nil
        }
    }
    public var isFinished: Bool {
        switch self { case .cancelled, .succeeded, .failed: true; default: false }
    }
}
