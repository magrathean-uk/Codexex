import Foundation

public enum CodexQuotaDisplayDirection: String, Sendable, Codable, Equatable, CaseIterable {
    case used
    case left

    public var label: String {
        switch self {
        case .used: "used"
        case .left: "left"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .used: "used"
        case .left: "remaining"
        }
    }

    public init(showsUsedQuota: Bool?) {
        self = (showsUsedQuota ?? false) ? .used : .left
    }

    public var showsUsedQuota: Bool { self == .used }
}

/// One formatter for every meter. Both directions derive from the original unrounded
/// used-percent reading; neither is ever computed from a rounded integer.
public enum CodexQuotaPercentFormatter {
    /// Unrounded value in the requested direction, 0...100. `nil` means unknown.
    public static func value(usedPercent: Double?, direction: CodexQuotaDisplayDirection) -> Double? {
        guard let usedPercent, usedPercent.isFinite else { return nil }
        let used = min(max(usedPercent, 0), 100)
        return direction == .used ? used : min(max(100 - used, 0), 100)
    }

    /// 0...1 fill in the requested direction.
    public static func fraction(usedPercent: Double?, direction: CodexQuotaDisplayDirection) -> Double? {
        value(usedPercent: usedPercent, direction: direction).map { $0 / 100 }
    }

    /// Whole-number percentage. Positive values below 1 stay 0 here; use `text` for display.
    public static func wholePercent(usedPercent: Double?, direction: CodexQuotaDisplayDirection) -> Int? {
        value(usedPercent: usedPercent, direction: direction).map { Int($0.rounded(.toNearestOrAwayFromZero)) }
    }

    /// Display text. A positive remainder below 1% is "<1%", and a value that is not
    /// exactly 100 never rounds up to "100%" (">99%"). Unknown is "Unknown".
    public static func text(usedPercent: Double?, direction: CodexQuotaDisplayDirection) -> String {
        guard let value = value(usedPercent: usedPercent, direction: direction) else { return unknownText }
        let rounded = Int(value.rounded(.toNearestOrAwayFromZero))
        if rounded == 0, value > 0 { return "<1%" }
        if rounded == 100, value < 100 { return ">99%" }
        return "\(rounded)%"
    }

    public static let unknownText = "Unknown"

    /// "12% used" / "<1% left" / "Unknown".
    public static func labeledText(usedPercent: Double?, direction: CodexQuotaDisplayDirection) -> String {
        guard value(usedPercent: usedPercent, direction: direction) != nil else { return unknownText }
        return "\(text(usedPercent: usedPercent, direction: direction)) \(direction.label)"
    }

    public static func accessibilityText(usedPercent: Double?, direction: CodexQuotaDisplayDirection) -> String {
        guard value(usedPercent: usedPercent, direction: direction) != nil else { return unknownText }
        return "\(accessibilityAmount(usedPercent: usedPercent, direction: direction)) \(direction.accessibilityLabel)"
    }

    /// `text` in words, for speech that already names the direction or the series.
    public static func accessibilityAmount(usedPercent: Double?, direction: CodexQuotaDisplayDirection) -> String {
        guard let value = value(usedPercent: usedPercent, direction: direction) else { return unknownText }
        let rounded = Int(value.rounded(.toNearestOrAwayFromZero))
        if rounded == 0, value > 0 { return "less than 1 percent" }
        if rounded == 100, value < 100 { return "more than 99 percent" }
        return "\(rounded) percent"
    }

    /// A projection can exceed 100%, so unlike a reading it keeps its number ("115%"). Anything
    /// within 0...100 reads exactly as `text` does.
    public static func projectionText(usedPercent: Double?) -> String {
        guard let usedPercent, usedPercent.isFinite else { return unknownText }
        if usedPercent > 100 { return "\(Int(usedPercent.rounded(.toNearestOrAwayFromZero)))%" }
        return text(usedPercent: usedPercent, direction: .used)
    }

    /// Projected use at reset. Always carries a "projected" label so it cannot be read as the latest reading.
    public static func projectedText(projectedUsedPercent: Double?) -> String {
        guard let projectedUsedPercent, projectedUsedPercent.isFinite else { return "Projected unknown" }
        return "\(projectionText(usedPercent: projectedUsedPercent)) projected"
    }
}
