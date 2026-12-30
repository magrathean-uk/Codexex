import Foundation

#if os(iOS) && canImport(ActivityKit)
import ActivityKit
#endif

/// Small, local-only payload shared by the app and WidgetKit extension.
public struct CodexLiveActivityAttributes: Codable, Hashable, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public let weeklyPercentLeft: Int
        public let weeklyUsedFraction: Double
        public let weeklyResetAt: Date?
        public let fiveHourPercentLeft: Int?
        public let fiveHourResetAt: Date?
        public let isStale: Bool
        /// Optional for decoding Live Activities created before the display-mode setting existed.
        public let showsUsedQuota: Bool?
        /// Optional so activities created by earlier app versions still decode.
        public let lastUpdatedAt: Date?
        /// Optional precision field; older activities decode without it.
        public let fiveHourUsedFraction: Double?
        /// Optional so earlier activities decode as full detail. When true, no presentation shows a figure.
        public let isDiscreet: Bool?
        /// The percentages as the reading had them. Dividing by 100 and multiplying back moves some half
        /// points: 14.5 becomes 14.499999999999998 and shows 14%. Optional, because activities created by
        /// earlier app versions carry only the fractions.
        public let weeklyReportedUsedPercent: Double?
        public let fiveHourReportedUsedPercent: Double?

        public var discreetEnabled: Bool { isDiscreet ?? false }

        public var displaysUsedQuota: Bool { showsUsedQuota ?? false }

        public var displayDirection: CodexQuotaDisplayDirection {
            CodexQuotaDisplayDirection(showsUsedQuota: showsUsedQuota)
        }

        /// Unrounded used percent for the weekly window, or the fraction of an earlier activity.
        public var weeklyUsedPercent: Double {
            if let weeklyReportedUsedPercent { return max(0, min(100, weeklyReportedUsedPercent)) }
            return max(0, min(1, weeklyUsedFraction)) * 100
        }

        /// Unrounded five-hour used percent. Earlier activities fall back to the fraction, and those saved
        /// before precision was published to the rounded remaining integer.
        public var fiveHourUsedPercent: Double? {
            if let fiveHourReportedUsedPercent { return max(0, min(100, fiveHourReportedUsedPercent)) }
            if let fiveHourUsedFraction {
                return max(0, min(1, fiveHourUsedFraction)) * 100
            }
            return fiveHourPercentLeft.map { Double(max(0, min(100, 100 - $0))) }
        }

        public init(
            weeklyPercentLeft: Int,
            weeklyUsedFraction: Double,
            weeklyResetAt: Date?,
            fiveHourPercentLeft: Int?,
            fiveHourResetAt: Date?,
            isStale: Bool,
            showsUsedQuota: Bool = false,
            lastUpdatedAt: Date? = nil,
            fiveHourUsedFraction: Double? = nil,
            isDiscreet: Bool? = nil,
            weeklyReportedUsedPercent: Double? = nil,
            fiveHourReportedUsedPercent: Double? = nil
        ) {
            self.isDiscreet = (isDiscreet ?? false) ? true : nil
            self.weeklyPercentLeft = weeklyPercentLeft
            self.weeklyUsedFraction = weeklyUsedFraction
            self.weeklyResetAt = weeklyResetAt
            self.fiveHourPercentLeft = fiveHourPercentLeft
            self.fiveHourResetAt = fiveHourResetAt
            self.isStale = isStale
            self.showsUsedQuota = showsUsedQuota
            self.lastUpdatedAt = lastUpdatedAt
            self.fiveHourUsedFraction = fiveHourUsedFraction
            self.weeklyReportedUsedPercent = weeklyReportedUsedPercent
            self.fiveHourReportedUsedPercent = fiveHourReportedUsedPercent
        }

        /// The same reading with the current display settings. It becomes stale when a check that
        /// began after it has failed, so a late failure cannot mark a newer reading as old. With `now`, a
        /// failed check also marks a reading from ahead of the clock, because the clock was set back since.
        public func redrawn(
            showsUsedQuota: Bool, discreet: Bool, failedCheckStartedAt: Date? = nil, now: Date? = nil
        ) -> Self {
            let checked = lastUpdatedAt ?? .distantPast
            let isAheadOfClock = now.map { checked.timeIntervalSince($0) > CodexQuotaFreshness.futureTolerance } ?? false
            return Self(
                weeklyPercentLeft: weeklyPercentLeft,
                weeklyUsedFraction: weeklyUsedFraction,
                weeklyResetAt: weeklyResetAt,
                fiveHourPercentLeft: fiveHourPercentLeft,
                fiveHourResetAt: fiveHourResetAt,
                isStale: isStale || failedCheckStartedAt.map { checked < $0 || isAheadOfClock } ?? false,
                showsUsedQuota: showsUsedQuota,
                lastUpdatedAt: lastUpdatedAt,
                fiveHourUsedFraction: fiveHourUsedFraction,
                isDiscreet: discreet,
                weeklyReportedUsedPercent: weeklyReportedUsedPercent,
                fiveHourReportedUsedPercent: fiveHourReportedUsedPercent
            )
        }
    }

    public let name: String
    public init(name: String = "Codex") { self.name = name }
}

#if os(iOS) && canImport(ActivityKit)
extension CodexLiveActivityAttributes: ActivityAttributes {}
#endif

public enum CodexLiveActivityPresentation {
    public static let minimumStaleInterval: TimeInterval = 30 * 60

    public static func resolvedStaleness(
        systemIsStale: Bool,
        contentStateIsStale: Bool
    ) -> Bool {
        systemIsStale || contentStateIsStale
    }

    public static func state(
        snapshot: CodexSnapshot,
        showFiveHour: Bool,
        showUsedQuota: Bool = false,
        stale: Bool = false,
        discreet: Bool = false
    ) -> CodexLiveActivityAttributes.ContentState? {
        let periods = snapshot.codexLimit?.resolvedPeriods
        // An unconfirmed weekly period cannot drive a Live Activity.
        guard let weekly = periods?.weekly else { return nil }
        let fiveHour = showFiveHour ? periods?.fiveHour : nil
        let weeklyUsed = weekly.clampedUsedPercent
        return .init(
            weeklyPercentLeft: CodexQuotaPercentFormatter.wholePercent(usedPercent: weeklyUsed, direction: .left) ?? 0,
            weeklyUsedFraction: weeklyUsed / 100,
            weeklyResetAt: weekly.resetsAt,
            fiveHourPercentLeft: fiveHour.flatMap { CodexQuotaPercentFormatter.wholePercent(usedPercent: $0.usedPercent, direction: .left) },
            fiveHourResetAt: fiveHour?.resetsAt,
            isStale: stale,
            showsUsedQuota: showUsedQuota,
            lastUpdatedAt: snapshot.capturedAt,
            fiveHourUsedFraction: fiveHour.map { $0.clampedUsedPercent / 100 },
            isDiscreet: discreet,
            weeklyReportedUsedPercent: weeklyUsed,
            fiveHourReportedUsedPercent: fiveHour?.clampedUsedPercent
        )
    }

    /// The earliest relevant deadline: the observation age limit or the next reset still ahead of the capture.
    public static func staleDate(capturedAt: Date, cadence: TimeInterval, resetDates: [Date?] = []) -> Date {
        let freshness = CodexQuotaFreshness(observedAt: capturedAt, ageLimit: max(cadence * 2, minimumStaleInterval))
        return freshness.nextDeadline(after: capturedAt, resetDates: resetDates)
            ?? capturedAt.addingTimeInterval(freshness.ageLimit)
    }
}

public struct CodexLiveActivityRecoveryPlan: Equatable, Sendable {
    public let primaryID: String?
    public let duplicateIDs: [String]

    public init(primaryID: String?, duplicateIDs: [String]) {
        self.primaryID = primaryID
        self.duplicateIDs = duplicateIDs
    }
}

public enum CodexLiveActivityLifecyclePolicy {
    /// ActivityKit owns persistence. Keep the first system activity and end the rest.
    /// The iOS runtime manager uses this plan during launch, start, and every update.
    public static func recoveryPlan(existingIDs: [String]) -> CodexLiveActivityRecoveryPlan {
        CodexLiveActivityRecoveryPlan(
            primaryID: existingIDs.first,
            duplicateIDs: Array(existingIDs.dropFirst())
        )
    }
}
