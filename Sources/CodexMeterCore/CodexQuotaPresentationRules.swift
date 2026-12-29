import Foundation

public enum CodexQuotaPresentationRules {
    /// The credits when their label says something: neither blank nor "None". This reads the
    /// reported values and leaves the number formatting to the row that shows the label.
    public static func visibleCredits(_ credits: CodexCredits?) -> CodexCredits? {
        guard let credits else { return nil }
        if credits.unlimited { return credits }
        guard let balance = credits.balance, balance.isEmpty == false else {
            return credits.hasCredits ? credits : nil
        }

        let text = balance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty == false else { return nil }
        guard text.caseInsensitiveCompare("None") != .orderedSame else { return nil }

        return credits
    }
}
