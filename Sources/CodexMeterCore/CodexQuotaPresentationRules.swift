import Foundation

public enum CodexQuotaPresentationRules {
    public static func visibleCredits(_ credits: CodexCredits?) -> CodexCredits? {
        guard let credits else { return nil }

        let text = credits.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty == false else { return nil }
        guard text.caseInsensitiveCompare("None") != .orderedSame else { return nil }

        return credits
    }
}
