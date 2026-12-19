#if os(macOS)
import AppKit
import SwiftUI
import CodexMeterCore

struct StatusBarLabel: View {
    let snapshot: CodexSnapshot?
    let isRefreshing: Bool
    let hasError: Bool
    let severity: CodexQuotaSeverity?
    let displayMode: CodexMenuBarDisplayMode
    let insights: CodexUsageInsights?

    var body: some View {
        HStack(spacing: 6) {
            Text(labelText)
                .font(.system(size: 12, weight: .medium))

            if isRefreshing {
                ProgressView()
                    .controlSize(.small)
            } else if hasError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
            } else if let severity {
                Circle()
                    .fill(Self.dotColor(for: severity))
                    .frame(width: 7, height: 7)
            }
        }
        .padding(.horizontal, 2)
    }

    /// The most characters the menu bar title may take; longer text is cut with an ellipsis.
    static let maximumTitleLength = 24
    /// The image slot never changes size, so the title baseline stays put across states.
    static let imageSlotSize = NSSize(width: 14, height: 14)
    static let identifiableFallbackTitle = "Codexex"

    static func makeTitle(
        snapshot: CodexSnapshot?,
        isRefreshing: Bool,
        hasError: Bool,
        displayMode: CodexMenuBarDisplayMode,
        showFiveHour: Bool,
        showWeekly: Bool,
        insights: CodexUsageInsights?,
        isSignedOut: Bool = false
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
        let unknown = fiveHour == nil && weekly == nil ? snapshot.codexLimit?.unknownPeriodWindow : nil

        // Pace follows the weekly switch and needs a current week; an old projection never stands in.
        if displayMode == .pace, showWeekly, weekly != nil,
           let title = paceTitle(insights: insights, weekly: weekly) {
            return title
        }

        var pieces: [String] = []

        if showFiveHour {
            if let codex = fiveHour {
                pieces.append("5H \(percentText(for: codex, displayMode: displayMode))")
            } else {
                pieces.append("5H --")
            }
        }

        if showWeekly {
            if let codexWeek = weekly {
                pieces.append("W \(percentText(for: codexWeek, displayMode: displayMode))")
            } else {
                pieces.append("W --")
            }
        }

        if let unknown {
            // A lone reading with no established period appears once, labelled as such.
            return "Quota \(percentText(for: unknown, displayMode: displayMode))"
        }

        return pieces.isEmpty ? identifiableFallbackTitle : pieces.joined(separator: " ")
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
    /// supports one, otherwise the logo, and a template symbol when the artwork is missing.
    /// Refreshing, error and stale states are carried by the title, tooltip and dimming instead
    /// of replacing the logo.
    static func menuBarImage(
        isRefreshing: Bool,
        hasError: Bool,
        isStale: Bool,
        severity: CodexQuotaSeverity?,
        showOpenAILogo: Bool = true,
        logo: NSImage? = openAILogoImage()
    ) -> NSImage {
        if let severity, isRefreshing == false, hasError == false, isStale == false {
            return severityDot(for: severity)
        }
        return logo ?? fallbackSymbolImage()
    }

    static func usesOpenAILogo(showFiveHour: Bool, showWeekly: Bool) -> Bool {
        showFiveHour == false && showWeekly
    }

    /// Tooltip text with the full periods, direction, check time and reset clocks.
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
            let summary = PopupAllowanceSummary.make(snapshot: snapshot, direction: direction, now: now)
            for row in summary.rows {
                lines.append("\(row.title): \(row.amountText) · resets \(row.resetText)")
            }
            if displayMode == .pace,
               let forecast = insights?.weeklyPace,
               forecast.evidence == .currentCycle,
               let current = forecast.currentPercent,
               let projected = forecast.projectedPercentAtReset {
                let nowText = CodexQuotaPercentFormatter.text(usedPercent: current, direction: .used)
                let later = CodexQuotaPercentFormatter.text(usedPercent: projected, direction: .used)
                lines.append("Weekly pace: \(nowText) used now, \(later) projected at reset")
            }
            if let credits = summary.credits {
                lines.append("Codex credits: \(credits.displayText)")
            }
            lines.append(CodexTimeText.checkedText(lastUpdatedAt, now: now))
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

    private var labelText: String {
        Self.makeTitle(
            snapshot: snapshot,
            isRefreshing: isRefreshing,
            hasError: hasError,
            displayMode: displayMode,
            showFiveHour: true,
            showWeekly: true,
            insights: insights
        )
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
            let later = CodexQuotaPercentFormatter.text(usedPercent: projected, direction: .used)
            return "W \(now)->\(later) proj."
        }
        if let weekly {
            return "W \(weekly.usedPercentText) \(forecast.confidence.label)"
        }
        return nil
    }

    static func openAILogoImage() -> NSImage? {
        guard let source = NSImage(named: NSImage.Name("OpenAILogo")),
              let image = source.copy() as? NSImage else {
            return nil
        }
        image.size = imageSlotSize
        image.isTemplate = true
        return image
    }

    private static func fallbackSymbolImage() -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        let symbol = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "Codexex")?
            .withSymbolConfiguration(configuration)
        let image = symbol ?? NSImage(size: imageSlotSize)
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

    private static func dotColor(for severity: CodexQuotaSeverity) -> Color {
        Color(nsColor: dotNSColor(for: severity))
    }

    private static func dotNSColor(for severity: CodexQuotaSeverity) -> NSColor {
        switch severity {
        case .tooEarly:
            return .systemGray
        case .safe:
            return .systemGreen
        case .watch:
            return .systemYellow
        case .risk:
            return .systemRed
        }
    }
}
#endif
