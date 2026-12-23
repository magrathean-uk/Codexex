import Foundation

/// What one refresh learned about a single source. Sources that were not checked stay `.unchanged`,
/// so a subscription-only wake cannot erase an API balance (and the inverse).
public enum MonitoringWidgetSourceChange<Value: Equatable & Sendable>: Equatable, Sendable {
    /// The source was not checked; keep whatever the widget already holds.
    case unchanged
    /// A fresh reading. Ignored when the widget already holds a newer observation, unless that one
    /// lies in the future: then it was taken while the device clock was wrong.
    case updated(Value)
    /// The source was checked and failed; keep the held reading but mark it stale.
    case markedStale
    /// Deliberately removed: disconnect, permission removal, sign-out, preview or reset.
    case cleared
}

public struct MonitoringWidgetQuotaReading: Equatable, Sendable {
    public let weeklyPercentLeft: Int?
    public let fiveHourPercentLeft: Int?
    public let weeklyUsedPercent: Double?
    public let fiveHourUsedPercent: Double?
    public let weeklyResetAt: Date?
    public let fiveHourResetAt: Date?
    public let observedAt: Date
    public let isStale: Bool

    public init(snapshot: CodexSnapshot, isStale: Bool) {
        let value = MonitoringWidgetSnapshot(snapshot: snapshot, quotaStale: isStale)
        weeklyPercentLeft = value.weeklyPercentLeft
        fiveHourPercentLeft = value.fiveHourPercentLeft
        weeklyUsedPercent = value.weeklyUsedPercent
        fiveHourUsedPercent = value.fiveHourUsedPercent
        weeklyResetAt = value.weeklyResetAt
        fiveHourResetAt = value.fiveHourResetAt
        observedAt = snapshot.capturedAt
        self.isStale = isStale
    }

    var hasValue: Bool { weeklyPercentLeft != nil || fiveHourPercentLeft != nil }
}

public struct MonitoringWidgetAPIReading: Equatable, Sendable {
    public let remainingUSD: Decimal
    public let observedAt: Date
    public let isStale: Bool

    public init(remainingUSD: Decimal, observedAt: Date, isStale: Bool = false) {
        self.remainingUSD = remainingUSD
        self.observedAt = observedAt
        self.isStale = isStale
    }
}

public struct MonitoringWidgetUpdate: Equatable, Sendable {
    public var quota: MonitoringWidgetSourceChange<MonitoringWidgetQuotaReading>
    public var api: MonitoringWidgetSourceChange<MonitoringWidgetAPIReading>
    public var isPreview: Bool
    /// The discreet preference to publish; nil keeps whatever the stored snapshot holds.
    public var discreet: Bool?
    /// Seconds after which a reading counts as old; nil keeps whatever the stored snapshot holds.
    public var ageLimit: TimeInterval?

    public init(
        quota: MonitoringWidgetSourceChange<MonitoringWidgetQuotaReading> = .unchanged,
        api: MonitoringWidgetSourceChange<MonitoringWidgetAPIReading> = .unchanged,
        isPreview: Bool = false,
        discreet: Bool? = nil,
        ageLimit: TimeInterval? = nil
    ) {
        self.discreet = discreet
        self.ageLimit = ageLimit
        self.quota = quota
        self.api = api
        self.isPreview = isPreview
    }

    /// Everything removed.
    public static let clearAll = MonitoringWidgetUpdate(quota: .cleared, api: .cleared)
}

extension MonitoringWidgetSnapshot {
    init(
        weeklyPercentLeft: Int?, fiveHourPercentLeft: Int?,
        weeklyUsedPercent: Double?, fiveHourUsedPercent: Double?,
        weeklyResetAt: Date?, fiveHourResetAt: Date?,
        quotaUpdatedAt: Date?, quotaStale: Bool,
        apiRemainingUSD: Decimal?, apiUpdatedAt: Date?, apiStale: Bool,
        isPreview: Bool,
        discreet: Bool? = nil,
        ageLimit: TimeInterval? = nil
    ) {
        self.discreet = discreet
        self.ageLimit = ageLimit
        version = Self.schemaVersion
        self.weeklyPercentLeft = weeklyPercentLeft
        self.fiveHourPercentLeft = fiveHourPercentLeft
        self.weeklyUsedPercent = weeklyUsedPercent
        self.fiveHourUsedPercent = fiveHourUsedPercent
        self.weeklyResetAt = weeklyResetAt
        self.fiveHourResetAt = fiveHourResetAt
        self.quotaUpdatedAt = quotaUpdatedAt
        self.quotaStale = quotaStale
        self.apiRemainingUSD = apiRemainingUSD
        self.apiUpdatedAt = apiUpdatedAt
        self.apiStale = apiStale
        self.isPreview = isPreview
    }

    /// Applies one refresh to the currently stored value. Only changed sources are touched, original
    /// observation dates are kept for unchanged ones, and an older update never replaces a newer observation.
    /// A preview transition starts from an empty value so sample and live readings never mix.
    public static func merged(
        current: MonitoringWidgetSnapshot?, update: MonitoringWidgetUpdate, now: Date = Date()
    ) -> MonitoringWidgetSnapshot {
        var base = current?.isValid == true ? current! : .empty
        let discreet = update.discreet ?? base.isDiscreet
        let ageLimit = update.ageLimit ?? base.ageLimit
        let latestPlausible = now.addingTimeInterval(CodexQuotaFreshness.futureTolerance)
        if base.isPreview != update.isPreview { base = .empty }

        var quota = QuotaPart(base)
        switch update.quota {
        case .unchanged: break
        case .cleared: quota = QuotaPart(.empty)
        case .markedStale:
            if quota.updatedAt != nil { quota.stale = true }
        case .updated(let reading):
            if let held = quota.updatedAt, held > reading.observedAt, held <= latestPlausible, !quota.isEmpty { break }
            quota = QuotaPart(reading)
        }

        var apiAmount = base.apiRemainingUSD, apiDate = base.apiUpdatedAt, apiStale = base.apiStale
        switch update.api {
        case .unchanged: break
        case .cleared: apiAmount = nil; apiDate = nil; apiStale = false
        case .markedStale:
            if apiAmount != nil { apiStale = true }
        case .updated(let reading):
            if let held = apiDate, apiAmount != nil, held > reading.observedAt, held <= latestPlausible { break }
            apiAmount = reading.remainingUSD; apiDate = reading.observedAt; apiStale = reading.isStale
        }

        return MonitoringWidgetSnapshot(
            weeklyPercentLeft: quota.weeklyLeft, fiveHourPercentLeft: quota.fiveHourLeft,
            weeklyUsedPercent: quota.weeklyUsed, fiveHourUsedPercent: quota.fiveHourUsed,
            weeklyResetAt: quota.weeklyReset, fiveHourResetAt: quota.fiveHourReset,
            quotaUpdatedAt: quota.updatedAt, quotaStale: quota.stale,
            apiRemainingUSD: apiAmount, apiUpdatedAt: apiDate, apiStale: apiStale,
            isPreview: update.isPreview,
            discreet: discreet ? true : nil,
            ageLimit: ageLimit
        )
    }

    /// Widget kinds whose displayed data differs, so unchanged kinds avoid a redundant reload.
    public static func changedKinds(from old: MonitoringWidgetSnapshot?, to new: MonitoringWidgetSnapshot) -> Set<String> {
        let old = old ?? .empty
        var kinds = Set<String>()
        // The preference and the age limit change what both widgets show, even when no reading changed.
        if old.isDiscreet != new.isDiscreet || old.effectiveAgeLimit != new.effectiveAgeLimit {
            return [MonitoringWidgetStore.quotaKind, MonitoringWidgetStore.apiKind]
        }
        if QuotaPart(old) != QuotaPart(new) || old.isPreview != new.isPreview { kinds.insert(MonitoringWidgetStore.quotaKind) }
        if old.apiRemainingUSD != new.apiRemainingUSD || old.apiUpdatedAt != new.apiUpdatedAt
            || old.apiStale != new.apiStale || old.isPreview != new.isPreview {
            kinds.insert(MonitoringWidgetStore.apiKind)
        }
        return kinds
    }

    private struct QuotaPart: Equatable {
        var weeklyLeft: Int?, fiveHourLeft: Int?
        var weeklyUsed: Double?, fiveHourUsed: Double?
        var weeklyReset: Date?, fiveHourReset: Date?
        var updatedAt: Date?
        var stale: Bool

        var isEmpty: Bool { weeklyLeft == nil && fiveHourLeft == nil }

        init(_ value: MonitoringWidgetSnapshot) {
            weeklyLeft = value.weeklyPercentLeft; fiveHourLeft = value.fiveHourPercentLeft
            weeklyUsed = value.weeklyUsedPercent; fiveHourUsed = value.fiveHourUsedPercent
            weeklyReset = value.weeklyResetAt; fiveHourReset = value.fiveHourResetAt
            updatedAt = value.quotaUpdatedAt; stale = value.quotaStale
        }

        init(_ reading: MonitoringWidgetQuotaReading) {
            weeklyLeft = reading.weeklyPercentLeft; fiveHourLeft = reading.fiveHourPercentLeft
            weeklyUsed = reading.weeklyUsedPercent; fiveHourUsed = reading.fiveHourUsedPercent
            weeklyReset = reading.weeklyResetAt; fiveHourReset = reading.fiveHourResetAt
            updatedAt = reading.hasValue ? reading.observedAt : nil; stale = reading.isStale
        }
    }
}
