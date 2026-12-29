#if os(macOS)
import AppKit
import SwiftUI
import CodexMeterCore

/// Static helpers for the menu bar item. The item itself is the native status button owned by
/// `CodexStatusItemController`; there is no SwiftUI label.
enum StatusBarLabel {
    /// The most characters the menu bar title may take; longer text is cut with an ellipsis.
    static let maximumTitleLength = 24
    /// The image slot never changes size, so the title baseline stays put across states.
    static let imageSlotSize = NSSize(width: 14, height: 14)
    static let identifiableFallbackTitle = "Codexex"

    /// A shown allowance that is used up and whose reset is still to come.
    typealias AwaitedReset = (label: String, date: Date)

    /// `awaited` is only for a caller that has already asked for `awaitedResets` with the same values.
    static func makeTitle(
        snapshot: CodexSnapshot?,
        isRefreshing: Bool,
        hasError: Bool,
        displayMode: CodexMenuBarDisplayMode,
        showFiveHour: Bool,
        showWeekly: Bool,
        insights: CodexUsageInsights?,
        isSignedOut: Bool = false,
        awaited: [AwaitedReset]? = nil,
        now: Date = Date()
    ) -> String {
        guard let snapshot else {
            if isSignedOut, isRefreshing == false { return "Sign in" }
            let fiveHour = showFiveHour ? (hasError ? "5H --" : "5H …") : nil
            let weekly = showWeekly ? (hasError ? "W --" : "W …") : nil
            let title = [fiveHour, weekly].compactMap { $0 }.joined(separator: " ")
            return title.isEmpty ? identifiableFallbackTitle : title
        }

        let periods = snapshot.codexLimit?.resolvedPeriods
        let fiveHour = periods?.fiveHour
        let weekly = periods?.weekly
        let unknown = fiveHour == nil && weekly == nil ? periods?.unknown : nil

        // With nothing left, the time until the reset takes the place of the percentage.
        let awaited = awaited
            ?? awaitedResets(snapshot: snapshot, showFiveHour: showFiveHour, showWeekly: showWeekly, now: now)
        // With both periods used up, work can continue only after the later reset.
        if awaited.count > 1, let last = awaited.max(by: { $0.date < $1.date }) {
            return resetTitle(last, now: now)
        }

        // Pace follows the weekly switch and needs a current week; an old projection never stands in.
        if displayMode == .pace, awaited.isEmpty, showWeekly, weekly != nil,
           let title = paceTitle(insights: insights, weekly: weekly) {
            return title
        }

        var pieces: [String] = []

        if showFiveHour {
            if let reset = awaited.first(where: { $0.label == "5H" }) {
                pieces.append(resetTitle(reset, now: now))
            } else if let codex = fiveHour {
                pieces.append("5H \(percentText(for: codex, displayMode: displayMode))")
            } else {
                pieces.append("5H --")
            }
        }

        if showWeekly {
            if let reset = awaited.first(where: { $0.label == "W" }) {
                pieces.append(resetTitle(reset, now: now))
            } else if let codexWeek = weekly {
                pieces.append("W \(percentText(for: codexWeek, displayMode: displayMode))")
            } else {
                pieces.append("W --")
            }
        }

        if let unknown {
            // A lone reading with no established period appears once, labelled as such.
            if let reset = awaited.first { return resetTitle(reset, now: now) }
            return "Quota \(percentText(for: unknown, displayMode: displayMode))"
        }

        return pieces.isEmpty ? identifiableFallbackTitle : pieces.joined(separator: " ")
    }

    /// When the countdown in the title next changes; nil while the title shows none.
    static func nextTitleChange(awaited: [AwaitedReset], now: Date) -> Date? {
        guard let earliest = awaited.map(\.date).min(), let reset = awaited.map(\.date).max() else { return nil }
        let seconds = Int(reset.timeIntervalSince(now).rounded())
        // The units of `countdownText`: minutes, whole hours and whole days.
        let step = seconds < 10 * 3600 ? 60 : seconds < 48 * 3600 ? 3600 : 86_400
        // The title also changes when the earlier of two resets passes.
        return min(now.addingTimeInterval(TimeInterval(seconds % step + 1)), earliest.addingTimeInterval(1))
    }

    static func awaitedResets(
        snapshot: CodexSnapshot?,
        showFiveHour: Bool,
        showWeekly: Bool,
        now: Date
    ) -> [AwaitedReset] {
        guard let periods = snapshot?.codexLimit?.resolvedPeriods else { return [] }
        let windows: [(label: String, window: CodexQuotaWindow?)]
        if periods.fiveHour == nil, periods.weekly == nil {
            windows = [("Quota", periods.unknown)]
        } else {
            windows = [("5H", showFiveHour ? periods.fiveHour : nil), ("W", showWeekly ? periods.weekly : nil)]
        }
        var resets: [AwaitedReset] = []
        for (label, window) in windows {
            guard let window, window.usedPercent >= 100, let date = window.resetsAt, date > now else { continue }
            resets.append((label, date))
        }
        return resets
    }

    private static func resetTitle(_ reset: AwaitedReset, now: Date) -> String {
        "\(reset.label) resets \(countdownText(until: reset.date, now: now))"
    }

    /// The figures of `CodexTimeText.relativeDuration`, short enough for the menu bar.
    private static func countdownText(until date: Date, now: Date) -> String {
        let minutes = Int(date.timeIntervalSince(now).rounded()) / 60
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 10 { return "\(hours)h " + String(format: "%02dm", minutes % 60) }
        return hours < 48 ? "\(hours)h" : "\(hours / 24)d"
    }

    /// Bounded, never empty.
    static func boundedTitle(_ title: String, limit: Int = maximumTitleLength) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed.isEmpty == false else { return identifiableFallbackTitle }
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(max(1, limit - 1))) + "…"
    }

    /// Digits keep a fixed width so 9%, 10% and 100% do not shift the title.
    static func titleAttributes() -> [NSAttributedString.Key: Any] {
        let size = NSFont.menuBarFont(ofSize: 0).pointSize
        return [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)]
    }

    /// Always an image, always the same slot: the severity dot when a measured, current reading
    /// supports one, otherwise the gauge symbol. A running check does not change the image; the
    /// title, tooltip and dimming carry error and stale states.
    static func menuBarImage(
        hasError: Bool,
        isStale: Bool,
        severity: CodexQuotaSeverity?
    ) -> NSImage {
        if let severity, hasError == false, isStale == false {
            return severityDot(for: severity)
        }
        return gaugeImage()
    }

    /// Tooltip text with the full periods, direction, check time and reset clocks. It stays on the
    /// item until the next model change, so every time in it is a date and a clock time.
    static func tooltip(
        snapshot: CodexSnapshot?,
        direction: CodexQuotaDisplayDirection,
        displayMode: CodexMenuBarDisplayMode,
        insights: CodexUsageInsights?,
        lastUpdatedAt: Date?,
        isRefreshing: Bool,
        errorText: String?,
        isStale: Bool,
        isSignedOut: Bool,
        now: Date
    ) -> String {
        var lines = ["Codexex"]
        if let snapshot {
            let summary = PopupAllowanceSummary.make(
                snapshot: snapshot, direction: direction, now: now, upcomingText: { "resets \(absoluteTime($0))" })
            for row in summary.rows {
                lines.append("\(row.title): \(row.amountText) · \(row.resetText)")
            }
            if displayMode == .pace,
               let forecast = insights?.weeklyPace,
               forecast.evidence == .currentCycle,
               let current = forecast.currentPercent,
               let projected = forecast.projectedPercentAtReset {
                let nowText = CodexQuotaPercentFormatter.text(usedPercent: current, direction: .used)
                let later = CodexQuotaPercentFormatter.projectionText(usedPercent: projected)
                lines.append("Weekly pace: \(nowText) used, \(later) projected at reset")
            }
            if let credits = summary.credits {
                lines.append("Codex credits: \(credits.displayText)")
            }
            lines.append(checkedText(lastUpdatedAt, now: now))
        } else if isSignedOut {
            lines.append("Not signed in. Open Settings to connect.")
        } else {
            lines.append(isRefreshing ? "Checking quota…" : "No quota reading yet.")
        }
        if isRefreshing, snapshot != nil { lines.append("Checking now…") }
        if let errorText { lines.append("Last check failed: \(errorText)") }
        else if isStale { lines.append("This reading is out of date.") }
        return lines.joined(separator: "\n")
    }

    /// Weekday, date and clock time: true whenever it is read, unlike "Today" or "in 47 min".
    static func absoluteTime(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    private static func checkedText(_ observedAt: Date?, now: Date) -> String {
        guard let observedAt else { return "Not checked yet" }
        let isAheadOfClock = observedAt.timeIntervalSince(now) > CodexQuotaFreshness.futureTolerance
        return "Checked \(absoluteTime(observedAt))" + (isAheadOfClock ? " · later than this device's clock" : "")
    }

    private static func percentText(
        for window: CodexQuotaWindow,
        displayMode: CodexMenuBarDisplayMode
    ) -> String {
        window.percentText(displayMode.displayDirection)
    }

    private static func paceTitle(
        insights: CodexUsageInsights?,
        weekly: CodexQuotaWindow?
    ) -> String? {
        // A forecast without a current-cycle reading is old evidence; it never becomes a title.
        guard let forecast = insights?.weeklyPace, forecast.evidence == .currentCycle else { return nil }
        if let current = forecast.currentPercent,
           let projected = forecast.projectedPercentAtReset {
            // Latest reading (used) then the projection at reset, labelled so it is not read as the latest figure.
            let now = CodexQuotaPercentFormatter.text(usedPercent: current, direction: .used)
            let later = CodexQuotaPercentFormatter.projectionText(usedPercent: projected)
            return "W \(now)->\(later) proj."
        }
        if let weekly {
            return "W \(weekly.usedPercentText) \(forecast.confidence.label)"
        }
        return nil
    }

    /// The symbol is drawn into the slot, because its own size differs from the slot's.
    private static func gaugeImage() -> NSImage {
        let image = NSImage(size: imageSlotSize, flipped: false) { rect in
            let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            guard let symbol = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else { return false }
            let scale = min(rect.width / symbol.size.width, rect.height / symbol.size.height, 1)
            let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            symbol.draw(in: NSRect(
                x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    nonisolated(unsafe) private static var dotCache: [Int: NSImage] = [:]

    /// One cached image per severity. It draws at the backing scale of whichever screen shows it
    /// and resolves its colour per appearance, so it stays sharp across displays and appearance changes.
    private static func severityDot(for severity: CodexQuotaSeverity) -> NSImage {
        if let cached = dotCache[severity.rawValue] { return cached }
        let slot = imageSlotSize
        let image = NSImage(size: slot, flipped: false) { rect in
            let diameter: CGFloat = 8
            let dot = NSRect(
                x: rect.midX - diameter / 2,
                y: rect.midY - diameter / 2,
                width: diameter,
                height: diameter
            )
            dotNSColor(for: severity).setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        dotCache[severity.rawValue] = image
        return image
    }

    private static func dotNSColor(for severity: CodexQuotaSeverity) -> NSColor {
        // The shared tones: allowance, attention, exhausted and unconfirmed.
        switch severity {
        case .tooEarly:
            return NSColor(CodexMeterDesign.Tone.unconfirmed.color)
        case .safe:
            return NSColor(CodexMeterDesign.Tone.allowance.color)
        case .watch:
            return NSColor(CodexMeterDesign.Tone.attention.color)
        case .risk:
            return NSColor(CodexMeterDesign.Tone.exhausted.color)
        }
    }
}
#endif
