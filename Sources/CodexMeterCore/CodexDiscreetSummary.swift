import Foundation

/// A qualitative reading for external surfaces (widgets, Live Activity, notifications) when the
/// discreet preference is on. It is derived from measured readings but carries none of their numbers,
/// and a hidden figure never produces a state that reads as "zero" or "exhausted".
public enum CodexDiscreetLevel: String, Codable, Sendable, Equatable {
    case withinAllowance
    case runningLow
    case checkNeeded

    /// Used share at or beyond which any reported period counts as "running low".
    public static let runningLowUsedPercent = 80.0

    public var title: String {
        switch self {
        case .withinAllowance: "Within allowance"
        case .runningLow: "Running low"
        case .checkNeeded: "Check needed"
        }
    }

    public var detail: String {
        switch self {
        case .withinAllowance: "Open Codexex for detail"
        case .runningLow: "Open Codexex for detail"
        case .checkNeeded: "Open Codexex to check"
        }
    }

    public var systemImage: String {
        switch self {
        case .withinAllowance: "checkmark.circle"
        case .runningLow: "gauge.with.dots.needle.67percent"
        case .checkNeeded: "arrow.triangle.2.circlepath"
        }
    }

    /// An unknown or stale reading is "Check needed"; it is never classified from old figures.
    public static func level(usedPercents: [Double?], isStale: Bool) -> CodexDiscreetLevel {
        let known = usedPercents.compactMap { $0 }.filter(\.isFinite)
        if isStale || known.isEmpty { return .checkNeeded }
        return known.contains { $0 >= runningLowUsedPercent } ? .runningLow : .withinAllowance
    }
}

/// One place for the discreet external-summary preference. It is OFF by default.
public enum CodexDiscreetPreference {
    public static let defaultsKey = "codexex.discreetExternalSummary"

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    public static func set(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }

    public static let settingTitle = "Discreet external summaries"

    /// Shown beside the toggle so the visible detail is explained at opt-in.
    public static let optInExplanation =
        "Widgets, Live Activities and notifications show only a state such as “Within allowance”, “Running low” or “Check needed”, with reset times. "
        + "Balances, percentages and usage detail stay inside Codexex."

    /// Notification wording for the discreet mode, shared by Mac and iOS.
    public static func notificationTitle(for level: CodexDiscreetLevel) -> String {
        "Codexex: \(level.title)"
    }
}
