import Foundation
import CodexMeterCore

enum CodexQuotaNotificationKind: String, Sendable, Equatable, CaseIterable {
    case fiveHourPressure
    case fiveHourResetSoon
    case weeklyForecastRisk

    /// Holds the person's own choice for this notice, under one name on every platform. No value means on.
    var enabledKey: String { "codexex.quotaNotification.\(rawValue).enabled" }
}

struct CodexQuotaNotification: Identifiable, Sendable, Equatable {
    let id: String
    let kind: CodexQuotaNotificationKind
    let title: String
    let body: String
    let fingerprint: String
    /// From this moment the notice is no longer true, so it must not be handed over. Nil when no reset is known.
    var expiresAt: Date?

    /// Asked again after each wait, because the moment can pass between planning a notice and handing it over.
    func isTimely(at now: Date) -> Bool {
        expiresAt.map { $0 > now } ?? true
    }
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
    /// Discreet external summaries: bodies carry a qualitative state, never a figure. The caller reads
    /// the preference from its own store for each plan, so a change applies to the next one.
    let discreet: Bool

    static let disabled = CodexQuotaNotificationPreferences(isEnabled: false, discreet: false)
    static let enabled = CodexQuotaNotificationPreferences(isEnabled: true, discreet: false)

    init(
        isEnabled: Bool,
        fiveHourPressureEnabled: Bool = true,
        resetReminderEnabled: Bool = true,
        weeklyForecastEnabled: Bool = true,
        discreet: Bool
    ) {
        self.discreet = discreet
        self.isEnabled = isEnabled
        self.fiveHourPressureEnabled = fiveHourPressureEnabled
        self.resetReminderEnabled = resetReminderEnabled
        self.weeklyForecastEnabled = weeklyForecastEnabled
    }

    func isOn(_ kind: CodexQuotaNotificationKind) -> Bool {
        guard isEnabled else { return false }
        return switch kind {
        case .fiveHourPressure: fiveHourPressureEnabled
        case .fiveHourResetSoon: resetReminderEnabled
        case .weeklyForecastRisk: weeklyForecastEnabled
        }
    }

    /// Notifications are on; `defaults` holds which kinds the person kept.
    init(choicesIn defaults: UserDefaults, discreet: Bool) {
        func isOn(_ kind: CodexQuotaNotificationKind) -> Bool {
            defaults.object(forKey: kind.enabledKey) as? Bool ?? true
        }
        self.init(
            isEnabled: true,
            fiveHourPressureEnabled: isOn(.fiveHourPressure),
            resetReminderEnabled: isOn(.fiveHourResetSoon),
            weeklyForecastEnabled: isOn(.weeklyForecastRisk),
            discreet: discreet
        )
    }
}

struct CodexQuotaNotificationReceipts: Sendable, Equatable {
    static let empty = CodexQuotaNotificationReceipts(deliveredFingerprints: [:])
    private static let accountKey = "account"
    private static let unconfirmedResetReminderKey = "unconfirmedResetReminder"

    let deliveredFingerprints: [CodexQuotaNotificationKind: String]
    /// Opaque account scope the fingerprints belong to; nil for receipts written before scoping.
    let accountScope: String?
    /// The reset reminder was written down before the system answered. If the app quits in between, only the
    /// system knows whether it has the reminder.
    let isResetReminderUnconfirmed: Bool

    init(
        deliveredFingerprints: [CodexQuotaNotificationKind: String],
        accountScope: String? = nil,
        isResetReminderUnconfirmed: Bool = false
    ) {
        self.deliveredFingerprints = deliveredFingerprints
        self.accountScope = accountScope
        self.isResetReminderUnconfirmed = isResetReminderUnconfirmed && deliveredFingerprints[.fiveHourResetSoon] != nil
    }

    init(rawFingerprints: [String: String]) {
        var resolved: [CodexQuotaNotificationKind: String] = [:]
        for (rawKind, fingerprint) in rawFingerprints {
            guard let kind = CodexQuotaNotificationKind(rawValue: rawKind) else { continue }
            resolved[kind] = fingerprint
        }
        self.init(
            deliveredFingerprints: resolved,
            accountScope: rawFingerprints[Self.accountKey],
            isResetReminderUnconfirmed: rawFingerprints[Self.unconfirmedResetReminderKey] != nil
        )
    }

    var rawFingerprints: [String: String] {
        var raw = Dictionary(uniqueKeysWithValues: deliveredFingerprints.map { kind, fingerprint in
            (kind.rawValue, fingerprint)
        })
        // Kept without fingerprints too: a later reading without a scope still belongs to this account.
        if let accountScope { raw[Self.accountKey] = accountScope }
        if isResetReminderUnconfirmed { raw[Self.unconfirmedResetReminderKey] = "true" }
        return raw
    }

    /// Receipts for another account (or unscoped ones) never suppress this account's reminders. Those that an
    /// earlier version marked with the email address alone pass to the first workspace seen with that address.
    func scoped(to scope: CodexAccountScope?) -> CodexQuotaNotificationReceipts {
        guard let scope else { return accountScope == nil ? self : .empty }
        return CodexQuotaNotificationReceipts(
            deliveredFingerprints: belongsToOtherAccount(than: scope) || accountScope == nil ? [:] : deliveredFingerprints,
            accountScope: scope.rawValue,
            isResetReminderUnconfirmed: isResetReminderUnconfirmed
        )
    }

    /// Receipts written for a different account than `scope` describe reminders that no longer apply.
    func belongsToOtherAccount(than scope: CodexAccountScope?) -> Bool {
        guard let accountScope else { return false }
        return accountScope != scope?.rawValue && accountScope != scope?.legacyRawValue
    }

    func removing(_ kind: CodexQuotaNotificationKind) -> CodexQuotaNotificationReceipts {
        var updated = deliveredFingerprints
        updated[kind] = nil
        return CodexQuotaNotificationReceipts(
            deliveredFingerprints: updated,
            accountScope: accountScope,
            isResetReminderUnconfirmed: isResetReminderUnconfirmed
        )
    }

    func hasDelivered(_ notification: CodexQuotaNotification) -> Bool {
        guard let delivered = deliveredFingerprints[notification.kind] else { return false }
        return CodexQuotaNotificationPlanner.nameSameReset(delivered, notification.fingerprint)
    }

    func recording(_ notification: CodexQuotaNotification) -> CodexQuotaNotificationReceipts {
        var updated = deliveredFingerprints
        updated[notification.kind] = notification.fingerprint
        return CodexQuotaNotificationReceipts(
            deliveredFingerprints: updated,
            accountScope: accountScope,
            isResetReminderUnconfirmed: notification.kind == .fiveHourResetSoon ? false : isResetReminderUnconfirmed
        )
    }

    func markingResetReminder(unconfirmed: Bool) -> CodexQuotaNotificationReceipts {
        CodexQuotaNotificationReceipts(
            deliveredFingerprints: deliveredFingerprints,
            accountScope: accountScope,
            isResetReminderUnconfirmed: unconfirmed
        )
    }
}

enum CodexQuotaNotificationPlanner {
    private static let pressureThreshold = 90.0
    private static let resetSoonThreshold = 70.0
    private static let resetSoonSeconds: TimeInterval = 15 * 60
    private static let pressureResetGuardSeconds: TimeInterval = 30 * 60
    private static let weeklyProjectionThreshold = 100.0
    /// A forecast whose reset differs from the current weekly window by more than this belongs to another cycle.
    private static let cycleTolerance: TimeInterval = 60
    /// The provider's reset time can shift a little between readings of one window. The usage history allows the same.
    private static let resetSkewTolerance: TimeInterval = 5 * 60

    /// Wording is composed here once so the Mac and iOS reminders read identically. A reminder may be
    /// read long after it was planned, so it names the period, gives an absolute local reset time and
    /// qualifies every measured figure as "at last check"; it never states how much time remains.
    struct Formatting: Sendable {
        var timeZone: TimeZone = .autoupdatingCurrent
        var locale: Locale = .autoupdatingCurrent
    }

    /// `now` is the moment of the decision, not of the reading: a check can wait long enough for a reset to pass.
    static func plan(
        snapshot: CodexSnapshot?,
        insights: CodexUsageInsights?,
        preferences: CodexQuotaNotificationPreferences,
        receipts: CodexQuotaNotificationReceipts,
        now: Date,
        formatting: Formatting = Formatting()
    ) -> CodexQuotaNotificationPlan {
        guard preferences.isEnabled,
              let snapshot,
              let codexLimit = snapshot.codexLimit else {
            return CodexQuotaNotificationPlan(notifications: [])
        }

        let fiveHourAvailable = snapshot.showsFiveHourLimit
        let candidates = [
            resetSoonNotification(
                snapshot: snapshot,
                limit: codexLimit,
                enabled: fiveHourAvailable && preferences.resetReminderEnabled,
                discreet: preferences.discreet,
                now: now,
                formatting: formatting
            ),
            pressureNotification(
                snapshot: snapshot,
                limit: codexLimit,
                enabled: fiveHourAvailable && preferences.fiveHourPressureEnabled,
                discreet: preferences.discreet,
                now: now,
                formatting: formatting
            ),
            weeklyForecastNotification(
                snapshot: snapshot,
                limit: codexLimit,
                insights: insights,
                enabled: preferences.weeklyForecastEnabled,
                discreet: preferences.discreet,
                now: now,
                formatting: formatting
            )
        ].compactMap { $0 }

        return CodexQuotaNotificationPlan(
            notifications: candidates.filter { receipts.hasDelivered($0) == false }
        )
    }

    /// When a notice is sent, for the text beside its switch.
    static func explanation(of kind: CodexQuotaNotificationKind) -> String {
        switch kind {
        case .fiveHourPressure:
            "Sent when \(Int(pressureThreshold))% of the 5-hour allowance is used, unless it resets within \(Int(pressureResetGuardSeconds / 60)) minutes."
        case .fiveHourResetSoon:
            "Sent \(Int(resetSoonSeconds / 60)) minutes before the 5-hour allowance resets, if at least \(Int(resetSoonThreshold))% is used."
        case .weeklyForecastRisk:
            "Sent when the weekly allowance is used up, or when its forecast reaches \(Int(weeklyProjectionThreshold))% before the reset."
        }
    }

    // MARK: Wording

    /// "4:40 PM" when the reset is on the same local day as `reference`, otherwise "Fri 19 Dec 9:00 AM".
    /// Never "Tomorrow", which would name the wrong day when the reminder is read after midnight.
    static func resetTime(_ date: Date, reference: Date, formatting: Formatting) -> String {
        let clock = CodexTimeText.clock(date, timeZone: formatting.timeZone, locale: formatting.locale)
        let calendar = CodexTimeText.calendar(timeZone: formatting.timeZone)
        if calendar.isDate(date, inSameDayAs: reference) { return clock }
        let day = DateFormatter()
        day.locale = formatting.locale
        day.timeZone = formatting.timeZone
        day.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return "\(day.string(from: date)) \(clock)"
    }

    private static func resetSentence(_ resetAt: Date?, reference: Date, formatting: Formatting) -> String {
        guard let resetAt else { return "Reset time unknown." }
        return "Resets \(resetTime(resetAt, reference: reference, formatting: formatting))."
    }

    private static func lastCheck(_ observedAt: Date, reference: Date, formatting: Formatting) -> String {
        "at last check (\(resetTime(observedAt, reference: reference, formatting: formatting)))"
    }

    private static func measuredUse(_ window: CodexQuotaWindow) -> String {
        CodexQuotaPercentFormatter.text(usedPercent: window.usedPercent, direction: .used)
    }

    // MARK: Candidates

    private static func pressureNotification(
        snapshot: CodexSnapshot,
        limit: CodexLimit,
        enabled: Bool,
        discreet: Bool,
        now: Date,
        formatting: Formatting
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

        let fingerprint = fingerprint(kind: .fiveHourPressure, resetAt: window.resetsAt)
        let reset = resetSentence(window.resetsAt, reference: now, formatting: formatting)
        let title: String
        let body: String
        if discreet {
            title = CodexDiscreetPreference.notificationTitle(for: .runningLow)
            body = "5-hour allowance is running low. \(reset)"
        } else {
            title = window.clampedUsedPercent >= 100 ? "5-hour allowance used up" : "5-hour allowance running low"
            body = "5-hour window was \(measuredUse(window)) used \(lastCheck(snapshot.capturedAt, reference: now, formatting: formatting)). \(reset)"
        }
        return CodexQuotaNotification(
            id: fingerprint, kind: .fiveHourPressure, title: title, body: body, fingerprint: fingerprint,
            expiresAt: window.resetsAt?.addingTimeInterval(-pressureResetGuardSeconds)
        )
    }

    private static func resetSoonNotification(
        snapshot: CodexSnapshot,
        limit: CodexLimit,
        enabled: Bool,
        discreet: Bool,
        now: Date,
        formatting: Formatting
    ) -> CodexQuotaNotification? {
        guard enabled,
              let window = limit.fiveHourWindow,
              window.clampedUsedPercent >= resetSoonThreshold,
              let resetsAt = window.resetsAt else {
            return nil
        }

        let secondsUntilReset = resetsAt.timeIntervalSince(now)
        guard secondsUntilReset > 0,
              secondsUntilReset <= resetSoonSeconds else {
            return nil
        }

        return resetSoonNotification(
            snapshot: snapshot, window: window, resetsAt: resetsAt,
            discreet: discreet, describedAt: now, formatting: formatting
        )
    }

    /// The reset reminder for a 5-hour window that is still more than the lead
    /// time away, so a platform that can schedule ahead does not need a refresh
    /// at the moment of delivery. Windows already inside the lead time are
    /// covered by `plan`.
    static func scheduledResetSoon(
        snapshot: CodexSnapshot?,
        preferences: CodexQuotaNotificationPreferences,
        now: Date,
        formatting: Formatting = Formatting()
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
            notification: resetSoonNotification(
                snapshot: snapshot, window: window, resetsAt: resetsAt,
                discreet: preferences.discreet, describedAt: fireDate, formatting: formatting
            ),
            fireDate: fireDate
        )
    }

    /// Whether a reset reminder that was scheduled ahead is still the right one to leave pending.
    /// It stays when the current 5-hour reset is the one the receipts recorded, even once the reading
    /// is inside the lead interval: removing it there would drop a reminder that was already eligible,
    /// and `plan` skips it because its receipt exists. Anything else (another account, a moved reset,
    /// a disabled reminder, a reset that has passed) is obsolete.
    static func pendingResetReminderIsCurrent(
        snapshot: CodexSnapshot?,
        preferences: CodexQuotaNotificationPreferences,
        receipts: CodexQuotaNotificationReceipts,
        now: Date
    ) -> Bool {
        guard preferences.isEnabled,
              preferences.resetReminderEnabled,
              let snapshot,
              receipts.belongsToOtherAccount(than: snapshot.accountScope) == false,
              let window = snapshot.codexLimit?.fiveHourWindow,
              window.clampedUsedPercent >= resetSoonThreshold,
              let resetsAt = window.resetsAt,
              resetsAt > now else {
            return false
        }
        return receipts.deliveredFingerprints[.fiveHourResetSoon].map {
            nameSameReset($0, fingerprint(kind: .fiveHourResetSoon, resetAt: resetsAt))
        } ?? false
    }

    /// Whether the reset reminder in the receipts was due by `now`. An earlier one is still pending, so
    /// removing it means that nothing was announced.
    static func resetReminderWasDue(receipts: CodexQuotaNotificationReceipts, now: Date) -> Bool {
        guard let recorded = receipts.deliveredFingerprints[.fiveHourResetSoon],
              let resetsAt = resetDate(in: recorded) else { return false }
        return resetsAt.addingTimeInterval(-resetSoonSeconds) <= now
    }

    /// Whether the reset reminder in the receipts was due and its reset is still ahead. Without the receipt,
    /// the same reset would be announced again.
    static func resetReminderAnnouncesAComingReset(receipts: CodexQuotaNotificationReceipts, now: Date) -> Bool {
        guard resetReminderWasDue(receipts: receipts, now: now),
              let recorded = receipts.deliveredFingerprints[.fiveHourResetSoon],
              let resetsAt = resetDate(in: recorded) else { return false }
        return resetsAt > now
    }

    /// Whether a delivered notice describes a window that is over, has moved, or belongs to a period that the
    /// account no longer has. A window without a reset time says nothing about the notice, which then stays.
    static func isOutdated(fingerprint: String, snapshot: CodexSnapshot, now: Date) -> Bool {
        guard let kind = fingerprint.split(separator: "|").first.flatMap({ CodexQuotaNotificationKind(rawValue: String($0)) })
        else { return false }
        let noticeReset = resetDate(in: fingerprint)
        if let noticeReset, noticeReset <= now { return true }
        guard let limit = snapshot.codexLimit else { return false }
        let window = switch kind {
        case .fiveHourPressure, .fiveHourResetSoon: limit.fiveHourWindow
        case .weeklyForecastRisk: limit.weeklyWindow
        }
        guard let window else { return showsEveryPeriod(limit) }
        guard let noticeReset, let currentReset = window.resetsAt else { return false }
        return abs(currentReset.timeIntervalSince(noticeReset)) > resetSkewTolerance
    }

    /// Whether a period that is missing from this reading is gone, rather than left out of an incomplete reply.
    /// A complete reply fills the first place, also for a weekly-only account, has no rejected window, and gives
    /// the length of any window that is neither five hours nor a week. A reply with credits alone shows no period.
    private static func showsEveryPeriod(_ limit: CodexLimit) -> Bool {
        guard limit.primary != nil, limit.untaggedWindowFallback == nil else { return false }
        guard let other = limit.unknownPeriodWindow else { return true }
        return other.otherPeriodName != nil
    }

    private static func resetSoonNotification(
        snapshot: CodexSnapshot,
        window: CodexQuotaWindow,
        resetsAt: Date,
        discreet: Bool,
        describedAt: Date,
        formatting: Formatting
    ) -> CodexQuotaNotification {
        let fingerprint = fingerprint(kind: .fiveHourResetSoon, resetAt: resetsAt)
        let reset = "Resets \(resetTime(resetsAt, reference: describedAt, formatting: formatting))."
        let title: String
        let body: String
        if discreet {
            title = "Codexex: 5-hour reset ahead"
            body = "5-hour window \(reset.prefix(1).lowercased() + reset.dropFirst()) Open Codexex for detail."
        } else {
            title = "5-hour window resets soon"
            body = "\(reset) Was \(measuredUse(window)) used \(lastCheck(snapshot.capturedAt, reference: describedAt, formatting: formatting))."
        }
        return CodexQuotaNotification(
            id: fingerprint, kind: .fiveHourResetSoon, title: title, body: body, fingerprint: fingerprint,
            expiresAt: resetsAt
        )
    }

    /// A projection is an estimate and needs current evidence: a known account, a fresh reading, a
    /// weekly window with an upcoming reset, and a forecast built for that same cycle. A missing or old
    /// weekly window never yields forecast risk. An allowance that is measured as used up needs no forecast.
    private static func weeklyForecastNotification(
        snapshot: CodexSnapshot,
        limit: CodexLimit,
        insights: CodexUsageInsights?,
        enabled: Bool,
        discreet: Bool,
        now: Date,
        formatting: Formatting
    ) -> CodexQuotaNotification? {
        guard enabled,
              snapshot.accountScope != nil,
              CodexQuotaFreshness(observedAt: snapshot.capturedAt).observationIsExpired(at: now) == false,
              let weekly = limit.weeklyWindow,
              let weeklyReset = weekly.resetsAt,
              weeklyReset > now else {
            return nil
        }

        let isUsedUp = weekly.clampedUsedPercent >= 100
        let forecast = isUsedUp ? nil : riskForecast(insights?.weeklyPace, weeklyReset: weeklyReset)
        guard isUsedUp || forecast != nil else { return nil }

        let fingerprint = fingerprint(kind: .weeklyForecastRisk, resetAt: weeklyReset)
        let reset = resetTime(weeklyReset, reference: now, formatting: formatting)
        let title: String
        let body: String
        if discreet, isUsedUp {
            // Measured, so not an estimate. Discreet text never says that nothing is left.
            title = CodexDiscreetPreference.notificationTitle(for: .runningLow)
            body = "Weekly allowance is running low. Resets \(reset)."
        } else if discreet {
            title = "Codexex: Weekly check suggested"
            body = "Estimate: weekly pace may run ahead of the allowance before it resets \(reset). Open Codexex for detail."
        } else {
            let lastCheck = lastCheck(snapshot.capturedAt, reference: now, formatting: formatting)
            if let forecast {
                title = "Weekly pace estimate: may run out"
                body = weeklyRiskBody(forecast: forecast, weekly: weekly, resetText: reset, lastCheck: lastCheck)
            } else {
                title = "Weekly allowance used up"
                body = "Weekly window was \(measuredUse(weekly)) used \(lastCheck). Resets \(reset)."
            }
        }
        return CodexQuotaNotification(
            id: fingerprint, kind: .weeklyForecastRisk, title: title, body: body, fingerprint: fingerprint,
            expiresAt: weeklyReset
        )
    }

    /// The forecast when it supports a risk notice for this cycle. An estimate from earlier weeks alone
    /// does not: it would use up the only weekly notice before anything was used.
    private static func riskForecast(_ forecast: CodexUsageForecast?, weeklyReset: Date) -> CodexUsageForecast? {
        guard let forecast,
              forecast.evidence == .currentCycle,
              forecast.confidence != .estimatedFromHistory,
              let forecastReset = forecast.resetAt,
              abs(forecastReset.timeIntervalSince(weeklyReset)) <= cycleTolerance,
              forecast.tone == .danger || (forecast.projectedPercentAtReset ?? 0) >= weeklyProjectionThreshold else {
            return nil
        }
        return forecast
    }

    private static func weeklyRiskBody(
        forecast: CodexUsageForecast,
        weekly: CodexQuotaWindow,
        resetText: String,
        lastCheck: String
    ) -> String {
        var sentence = "Estimate: "
        if let projection = forecast.projectedPercentAtReset {
            sentence += "weekly use could reach about \(CodexQuotaPercentFormatter.projectionText(usedPercent: projection)) before it resets \(resetText)"
        } else {
            sentence += "weekly use is on pace to outrun the allowance before it resets \(resetText)"
        }
        if let lower = forecast.likelyLowerPercent, let upper = forecast.likelyUpperPercent,
           Int(upper.rounded()) - Int(lower.rounded()) >= 2 {
            sentence += ", likely \(Int(lower.rounded()))-\(Int(upper.rounded()))%"
        }
        sentence += ". \(measuredUse(weekly)) used \(lastCheck) · Forecast: \(forecast.confidence.label)."
        return sentence
    }

    private static func fingerprint(
        kind: CodexQuotaNotificationKind,
        resetAt: Date?
    ) -> String {
        let resetBucket = resetAt.map { String(Int($0.timeIntervalSince1970.rounded())) } ?? "unknown"
        return "\(kind.rawValue)|\(resetBucket)"
    }

    /// Earlier versions wrote the percentage behind the reset; it does not count.
    private static func resetDate(in fingerprint: String) -> Date? {
        let parts = fingerprint.split(separator: "|")
        guard parts.count > 1, let seconds = Int(parts[1]) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// Two fingerprints of one kind. Without a reset time only the same text matches.
    static func nameSameReset(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard let left = resetDate(in: lhs), let right = resetDate(in: rhs) else { return false }
        return abs(left.timeIntervalSince(right)) <= resetSkewTolerance
    }
}

enum CodexNotificationAuthorizationState: Sendable, Equatable {
    case unknown
    case notDetermined
    case authorized
    case denied
}
