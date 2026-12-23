import Foundation
import CodexMeterCore

enum CodexSummarySnooze {
    /// Names the warning and its account. The forecast text is left out, because its figures move
    /// with every check and would end the snooze.
    static func fingerprint(for summary: PopupSummaryPresentation) -> String {
        [
            "\(summary.severity.rawValue)",
            summary.kind.rawValue,
            summary.accountScope ?? ""
        ].joined(separator: "|")
    }

    static func isSnoozed(
        summary: PopupSummaryPresentation,
        storedFingerprint: String?,
        expiresAt: Date?,
        now: Date = Date()
    ) -> Bool {
        guard let storedFingerprint, let expiresAt else { return false }
        guard now < expiresAt else { return false }
        return storedFingerprint == fingerprint(for: summary)
    }

    static func expiryDate(snapshot: CodexSnapshot?, now: Date = Date()) -> Date? {
        now.addingTimeInterval(24 * 60 * 60)
    }
}
