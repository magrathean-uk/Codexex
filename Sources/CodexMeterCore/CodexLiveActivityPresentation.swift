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

        public var discreetEnabled: Bool { isDiscreet ?? false }

        public var displaysUsedQuota: Bool { showsUsedQuota ?? false }

        public var displayDirection: CodexQuotaDisplayDirection {
            CodexQuotaDisplayDirection(showsUsedQuota: showsUsedQuota)
        }

        /// Unrounded used percent for the weekly window, from the preserved fraction.
        public var weeklyUsedPercent: Double {
            max(0, min(1, weeklyUsedFraction)) * 100
        }

        /// Unrounded five-hour used percent. Activities saved before precision was published
        /// fall back to the rounded remaining integer.
        public var fiveHourUsedPercent: Double? {
            if let fiveHourUsedFraction {
                return max(0, min(1, fiveHourUsedFraction)) * 100
            }
            return fiveHourPercentLeft.map { Double(max(0, min(100, 100 - $0))) }
        }

        public var displayedWeeklyPercent: Int {
            CodexQuotaPercentFormatter.wholePercent(usedPercent: weeklyUsedPercent, direction: displayDirection) ?? 0
        }

        public var displayedWeeklyPercentText: String {
            CodexQuotaPercentFormatter.text(usedPercent: weeklyUsedPercent, direction: displayDirection)
        }

        public var displayedWeeklyFraction: Double {
            CodexQuotaPercentFormatter.fraction(usedPercent: weeklyUsedPercent, direction: displayDirection) ?? 0
        }

        public var weeklyDisplayDescription: String {
            "\(CodexQuotaPercentFormatter.labeledText(usedPercent: weeklyUsedPercent, direction: displayDirection)) of weekly quota"
        }

        public var displayedFiveHourPercent: Int? {
            CodexQuotaPercentFormatter.wholePercent(usedPercent: fiveHourUsedPercent, direction: displayDirection)
        }

        public var displayedFiveHourPercentText: String? {
            fiveHourUsedPercent.map { CodexQuotaPercentFormatter.text(usedPercent: $0, direction: displayDirection) }
        }

        public var displayedFiveHourFraction: Double? {
            CodexQuotaPercentFormatter.fraction(usedPercent: fiveHourUsedPercent, direction: displayDirection)
        }

        public var fiveHourDisplayDescription: String? {
            fiveHourUsedPercent.map {
                "\(CodexQuotaPercentFormatter.labeledText(usedPercent: $0, direction: displayDirection)) of 5-hour quota"
            }
        }

        public var freshnessDescription: String {
            isStale ? "Update needed" : "Up to date"
        }

        public var accessibilityDescription: String {
            accessibilityDescription(isStale: isStale)
        }

        public func accessibilityDescription(isStale resolvedIsStale: Bool) -> String {
            if discreetEnabled {
                return CodexLiveActivityDisplay(state: self, isStale: resolvedIsStale, now: .now).accessibilitySummary
            }
            return [
                weeklyDisplayDescription,
                fiveHourDisplayDescription,
                resolvedIsStale ? "Update needed" : "Up to date",
                lastUpdatedAt.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" }
            ]
                .compactMap { $0 }
                .joined(separator: ". ")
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
            isDiscreet: Bool? = nil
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
        }

        /// The same reading with the current display settings. It becomes stale when a check that
        /// began after it has failed, so a late failure cannot mark a newer reading as old.
        public func redrawn(showsUsedQuota: Bool, discreet: Bool, failedCheckStartedAt: Date? = nil) -> Self {
            Self(
                weeklyPercentLeft: weeklyPercentLeft,
                weeklyUsedFraction: weeklyUsedFraction,
                weeklyResetAt: weeklyResetAt,
                fiveHourPercentLeft: fiveHourPercentLeft,
                fiveHourResetAt: fiveHourResetAt,
                isStale: isStale || failedCheckStartedAt.map { (lastUpdatedAt ?? .distantPast) < $0 } ?? false,
                showsUsedQuota: showsUsedQuota,
                lastUpdatedAt: lastUpdatedAt,
                fiveHourUsedFraction: fiveHourUsedFraction,
                isDiscreet: discreet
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
            isDiscreet: discreet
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
