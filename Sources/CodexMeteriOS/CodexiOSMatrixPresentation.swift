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

    var state: State {
        guard displayPercent != nil else { return .unavailable }
        return direction == .used ? .used : .left
    }

    var isAvailable: Bool { displayPercent != nil }

    static func resolve(snapshot: CodexSnapshot?, showUsedQuota: Bool, error: String?, isSample: Bool) -> CodexiOSMatrixReading {
        let direction = CodexQuotaDisplayDirection(showsUsedQuota: showUsedQuota)
        let weekly = snapshot?.codexLimit?.weeklyWindow
        return CodexiOSMatrixReading(
            displayPercent: weekly.map { $0.displayPercent(direction) },
            usedPercent: weekly?.usedPercent,
            direction: direction,
            resetsAt: weekly?.resetsAt,
            observedAt: snapshot?.capturedAt,
            refreshFailed: error != nil,
            isSample: isSample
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

    static func make(_ reading: CodexiOSMatrixReading, now: Date) -> CodexiOSMatrixLabel {
        guard let used = reading.usedPercent else {
            let explanation = "No weekly reading in the last check, so there is nothing to draw. Use Return to dashboard, then Refresh. Turning the Matrix theme off is in Settings."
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
        let stale = CodexQuotaFreshness(observedAt: reading.observedAt, refreshFailed: reading.refreshFailed)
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
/// "Return to dashboard" action, always turns the theme off, so the preference always matches
/// what is on screen and the next launch opens the dashboard.
enum CodexiOSMatrixClosePolicy {
    static let turnsThemeOff = true
    static let closeAccessibilityLabel = "Close Matrix theme"
    static let closeAccessibilityHint = "Returns to the dashboard and turns the Matrix theme off. Turn it on again in Settings."
}

enum CodexiOSDeviceCopy {
    enum Idiom { case phone, pad, other }

    static func name(for idiom: Idiom) -> String {
        switch idiom {
        case .phone: "iPhone"
        case .pad: "iPad"
        case .other: "device"
        }
    }

    static func liveActivityWarning(deviceName: String) -> String {
        "Codexex uses content-free wake notifications, then refreshes directly from OpenAI on your \(deviceName). Please do not manually close it from the app switcher."
    }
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
