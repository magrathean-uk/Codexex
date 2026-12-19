import Foundation
import CodexMeterCore

enum CodexQuotaNotificationKind: String, Sendable, Equatable, CaseIterable {
    case fiveHourPressure
    case fiveHourResetSoon
    case weeklyForecastRisk
}

struct CodexQuotaNotification: Identifiable, Sendable, Equatable {
    let id: String
    let kind: CodexQuotaNotificationKind
    let title: String
    let body: String
    let fingerprint: String
}

/// A notification that should be delivered at a known future time.
struct CodexQuotaScheduledNotification: Sendable, Equatable {
    let notification: CodexQuotaNotification
    let fireDate: Date
}

struct CodexQuotaNotificationPlan: Sendable, Equatable {
    let notifications: [CodexQuotaNotification]
}

struct CodexQuotaNotificationPreferences: Sendable, Equatable {
    let isEnabled: Bool
    let fiveHourPressureEnabled: Bool
    let resetReminderEnabled: Bool
    let weeklyForecastEnabled: Bool

    static let disabled = CodexQuotaNotificationPreferences(isEnabled: false)
    static let enabled = CodexQuotaNotificationPreferences(isEnabled: true)

    init(
        isEnabled: Bool,
        fiveHourPressureEnabled: Bool = true,
        resetReminderEnabled: Bool = true,
        weeklyForecastEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.fiveHourPressureEnabled = fiveHourPressureEnabled
        self.resetReminderEnabled = resetReminderEnabled
        self.weeklyForecastEnabled = weeklyForecastEnabled
    }
}

struct CodexQuotaNotificationReceipts: Sendable, Equatable {
    static let empty = CodexQuotaNotificationReceipts(deliveredFingerprints: [:])
    private static let accountKey = "account"

    let deliveredFingerprints: [CodexQuotaNotificationKind: String]
    /// Opaque account scope the fingerprints belong to; nil for receipts written before scoping.
    let accountScope: String?

    init(deliveredFingerprints: [CodexQuotaNotificationKind: String], accountScope: String? = nil) {
        self.deliveredFingerprints = deliveredFingerprints
        self.accountScope = accountScope
    }

    init(rawFingerprints: [String: String]) {
        var resolved: [CodexQuotaNotificationKind: String] = [:]
        for (rawKind, fingerprint) in rawFingerprints {
            guard let kind = CodexQuotaNotificationKind(rawValue: rawKind) else { continue }
            resolved[kind] = fingerprint
        }
        deliveredFingerprints = resolved
        accountScope = rawFingerprints[Self.accountKey]
    }

    var rawFingerprints: [String: String] {
        var raw = Dictionary(uniqueKeysWithValues: deliveredFingerprints.map { kind, fingerprint in
            (kind.rawValue, fingerprint)
        })
        if let accountScope, raw.isEmpty == false { raw[Self.accountKey] = accountScope }
        return raw
    }

    /// Receipts for another account (or unscoped ones) never suppress this account's reminders.
    func scoped(to scope: CodexAccountScope?) -> CodexQuotaNotificationReceipts {
        guard let scope else { return accountScope == nil ? self : .empty }
        guard accountScope == scope.rawValue else {
            return CodexQuotaNotificationReceipts(deliveredFingerprints: [:], accountScope: scope.rawValue)
        }
        return self
    }

    func hasDelivered(_ notification: CodexQuotaNotification) -> Bool {
        deliveredFingerprints[notification.kind] == notification.fingerprint
    }

    func recording(_ notification: CodexQuotaNotification) -> CodexQuotaNotificationReceipts {
        var updated = deliveredFingerprints
        updated[notification.kind] = notification.fingerprint
        return CodexQuotaNotificationReceipts(deliveredFingerprints: updated, accountScope: accountScope)
    }
}

enum CodexQuotaNotificationPlanner {
    private static let pressureThreshold = 90.0
    private static let resetSoonThreshold = 70.0
    private static let resetSoonSeconds: TimeInterval = 15 * 60
    static let resetSoonLeadTime: TimeInterval = resetSoonSeconds
    private static let pressureResetGuardSeconds: TimeInterval = 30 * 60
    private static let weeklyProjectionThreshold = 100.0

    static func plan(
        snapshot: CodexSnapshot?,
        insights: CodexUsageInsights?,
        preferences: CodexQuotaNotificationPreferences,
        receipts: CodexQuotaNotificationReceipts,
        now: Date
    ) -> CodexQuotaNotificationPlan {
        guard preferences.isEnabled,
              let snapshot,
              let codexLimit = snapshot.codexLimit else {
            return CodexQuotaNotificationPlan(notifications: [])
        }

        let fiveHourAvailable = snapshot.showsFiveHourLimit
        let candidates = [
            resetSoonNotification(
                limit: codexLimit,
                enabled: fiveHourAvailable && preferences.resetReminderEnabled,
                now: now
            ),
            pressureNotification(
                limit: codexLimit,
                enabled: fiveHourAvailable && preferences.fiveHourPressureEnabled,
                now: now
            ),
            weeklyForecastNotification(
                limit: codexLimit,
                insights: insights,
                enabled: preferences.weeklyForecastEnabled
            )
        ].compactMap { $0 }

        return CodexQuotaNotificationPlan(
            notifications: candidates.filter { receipts.hasDelivered($0) == false }
        )
    }

    private static func pressureNotification(
        limit: CodexLimit,
        enabled: Bool,
        now: Date
    ) -> CodexQuotaNotification? {
        guard enabled,
              let window = limit.fiveHourWindow,
              window.clampedUsedPercent >= pressureThreshold else {
            return nil
        }

        if let resetsAt = window.resetsAt,
           resetsAt.timeIntervalSince(now) <= pressureResetGuardSeconds {
            return nil
        }

        let percent = Int(window.clampedUsedPercent.rounded())
        let resetText = CodexFormatting.relativeResetText(now: now, resetAt: window.resetsAt)
        let fingerprint = fingerprint(
            kind: .fiveHourPressure,
            resetAt: window.resetsAt
        )
        return CodexQuotaNotification(
            id: fingerprint,
            kind: .fiveHourPressure,
            title: "Codex 5H near limit",
            body: "\(percent)% used, \(resetText).",
            fingerprint: fingerprint
        )
    }

    private static func resetSoonNotification(
        limit: CodexLimit,
        enabled: Bool,
        now: Date
    ) -> CodexQuotaNotification? {
        guard enabled,
              let window = limit.fiveHourWindow,
              window.clampedUsedPercent >= resetSoonThreshold,
              let resetsAt = window.resetsAt else {
            return nil
        }

        let secondsUntilReset = resetsAt.timeIntervalSince(now)
        guard secondsUntilReset >= 0,
              secondsUntilReset <= resetSoonSeconds else {
            return nil
        }

        return resetSoonNotification(window: window, resetsAt: resetsAt, describedAt: now)
    }

    /// The reset reminder for a 5-hour window that is still more than the lead
    /// time away, so a platform that can schedule ahead does not need a refresh
    /// at the moment of delivery. Windows already inside the lead time are
    /// covered by `plan`.
    static func scheduledResetSoon(
        snapshot: CodexSnapshot?,
        preferences: CodexQuotaNotificationPreferences,
        now: Date
    ) -> CodexQuotaScheduledNotification? {
        guard preferences.isEnabled,
              preferences.resetReminderEnabled,
              let snapshot,
              snapshot.showsFiveHourLimit,
              let window = snapshot.codexLimit?.fiveHourWindow,
              window.clampedUsedPercent >= resetSoonThreshold,
              let resetsAt = window.resetsAt else {
            return nil
        }

        let fireDate = resetsAt.addingTimeInterval(-resetSoonSeconds)
        guard fireDate > now else { return nil }

        return CodexQuotaScheduledNotification(
            notification: resetSoonNotification(window: window, resetsAt: resetsAt, describedAt: fireDate),
            fireDate: fireDate
        )
    }

    private static func resetSoonNotification(
        window: CodexQuotaWindow,
        resetsAt: Date,
        describedAt: Date
    ) -> CodexQuotaNotification {
        let percent = Int(window.clampedUsedPercent.rounded())
        let resetText = CodexFormatting.relativeResetText(now: describedAt, resetAt: resetsAt)
        let fingerprint = fingerprint(
            kind: .fiveHourResetSoon,
            resetAt: resetsAt
        )
        return CodexQuotaNotification(
            id: fingerprint,
            kind: .fiveHourResetSoon,
            title: "Codex 5H resets soon",
            body: "\(percent)% used, \(resetText).",
            fingerprint: fingerprint
        )
    }

    private static func weeklyForecastNotification(
        limit: CodexLimit,
        insights: CodexUsageInsights?,
        enabled: Bool
    ) -> CodexQuotaNotification? {
        guard enabled,
              let forecast = insights?.weeklyPace else {
            return nil
        }

        let projection = forecast.projectedPercentAtReset
        guard forecast.tone == .danger || (projection ?? 0) >= weeklyProjectionThreshold else {
            return nil
        }

        let resetAt = forecast.resetAt ?? limit.weeklyWindow?.resetsAt
        let fingerprint = fingerprint(
            kind: .weeklyForecastRisk,
            resetAt: resetAt
        )
        return CodexQuotaNotification(
            id: fingerprint,
            kind: .weeklyForecastRisk,
            title: "Codex weekly pace risky",
            body: weeklyRiskBody(forecast),
            fingerprint: fingerprint
        )
    }

    private static func weeklyRiskBody(_ forecast: CodexUsageForecast) -> String {
        let confidence = forecast.confidence.label
        if let lower = forecast.likelyLowerPercent,
           let upper = forecast.likelyUpperPercent {
            return "\(forecast.message) · \(confidence), likely \(Int(lower.rounded()))-\(Int(upper.rounded()))%."
        }
        return "\(forecast.message) · \(confidence)."
    }

    private static func fingerprint(
        kind: CodexQuotaNotificationKind,
        resetAt: Date?
    ) -> String {
        let resetBucket = resetAt.map { String(Int($0.timeIntervalSince1970.rounded())) } ?? "unknown"
        return "\(kind.rawValue)|\(resetBucket)"
    }
}

enum CodexNotificationAuthorizationState: Sendable, Equatable {
    case unknown
    case notDetermined
    case authorized
    case denied
}
