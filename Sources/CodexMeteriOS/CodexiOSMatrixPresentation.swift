import Foundation
import CodexMeterCore

/// What the Matrix label says and which state the art shows. Resolved once per snapshot change,
/// never inside the animation loop.
struct CodexiOSMatrixReading: Equatable {
    enum State: Equatable {
        case used, left, unavailable
    }

    /// The weekly reading that drives the waterline, in the user's chosen direction. Nil when missing.
    let displayPercent: Double?
    let usedPercent: Double?
    let direction: CodexQuotaDisplayDirection
    let resetsAt: Date?
    let observedAt: Date?
    let refreshFailed: Bool
    let isSample: Bool
    /// Why there is no reading at all; nil when the last check gave one, even without a weekly window.
    let missingReadingMessage: String?

    var state: State {
        guard displayPercent != nil else { return .unavailable }
        return direction == .used ? .used : .left
    }

    static func resolve(
        snapshot: CodexSnapshot?, showUsedQuota: Bool, error: String?, isSample: Bool, statusMessage: String? = nil
    ) -> CodexiOSMatrixReading {
        let direction = CodexQuotaDisplayDirection(showsUsedQuota: showUsedQuota)
        let weekly = snapshot?.codexLimit?.weeklyWindow
        return CodexiOSMatrixReading(
            displayPercent: weekly.map { $0.displayPercent(direction) },
            usedPercent: weekly?.usedPercent,
            direction: direction,
            resetsAt: weekly?.resetsAt,
            observedAt: snapshot?.capturedAt,
            refreshFailed: error != nil,
            isSample: isSample,
            missingReadingMessage: snapshot == nil ? statusMessage : nil
        )
    }
}

struct CodexiOSMatrixLabel: Equatable {
    let title: String
    /// Whole-number amount and direction, e.g. "72% left"; nil when the week is missing.
    let amount: String?
    let reset: String
    let freshness: String
    let isStale: Bool
    let isSample: Bool
    /// Only set when the weekly reading is missing.
    let unavailableExplanation: String?
    let accessibilitySummary: String

    var badges: [String] {
        var result: [String] = []
        if isSample { result.append("Sample") }
        if isStale { result.append("Stale") }
        return result
    }

    static func make(
        _ reading: CodexiOSMatrixReading, now: Date, ageLimit: TimeInterval = CodexQuotaFreshness.defaultAgeLimit
    ) -> CodexiOSMatrixLabel {
        guard let used = reading.usedPercent else {
            let explanation = reading.missingReadingMessage
                ?? "No weekly reading in the last check, so there is nothing to draw. Use Return to dashboard, then Refresh. Turning the Matrix theme off is in Settings."
            return CodexiOSMatrixLabel(
                title: "Weekly allowance unavailable",
                amount: nil,
                reset: "",
                freshness: CodexTimeText.checkedText(reading.observedAt, now: now),
                isStale: false,
                isSample: reading.isSample,
                unavailableExplanation: explanation,
                accessibilitySummary: "Weekly allowance unavailable. \(explanation)"
            )
        }
        let amount = CodexQuotaPercentFormatter.labeledText(usedPercent: used, direction: reading.direction)
        let reset = CodexTimeText.resetLine(CodexResetStatus(resetAt: reading.resetsAt, now: now), now: now)
        let freshness = CodexTimeText.checkedText(reading.observedAt, now: now)
        let stale = CodexQuotaFreshness(observedAt: reading.observedAt, ageLimit: ageLimit, refreshFailed: reading.refreshFailed)
            .isStale(at: now, resetDates: [reading.resetsAt])
        var parts = ["Weekly allowance", amount, reset, freshness]
        if reading.isSample { parts.append("Sample data") }
        if stale { parts.append("Stale") }
        return CodexiOSMatrixLabel(
            title: "Weekly allowance",
            amount: amount,
            reset: reset,
            freshness: freshness,
            isStale: stale,
            isSample: reading.isSample,
            unavailableExplanation: nil,
            accessibilitySummary: parts.joined(separator: ". ")
        )
    }
}

/// What closing the theme does to the saved preference. Closing, from the Close button or the
/// "Return to dashboard" action, always turns the theme off, so the next launch opens the dashboard.
/// A widget link to another screen only leaves the theme: the preference stays on, and the next launch
/// opens the theme again.
enum CodexiOSMatrixClosePolicy {
    static let closeAccessibilityLabel = "Close Matrix theme"
    static let closeAccessibilityHint = "Returns to the dashboard and turns the Matrix theme off. Turn it on again in Settings."

    /// The theme already shows what the subscription link asks for; the other links need the screen it covers.
    static func leavesTheme(for link: MonitoringWidgetLink) -> Bool { link != .subscription }
}

enum CodexiOSDashboardLayout {
    /// Room needed for allowances and history side by side without cramping either.
    static let minimumTwoColumnWidth: CGFloat = 900
    static let columnSpacing: CGFloat = 32
    static let singleColumnMaxWidth: CGFloat = 620

    static func usesTwoColumns(isRegularWidth: Bool, availableWidth: CGFloat) -> Bool {
        isRegularWidth && availableWidth >= minimumTwoColumnWidth
    }
}
