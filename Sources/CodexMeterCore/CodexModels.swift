import Foundation

public struct CodexSnapshot: Sendable, Equatable, Codable {
    public let capturedAt: Date
    public let executablePath: String
    public let account: CodexAccount
    public let limits: [CodexLimit]

    public init(
        capturedAt: Date,
        executablePath: String,
        account: CodexAccount,
        limits: [CodexLimit]
    ) {
        self.capturedAt = capturedAt
        self.executablePath = executablePath
        self.account = account
        self.limits = limits.sorted {
            if $0.sortOrder != $1.sortOrder {
                return $0.sortOrder < $1.sortOrder
            }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    public var codexLimit: CodexLimit? {
        limits.first(where: { $0.bucket == .codex }) ?? limits.first
    }

    public var showsFiveHourLimit: Bool {
        codexLimit?.fiveHourWindow != nil
    }
}

public enum CodexAccountTier: String, Sendable, Codable, Equatable {
    case plus
    case pro
    case business
    case other

    public init(planType: String?) {
        self = CodexPlan.known(planType)?.tier ?? .other
    }
}

/// The form in which two spellings of one plan compare as equal, such as the server's
/// "self_serve_business_usage_based" and "SelfServeBusinessUsageBased", which earlier Mac versions stored.
public enum CodexPlanMark {
    /// Server values that earlier Mac versions stored under the name of another variant.
    private static let earlierNames = ["hc": "enterprise", "education": "edu"]

    public static func normalized(_ planType: String?) -> String? {
        let key = CodexPlan.key(planType)
        return key.isEmpty ? nil : earlierNames[key] ?? key
    }
}

/// OpenAI's own plan labels, keyed by the server value and the earlier Mac helper's variant name alike.
private enum CodexPlan {
    static let table: [String: (label: String, tier: CodexAccountTier)] = [
        "free": ("Free", .other),
        "go": ("Go", .other),
        "plus": ("Plus", .plus),
        "prolite": ("Pro 100", .pro),
        "pro": ("Pro 200", .pro),
        "promax": ("Pro 500", .pro),
        "team": ("Business", .business),
        "selfservebusinessusagebased": ("Business", .business),
        "selfservebusinessprolite": ("Business Premium", .business),
        "business": ("Enterprise", .business),
        "enterprise": ("Enterprise", .business),
        "ent26": ("Enterprise", .business),
        "hc": ("Enterprise", .business),
        "enterprisecbpusagebased": ("Enterprise", .business),
        "enterprisecbpautomation": ("Enterprise (Automation)", .business),
        "hcconsumption": ("Enterprise", .business),
        "law": ("Enterprise", .business),
        "finserv": ("Enterprise", .business),
        "edu": ("Edu", .business),
        "education": ("Edu", .business),
        "eduplus": ("Edu Plus", .business),
        "edupro": ("Edu Pro", .business),
        "sci": ("Academic Researchers", .business),
        "sciplus": ("Academic Researchers Plus", .business)
    ]

    static func key(_ planType: String?) -> String {
        (planType ?? "").lowercased().filter { $0 != "_" && $0 != "-" && !$0.isWhitespace }
    }

    static func known(_ planType: String?) -> (label: String, tier: CodexAccountTier)? {
        table[key(planType)]
    }

    static func label(_ planType: String?) -> String? {
        if let plan = known(planType) { return plan.label }
        guard let planType, ["", "unknown"].contains(key(planType)) == false else { return nil }
        let words = planType
            .replacingOccurrences(
                of: #"(?<=\p{Ll})(?=\p{Lu})|(?<=\p{Lu})(?=\p{Lu}\p{Ll})"#,
                with: " ",
                options: .regularExpression
            )
            .split { $0 == "_" || $0 == "-" || $0.isWhitespace }
            .joined(separator: " ")
            .lowercased()
        let text = words.prefix(1).uppercased() + words.dropFirst()
        return String(text.prefix(40)).trimmingCharacters(in: .whitespaces)
    }
}

public struct CodexAccount: Sendable, Equatable, Codable {
    public let authType: String
    public let email: String?
    public let planType: String?
    /// SHA-256 of the provider's account identifier, which names a workspace and not a person.
    /// The identifier itself is never kept. Nil when the sign-in carries none.
    public let workspaceHash: String?

    public init(authType: String, email: String?, planType: String?, workspaceHash: String? = nil) {
        self.authType = authType
        self.email = email
        self.planType = planType
        self.workspaceHash = workspaceHash
    }

    public var tier: CodexAccountTier {
        CodexAccountTier(planType: planType)
    }

    public var displayPlan: String? {
        CodexPlan.label(planType)
    }
}

public struct CodexCredits: Sendable, Equatable, Codable {
    public let hasCredits: Bool
    public let unlimited: Bool
    public let balance: String?

    public init(hasCredits: Bool, unlimited: Bool, balance: String?) {
        self.hasCredits = hasCredits
        self.unlimited = unlimited
        self.balance = balance
    }

    /// The balance as a number. Nil unless the whole text is one plain number: `Decimal(string:)`
    /// alone would read "1,234.50" as 1.
    public var balanceAmount: Decimal? {
        guard let text = balance?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.range(
                of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$"#,
                options: .regularExpression
              ) != nil,
              let amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              amount.isNaN == false else { return nil }
        return amount
    }

    public var displayText: String { displayText(locale: .current) }

    /// Grouped, localised number; negative balances keep their sign.
    public func displayText(locale: Locale) -> String {
        if unlimited {
            return "Unlimited"
        }
        if let balance, balance.isEmpty == false {
            if let amount = balanceAmount {
                let formatter = NumberFormatter()
                formatter.locale = locale
                formatter.numberStyle = .decimal
                formatter.usesGroupingSeparator = true
                formatter.minimumFractionDigits = 2
                formatter.maximumFractionDigits = 2
                formatter.roundingMode = .halfUp
                return formatter.string(from: NSDecimalNumber(decimal: amount)) ?? balance
            }
            return balance
        }
        if hasCredits {
            return "Unavailable"
        }
        return "None"
    }

    /// Display text with its unit, so a bare number is never read as dollars.
    public func unitText(locale: Locale = .current) -> String {
        let text = displayText(locale: locale)
        if unlimited { return "Unlimited credit" }
        guard balanceAmount != nil else { return text }
        return isNegativeBalance ? "\(text) credits (negative)" : "\(text) credits"
    }

    public var isNegativeBalance: Bool {
        balance?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("-") == true
    }
}

public enum CodexLimitBucket: String, Sendable, Codable, CaseIterable {
    case codex
    case other

    public static func infer(limitId: String, limitName: String?) -> CodexLimitBucket {
        let haystack = "\(limitId) \(limitName ?? "")".lowercased()
        if haystack.contains("codex") {
            return .codex
        }
        return .other
    }

    public var sortOrder: Int {
        switch self {
        case .codex: 0
        case .other: 1
        }
    }
}

public enum CodexUntaggedQuotaWindowFallback: String, Codable, Sendable {
    case positional
    case disabled
}

/// Why the provider refuses further use although a window may still show allowance.
public enum CodexUsageBlock: String, Codable, Sendable, Equatable {
    case rateLimit
    case workspaceCredits
    case workspaceLimit
    case spendLimit
    case other

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .other
    }

    public var message: String {
        switch self {
        case .rateLimit: "You have reached your usage limit."
        case .workspaceCredits: "Your workspace has no credits left."
        case .workspaceLimit: "You have reached the usage limit set in your workspace."
        case .spendLimit: "The spending limit for this account has been reached."
        case .other: "OpenAI does not allow further use at the moment."
        }
    }
}

public struct CodexLimit: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let rawLimitName: String?
    public let bucket: CodexLimitBucket
    public let primary: CodexQuotaWindow?
    public let secondary: CodexQuotaWindow?
    public let credits: CodexCredits?
    public let untaggedWindowFallback: CodexUntaggedQuotaWindowFallback?
    /// Nil when the provider reports no block.
    public let usageBlock: CodexUsageBlock?

    public init(
        id: String,
        rawLimitName: String?,
        bucket: CodexLimitBucket,
        primary: CodexQuotaWindow?,
        secondary: CodexQuotaWindow?,
        credits: CodexCredits? = nil,
        untaggedWindowFallback: CodexUntaggedQuotaWindowFallback? = nil,
        usageBlock: CodexUsageBlock? = nil
    ) {
        self.id = id
        self.rawLimitName = rawLimitName
        self.bucket = bucket
        self.primary = primary
        self.secondary = secondary
        self.credits = credits
        self.untaggedWindowFallback = untaggedWindowFallback
        self.usageBlock = usageBlock
    }

    public var displayName: String {
        if let rawLimitName, rawLimitName.isEmpty == false {
            return rawLimitName
        }

        switch bucket {
        case .codex:
            return "Codex"
        case .other:
            return id
        }
    }

    public var sortOrder: Int {
        bucket.sortOrder
    }

    /// The single period-resolution policy shared by every consumer.
    public var resolvedPeriods: CodexResolvedQuotaPeriods {
        let candidates: [(slot: CodexQuotaPeriod, window: CodexQuotaWindow)] = [
            primary.map { (.fiveHour, $0) },
            secondary.map { (.weekly, $0) }
        ].compactMap { $0 }

        var fiveHour: CodexQuotaWindow?
        var weekly: CodexQuotaWindow?
        var unsupported: CodexQuotaWindow?
        var untagged: [(slot: CodexQuotaPeriod, window: CodexQuotaWindow)] = []
        var hasTaggedWindow = false

        for candidate in candidates {
            switch candidate.window.windowDurationMinutes {
            case CodexQuotaPeriod.fiveHour.durationMinutes:
                hasTaggedWindow = true
                if fiveHour == nil { fiveHour = candidate.window }
            case CodexQuotaPeriod.weekly.durationMinutes:
                hasTaggedWindow = true
                if weekly == nil { weekly = candidate.window }
            case .some:
                // Tagged with an unsupported length: never a substitute for a supported period.
                hasTaggedWindow = true
                if unsupported == nil { unsupported = candidate.window }
            case nil:
                untagged.append(candidate)
            }
        }

        var unknown: CodexQuotaWindow?
        if untagged.isEmpty == false {
            // An untagged window beside a tagged one, or beside a rejected tagged partner,
            // has no reliable evidence. Positional evidence needs two untagged slots
            // or an explicit positional policy.
            let positional: Bool
            if hasTaggedWindow || untaggedWindowFallback == .disabled {
                positional = false
            } else if untaggedWindowFallback == .positional {
                positional = true
            } else {
                positional = untagged.count == 2
            }
            if positional {
                for candidate in untagged {
                    switch candidate.slot {
                    case .fiveHour: if fiveHour == nil { fiveHour = candidate.window }
                    case .weekly: if weekly == nil { weekly = candidate.window }
                    case .unknown: break
                    }
                }
            } else {
                unknown = untagged[0].window
            }
        }
        return CodexResolvedQuotaPeriods(fiveHour: fiveHour, weekly: weekly, unknown: unknown ?? unsupported)
    }

    public var fiveHourWindow: CodexQuotaWindow? { resolvedPeriods.fiveHour }
    public var weeklyWindow: CodexQuotaWindow? { resolvedPeriods.weekly }
    /// A valid reading that is neither a five-hour nor a weekly window. `otherPeriodName` names it
    /// when the provider reported one; otherwise its period could not be established.
    public var unknownPeriodWindow: CodexQuotaWindow? { resolvedPeriods.unknown }
}

public enum CodexQuotaPeriod: String, Sendable, Codable, Equatable {
    case fiveHour
    case weekly
    case unknown

    public var durationMinutes: Int? {
        switch self {
        case .fiveHour: 300
        case .weekly: 10_080
        case .unknown: nil
        }
    }
}

public struct CodexResolvedQuotaPeriods: Sendable, Equatable {
    public let fiveHour: CodexQuotaWindow?
    public let weekly: CodexQuotaWindow?
    public let unknown: CodexQuotaWindow?

    public init(fiveHour: CodexQuotaWindow?, weekly: CodexQuotaWindow?, unknown: CodexQuotaWindow?) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.unknown = unknown
    }

    /// No reading appears twice. There is one unknown place: when both windows have an unsupported
    /// length, only the first is listed.
    public var entries: [(period: CodexQuotaPeriod, window: CodexQuotaWindow)] {
        [
            fiveHour.map { (CodexQuotaPeriod.fiveHour, $0) },
            weekly.map { (CodexQuotaPeriod.weekly, $0) },
            unknown.map { (CodexQuotaPeriod.unknown, $0) }
        ].compactMap { $0 }
    }

    public var isEmpty: Bool { entries.isEmpty }
}

public struct CodexQuotaWindow: Sendable, Equatable, Codable {
    public let usedPercent: Double
    public let windowDurationMinutes: Int?
    public let resetsAt: Date?

    public init(
        usedPercent: Double,
        windowDurationMinutes: Int?,
        resetsAt: Date?
    ) {
        self.usedPercent = usedPercent
        self.windowDurationMinutes = windowDurationMinutes
        self.resetsAt = resetsAt
    }

    public var clampedUsedPercent: Double {
        usedPercent.clamped(to: 0 ... 100)
    }

    public var remainingPercent: Double {
        (100 - clampedUsedPercent).clamped(to: 0 ... 100)
    }

    public var usedPercentText: String {
        CodexQuotaPercentFormatter.text(usedPercent: usedPercent, direction: .used)
    }

    public var remainingPercentText: String {
        CodexQuotaPercentFormatter.text(usedPercent: usedPercent, direction: .left)
    }

    public func displayPercent(_ direction: CodexQuotaDisplayDirection) -> Double {
        CodexQuotaPercentFormatter.value(usedPercent: usedPercent, direction: direction) ?? 0
    }

    public func percentText(_ direction: CodexQuotaDisplayDirection) -> String {
        CodexQuotaPercentFormatter.text(usedPercent: usedPercent, direction: direction)
    }

    public var windowText: String {
        CodexFormatting.windowDuration(minutes: windowDurationMinutes)
    }

    /// The name of a period that is neither five hours nor a week; nil when its length is not known.
    /// OpenAI's own client also calls 30 days, give or take 5%, a month. The Go plan has such a limit.
    public var otherPeriodName: String? {
        guard let minutes = windowDurationMinutes, minutes > 0 else { return nil }
        return (41_040 ... 45_360).contains(minutes) ? "Monthly" : windowText
    }
}

extension Double {
    fileprivate func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
