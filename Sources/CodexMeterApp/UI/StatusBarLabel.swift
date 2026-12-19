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

    static func makeTitle(
        snapshot: CodexSnapshot?,
        isRefreshing: Bool,
        hasError: Bool,
        displayMode: CodexMenuBarDisplayMode,
        showFiveHour: Bool,
        showWeekly: Bool,
        insights: CodexUsageInsights?
    ) -> String {
        let usesOpenAILogo = usesOpenAILogo(showFiveHour: showFiveHour, showWeekly: showWeekly)
        guard let snapshot else {
            let fiveHour = showFiveHour ? (hasError ? "5H --" : "5H …") : nil
            let weekly = showWeekly ? (hasError ? (usesOpenAILogo ? "--" : "W --") : (usesOpenAILogo ? "…" : "W …")) : nil
            return [fiveHour, weekly].compactMap { $0 }.joined(separator: " ")
        }

        let codexLimit = snapshot.codexLimit
        let fiveHour = codexLimit?.fiveHourWindow
        let weekly = codexLimit?.weeklyWindow
        let unknown = fiveHour == nil && weekly == nil ? codexLimit?.unknownPeriodWindow : nil

        if displayMode == .pace, let title = paceTitle(
            insights: insights,
            weekly: weekly,
            usesOpenAILogo: usesOpenAILogo
        ) {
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
                let percent = percentText(for: codexWeek, displayMode: displayMode)
                pieces.append(usesOpenAILogo ? percent : "W \(percent)")
            } else {
                pieces.append(usesOpenAILogo ? "--" : "W --")
            }
        }

        if let unknown {
            // A lone reading with no established period appears once, labelled as such.
            return "Quota \(percentText(for: unknown, displayMode: displayMode))"
        }

        return pieces.isEmpty ? "Codexex" : pieces.joined(separator: " ")
    }

    static func menuBarImage(
        isRefreshing: Bool,
        hasError: Bool,
        isStale: Bool,
        severity: CodexQuotaSeverity?,
        showOpenAILogo: Bool = false
    ) -> NSImage? {
        if isRefreshing {
            return NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        }
        if hasError {
            let image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            image?.isTemplate = true
            return image
        }
        if isStale {
            let image = NSImage(systemSymbolName: "clock.badge.exclamationmark", accessibilityDescription: nil)
            image?.isTemplate = true
            return image
        }
        if showOpenAILogo {
            return openAILogoImage()
        }
        guard let severity else { return nil }
        let size = NSSize(width: 8, height: 8)
        let image = NSImage(size: size)
        image.lockFocus()
        dotNSColor(for: severity).setFill()
        NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    static func usesOpenAILogo(showFiveHour: Bool, showWeekly: Bool) -> Bool {
        showFiveHour == false && showWeekly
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
        weekly: CodexQuotaWindow?,
        usesOpenAILogo: Bool
    ) -> String? {
        let prefix = usesOpenAILogo ? "" : "W "
        guard let forecast = insights?.weeklyPace else { return nil }
        if let current = forecast.currentPercent,
           let projected = forecast.projectedPercentAtReset {
            // Latest reading (used) then the projection at reset, labelled so it is not read as the latest figure.
            let now = CodexQuotaPercentFormatter.text(usedPercent: current, direction: .used)
            let later = CodexQuotaPercentFormatter.text(usedPercent: projected, direction: .used)
            return "\(prefix)\(now)->\(later) proj."
        }
        if let weekly {
            return "\(prefix)\(weekly.usedPercentText) \(forecast.confidence.label)"
        }
        return forecast.confidence.label
    }

    private static func openAILogoImage() -> NSImage? {
        guard let source = NSImage(named: NSImage.Name("OpenAILogo")),
              let image = source.copy() as? NSImage else {
            return nil
        }
        image.size = NSSize(width: 14, height: 14)
        image.isTemplate = true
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
