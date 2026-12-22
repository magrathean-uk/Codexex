import Foundation
import CodexMeterCore

enum CodexSummarySnooze {
    /// Names the warning and its account. The forecast text is left out, because its figures move
    /// with every check and would end the snooze.
    static func fingerprint(for summary: PopupSummaryPresentation) -> String {
        var parts = [
            "\(summary.severity.rawValue)",
            summary.kind.rawValue,
            summary.accountScope ?? ""
        ]
        if let signal = activitySignal(in: summary) { parts.append(signal) }
        return parts.joined(separator: "|")
    }

    /// The last sentence of a local activity message ("Heavy session detected."). It names the
    /// signal and carries no figures; the forecast sentence comes before it.
    private static func activitySignal(in summary: PopupSummaryPresentation) -> String? {
        guard summary.kind == .localActivity,
              let forecastEnd = summary.message.range(of: ". ", options: .backwards) else { return nil }
        return String(summary.message[forecastEnd.upperBound...])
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
