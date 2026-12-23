import Foundation

/// Display-only data. Credentials, account identifiers and local paths never cross into the widget.
public struct MonitoringWidgetSnapshot: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    public static let freshnessInterval: TimeInterval = 30 * 60
    public let version: Int
    public let weeklyPercentLeft: Int?
    public let fiveHourPercentLeft: Int?
    /// Optional unrounded used percent; snapshots written before precision existed decode without it.
    public let weeklyUsedPercent: Double?
    public let fiveHourUsedPercent: Double?
    public let weeklyResetAt: Date?
    public let fiveHourResetAt: Date?
    public let quotaUpdatedAt: Date?
    public let quotaStale: Bool
    public let apiRemainingUSD: Decimal?
    public let apiUpdatedAt: Date?
    public let apiStale: Bool
    public let isPreview: Bool
    /// Optional so snapshots written before the discreet preference existed still decode (as full detail).
    public let discreet: Bool?
    public var isDiscreet: Bool { discreet ?? false }
    /// Seconds after which a reading counts as old. Optional so earlier snapshots still decode.
    public let ageLimit: TimeInterval?
    /// `ageLimit`, never below `freshnessInterval`.
    public var effectiveAgeLimit: TimeInterval { max(ageLimit ?? 0, Self.freshnessInterval) }

    /// Twice the refresh interval, at least 30 minutes, as for the Live Activity.
    public static func ageLimit(refreshInterval: TimeInterval) -> TimeInterval {
        max(refreshInterval * 2, freshnessInterval)
    }

    public init(snapshot: CodexSnapshot? = nil, quotaStale: Bool = false,
                apiRemainingUSD: Decimal? = nil, apiUpdatedAt: Date? = nil,
                apiStale: Bool = false, isPreview: Bool = false,
                previousQuota: MonitoringWidgetSnapshot? = nil, discreet: Bool = false,
                ageLimit: TimeInterval? = nil) {
        self.ageLimit = ageLimit
        self.discreet = discreet ? true : nil
        version = Self.schemaVersion
        let previousQuota = snapshot == nil ? previousQuota : nil
        let weekly = snapshot?.codexLimit?.weeklyWindow
        let fiveHour = snapshot?.codexLimit?.fiveHourWindow
        let weeklyUsed = weekly.flatMap { $0.usedPercent.isFinite ? $0.clampedUsedPercent : nil }
        let fiveHourUsed = fiveHour.flatMap { $0.usedPercent.isFinite ? $0.clampedUsedPercent : nil }
        weeklyUsedPercent = weeklyUsed ?? (weekly == nil ? previousQuota?.weeklyUsedPercent : nil)
        fiveHourUsedPercent = fiveHourUsed ?? (fiveHour == nil ? previousQuota?.fiveHourUsedPercent : nil)
        weeklyPercentLeft = CodexQuotaPercentFormatter.wholePercent(usedPercent: weeklyUsed, direction: .left) ?? previousQuota?.weeklyPercentLeft
        fiveHourPercentLeft = CodexQuotaPercentFormatter.wholePercent(usedPercent: fiveHourUsed, direction: .left) ?? previousQuota?.fiveHourPercentLeft
        weeklyResetAt = previousQuota?.weeklyResetAt ?? weekly?.resetsAt
        fiveHourResetAt = previousQuota?.fiveHourResetAt ?? fiveHour?.resetsAt
        quotaUpdatedAt = previousQuota?.quotaUpdatedAt ?? (weeklyPercentLeft == nil && fiveHourPercentLeft == nil ? nil : snapshot?.capturedAt)
        self.quotaStale = quotaStale || (previousQuota?.quotaStale ?? false)
        self.apiRemainingUSD = apiRemainingUSD
        self.apiUpdatedAt = apiUpdatedAt
        self.apiStale = apiStale
        self.isPreview = isPreview
    }

    public static let empty = Self()

    /// The widget quota is always shown as left; text keeps sub-1% remainders distinct from exhaustion.
    public var weeklyLeftText: String? { Self.leftText(used: weeklyUsedPercent, left: weeklyPercentLeft) }
    public var fiveHourLeftText: String? { Self.leftText(used: fiveHourUsedPercent, left: fiveHourPercentLeft) }

    private static func leftText(used: Double?, left: Int?) -> String? {
        if let used { return CodexQuotaPercentFormatter.text(usedPercent: used, direction: .left) }
        return left.map { "\($0)%" }
    }

    /// Earliest-deadline staleness shared with the other presentations: failure, observation age, or a passed reset.
    public func quotaIsStale(at now: Date) -> Bool {
        quotaUpdatedAt == nil
            || CodexQuotaFreshness(observedAt: quotaUpdatedAt, ageLimit: effectiveAgeLimit, refreshFailed: quotaStale)
                .isStale(at: now, resetDates: [weeklyResetAt, fiveHourResetAt])
    }

    /// The next instant `quotaIsStale` can flip without new data.
    public func nextQuotaDeadline(after now: Date) -> Date? {
        CodexQuotaFreshness(observedAt: quotaUpdatedAt, ageLimit: effectiveAgeLimit, refreshFailed: quotaStale)
            .nextDeadline(after: now, resetDates: [weeklyResetAt, fiveHourResetAt])
    }

    public func apiIsStale(at now: Date) -> Bool { apiStale || isExpired(apiUpdatedAt, at: now) }

    private func isExpired(_ date: Date?, at now: Date) -> Bool {
        guard let date else { return true }
        return now.timeIntervalSince(date) >= effectiveAgeLimit || date > now.addingTimeInterval(60)
    }

    public var isValid: Bool {
        guard version == Self.schemaVersion,
              [weeklyPercentLeft, fiveHourPercentLeft].compactMap({ $0 }).allSatisfy({ (0...100).contains($0) }),
              [weeklyResetAt, fiveHourResetAt, quotaUpdatedAt, apiUpdatedAt].compactMap({ $0 }).allSatisfy({ $0.timeIntervalSince1970.isFinite }),
              [weeklyUsedPercent, fiveHourUsedPercent].compactMap({ $0 }).allSatisfy({ $0.isFinite && (0...100).contains($0) }),
              weeklyPercentLeft == nil || quotaUpdatedAt != nil,
              fiveHourPercentLeft == nil || quotaUpdatedAt != nil else { return false }
        if let amount = apiRemainingUSD {
            return !amount.isNaN && apiUpdatedAt != nil
        }
        return true
    }
}

public struct MonitoringWidgetStore: Sendable {
    public static let appGroup = "group.com.magrathean.CodexexApp"
    public static let quotaKind = "CodexexSubscriptionQuota"
    public static let apiKind = "CodexexAPIBalance"
    private let directory: URL?
    private var file: URL? { directory?.appendingPathComponent("monitoring-widget.json") }

    public init(directory: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup)) {
        self.directory = directory
    }

    public func load() -> MonitoringWidgetSnapshot? {
        guard let file, let data = try? Data(contentsOf: file), data.count <= 16_384,
              let value = try? JSONDecoder().decode(MonitoringWidgetSnapshot.self, from: data), value.isValid else { return nil }
        return value
    }

    /// Returns false when the App Group is unavailable, rather than writing to a fallback location.
    @discardableResult public func save(_ value: MonitoringWidgetSnapshot) throws -> Bool {
        guard let file, value.isValid else { return false }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        return true
    }

    @discardableResult public func clear() throws -> Bool { try save(.empty) }
}
