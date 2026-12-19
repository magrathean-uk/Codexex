import Foundation
import CoreGraphics
import SwiftUI
import CodexMeterCore

enum PopupLimitCardStyle: Equatable {
    case hero
    case standard

    init(_ style: CodexQuotaPresentationStyle) {
        switch style {
        case .hero:
            self = .hero
        case .standard:
            self = .standard
        }
    }
}

struct PopupLimitPresentation: Equatable, Identifiable {
    let limit: CodexLimit
    let style: PopupLimitCardStyle
    let visibleCredits: CodexCredits?

    var id: String { limit.id }
}

enum PopupSummaryAction: Equatable {
    case openSettings
    case refresh
    case useSampleData

    var title: String {
        switch self {
        case .openSettings:
            return "Open Settings"
        case .refresh:
            return "Refresh"
        case .useSampleData:
            return "Use Sample Data"
        }
    }

    var systemImage: String {
        switch self {
        case .openSettings:
            return "slider.horizontal.3"
        case .refresh:
            return "arrow.clockwise"
        case .useSampleData:
            return "wand.and.stars"
        }
    }
}

enum CodexQuotaSeverity: Int, Equatable {
    case tooEarly = 0
    case safe = 1
    case watch = 2
    case risk = 3

    var title: String {
        switch self {
        case .tooEarly:
            return "Too early"
        case .safe:
            return "Safe"
        case .watch:
            return "Watch"
        case .risk:
            return "Risk"
        }
    }

    var color: Color {
        switch self {
        case .tooEarly:
            return .secondary
        case .safe:
            return .green
        case .watch:
            return .orange
        case .risk:
            return .red
        }
    }

    static func from(_ tone: CodexUsageForecast.Tone) -> CodexQuotaSeverity {
        switch tone {
        case .safe:
            return .safe
        case .caution:
            return .watch
        case .danger:
            return .risk
        }
    }

    static func from(_ tone: CodexUsageInsightTone) -> CodexQuotaSeverity {
        switch tone {
        case .safe:
            return .safe
        case .caution:
            return .watch
        case .danger:
            return .risk
        }
    }
}

struct PopupSummaryPresentation: Equatable {
    let severity: CodexQuotaSeverity
    let title: String
    let message: String
    let supportingLabel: String
    let supportingValue: String
    let supportingDetail: String?
    let action: PopupSummaryAction?
}

enum PopupPresentation {
    static func shouldShowFiveHour(for limit: CodexLimit, userEnabled: Bool) -> Bool {
        userEnabled
    }

    /// The latest measured value with its direction ("91% used"). A forecast is never the legend.
    static func historyLegendValue(for forecast: CodexUsageForecast) -> String {
        guard let currentPercent = forecast.currentPercent else {
            return forecast.confidence.label
        }
        return CodexQuotaPercentFormatter.labeledText(usedPercent: currentPercent, direction: .used)
    }

    /// "latest 47% used · daily peak 83%" for one plotted series; nil without a plotted point.
    static func historySeriesLegend(latest: CodexUsageHistoryPoint?, peak: Double?) -> String? {
        guard let latest else { return nil }
        let latestText = "latest \(CodexQuotaPercentFormatter.labeledText(usedPercent: latest.usedPercent, direction: .used))"
        guard let peak, peak > latest.usedPercent else { return latestText }
        return "\(latestText) · daily peak \(CodexQuotaPercentFormatter.text(usedPercent: peak, direction: .used))"
    }

    /// Copy for the history header: a short headline, then one detail line that sits apart from
    /// the mode selector.
    static func historyForecast(
        _ forecast: CodexUsageForecast,
        availability: CodexHistoryAvailability,
        now: Date,
        timeZone: TimeZone = .autoupdatingCurrent,
        showPaceDetail: Bool = true
    ) -> PopupHistoryForecastPresentation {
        switch availability {
        case .unavailable:
            return PopupHistoryForecastPresentation(
                headline: "History unavailable",
                detail: availability.explanation,
                showsProjection: false
            )
        case .firstUse:
            return PopupHistoryForecastPresentation(
                headline: "First readings",
                detail: availability.explanation,
                showsProjection: false
            )
        case .learning:
            return PopupHistoryForecastPresentation(
                headline: forecast.message,
                detail: forecast.detail ?? availability.explanation,
                showsProjection: false
            )
        case .olderEstimate:
            let headline = forecast.evidence == .noCurrentCycle ? "No reading this cycle yet" : forecast.message
            let sentence = forecast.likelyUseSentence(now: now, timeZone: timeZone)
            return PopupHistoryForecastPresentation(
                headline: headline,
                detail: [sentence.map(capitalized), availability.explanation].compactMap { $0 }.joined(separator: " · "),
                showsProjection: false
            )
        case .supportedEstimate:
            if forecast.isMeasuredZeroPressure {
                return PopupHistoryForecastPresentation(headline: "No pressure", detail: nil, showsProjection: false)
            }
            var parts: [String] = []
            if let sentence = forecast.likelyUseSentence(now: now, timeZone: timeZone) {
                parts.append(capitalized(sentence))
            }
            if showPaceDetail, let pace = paceDetail(forecast) { parts.append(pace) }
            return PopupHistoryForecastPresentation(
                headline: forecast.message,
                detail: parts.isEmpty ? nil : parts.joined(separator: " · "),
                showsProjection: forecast.currentPercent != nil
            )
        }
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The pace part of a forecast detail without its sample counts or method names.
    private static func paceDetail(_ forecast: CodexUsageForecast) -> String? {
        guard let detail = forecast.detail else { return nil }
        let parts = detail
            .components(separatedBy: " · ")
            .filter { part in
                part != forecast.confidence.label
                    && part.hasSuffix("samples") == false
                    && part.hasSuffix("cycles") == false
                    && part.hasPrefix("Pattern matched") == false
                    && part.hasPrefix("Range from") == false
            }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func summary(
        snapshot: CodexSnapshot?,
        insights: CodexUsageInsights?,
        previewModeEnabled: Bool,
        hasRefreshIssue: Bool,
        showFiveHour: Bool
    ) -> PopupSummaryPresentation? {
        guard snapshot != nil, let insights else { return nil }

        let weekly = insights.weeklyPace
        // Refresh belongs to the pinned footer. Keeping one owner prevents
        // duplicate recovery actions when a stale snapshot also has an error.
        let refreshAction: PopupSummaryAction? = nil

        if weekly.confidence == .tooEarly || weekly.confidence == .learning {
            return PopupSummaryPresentation(
                severity: .tooEarly,
                title: CodexQuotaSeverity.tooEarly.title,
                message: weekly.confidence == .tooEarly
                    ? "Not enough cycle data yet."
                    : "Still learning this cycle.",
                supportingLabel: "Weekly pace",
                supportingValue: weekly.message,
                supportingDetail: weekly.detail,
                action: refreshAction
            )
        }

        // A forecast with no current-cycle evidence is caution-toned; it never raises a severity.
        let weeklySeverity: CodexQuotaSeverity = weekly.evidence == .currentCycle
            ? CodexQuotaSeverity.from(weekly.tone)
            : .tooEarly
        let fiveHourSeverity = showFiveHour
            ? CodexQuotaSeverity.from(insights.fiveHourPressure.tone)
            : .tooEarly
        let severity = fiveHourSeverity.rawValue > weeklySeverity.rawValue
            ? fiveHourSeverity
            : weeklySeverity
        let usesFiveHourPressure = fiveHourSeverity.rawValue > weeklySeverity.rawValue

        let weeklySupport = weeklySupporting(forecast: weekly)

        switch severity {
        case .safe:
            return PopupSummaryPresentation(
                severity: .safe,
                title: CodexQuotaSeverity.safe.title,
                message: "You are on track for this cycle.",
                supportingLabel: weeklySupport.label,
                supportingValue: weeklySupport.value,
                supportingDetail: weeklySupport.detail,
                action: previewModeEnabled ? nil : refreshAction
            )
        case .watch:
            return PopupSummaryPresentation(
                severity: .watch,
                title: CodexQuotaSeverity.watch.title,
                message: usesFiveHourPressure
                    ? "Short-term pressure is building."
                    : "Usage is rising faster than planned.",
                supportingLabel: usesFiveHourPressure ? insights.fiveHourPressure.title : weeklySupport.label,
                supportingValue: usesFiveHourPressure ? insights.fiveHourPressure.message : weeklySupport.value,
                supportingDetail: usesFiveHourPressure
                    ? insights.fiveHourPressure.detail
                    : weeklySupport.detail,
                action: previewModeEnabled ? nil : refreshAction
            )
        case .risk:
            return PopupSummaryPresentation(
                severity: .risk,
                title: CodexQuotaSeverity.risk.title,
                message: usesFiveHourPressure
                    ? "Short-term pressure is unusually high."
                    : "You are likely to hit the weekly limit.",
                supportingLabel: usesFiveHourPressure ? insights.fiveHourPressure.title : weeklySupport.label,
                supportingValue: usesFiveHourPressure ? insights.fiveHourPressure.message : weeklySupport.value,
                supportingDetail: usesFiveHourPressure
                    ? insights.fiveHourPressure.detail
                    : weeklySupport.detail,
                action: previewModeEnabled ? nil : refreshAction
            )
        case .tooEarly:
            return nil
        }
    }

    static func historyBarRect(
        usedPercent: Double,
        index: Int,
        count: Int,
        size: CGSize
    ) -> CGRect {
        guard count > 0, size.width > 0, size.height > 0 else {
            return .zero
        }

        let preferredSpacing: CGFloat = count > 18 ? 4 : 5
        let minimumReadableBarWidth: CGFloat = 3
        let availableSpacing = size.width - (minimumReadableBarWidth * CGFloat(count))
        let spacing = count > 1
            ? min(preferredSpacing, max(0, availableSpacing / CGFloat(count - 1)))
            : 0
        let totalSpacing = spacing * CGFloat(max(count - 1, 0))
        let barWidth = max(0, (size.width - totalSpacing) / CGFloat(count))
        let clamped = min(max(usedPercent, 0), 100)
        // A measured zero sits on the baseline with no height; any positive value stays visible.
        let barHeight = clamped > 0 ? max(2, size.height * CGFloat(clamped / 100)) : 0
        let x = CGFloat(index) * (barWidth + spacing)
        let width = max(0, min(barWidth, size.width - x))

        return CGRect(
            x: x,
            y: size.height - barHeight,
            width: width,
            height: barHeight
        )
    }

    static func orderedLimits(_ limits: [CodexLimit]) -> [CodexLimit] {
        CodexQuotaPresentationRules.orderedLimits(limits)
    }

    static func presentation(for limit: CodexLimit) -> PopupLimitPresentation {
        let decision = CodexQuotaPresentationRules.presentation(for: limit)
        return PopupLimitPresentation(
            limit: limit,
            style: PopupLimitCardStyle(decision.style),
            visibleCredits: decision.visibleCredits
        )
    }

    static func visibleWindowRows(
        for limit: CodexLimit,
        includeInactive: Bool = false,
        showFiveHour: Bool
    ) -> [(title: String, window: CodexQuotaWindow)] {
        let periods = limit.resolvedPeriods
        let rows: [(title: String, window: CodexQuotaWindow)] = [
            showFiveHour ? periods.fiveHour.map { ("5H", $0) } : nil,
            periods.weekly.map { ("Weekly", $0) },
            periods.unknown.map { ("Allowance", $0) }
        ].compactMap { $0 }

        guard includeInactive == false else { return rows }
        let activeRows = rows.filter { $0.1.clampedUsedPercent >= 0.5 }
        return activeRows.isEmpty ? rows.prefix(1).map { $0 } : activeRows
    }

    static func headlineWindow(
        for limit: CodexLimit,
        showFiveHour: Bool
    ) -> CodexQuotaWindow? {
        visibleWindowRows(
            for: limit,
            includeInactive: true,
            showFiveHour: showFiveHour
        )
        .map(\.window)
        .min { lhs, rhs in
            lhs.remainingPercent < rhs.remainingPercent
        }
    }

    static func visibleHistorySeries(showFiveHour: Bool) -> [CodexUsageHistorySeries] {
        showFiveHour ? [.fiveHour, .weekly] : [.weekly]
    }

    static func quotaRemainingText(for window: CodexQuotaWindow) -> String {
        window.remainingPercentText
    }

    static func quotaRemainingProgress(for window: CodexQuotaWindow) -> Double {
        window.remainingPercent / 100
    }

    static func isIdle(_ limit: CodexLimit) -> Bool {
        CodexQuotaPresentationRules.isIdle(limit)
    }

    private static func weeklySupporting(
        forecast: CodexUsageForecast
    ) -> (label: String, value: String, detail: String?) {
        return (
            label: "Weekly forecast",
            value: summaryForecastValue(forecast),
            detail: summaryForecastDetail(forecast)
        )
    }

    private static func summaryForecastValue(_ forecast: CodexUsageForecast) -> String {
        switch forecast.confidence {
        case .tooEarly, .learning, .estimatedFromHistory:
            return forecast.message
        case .patternMatched:
            return "Pattern matched"
        case .machineLearned:
            return "Range from past cycles"
        case .stable:
            return "Stable"
        case .volatile:
            return "Volatile"
        }
    }

    private static func summaryForecastDetail(_ forecast: CodexUsageForecast) -> String? {
        switch forecast.confidence {
        case .tooEarly, .learning:
            return forecast.detail
        case .estimatedFromHistory:
            return "Based on history"
        case .patternMatched, .machineLearned, .stable, .volatile:
            guard let projected = forecast.projectedPercentAtReset else {
                return nil
            }
            guard let range = rangeSummary(for: forecast) else {
                return "\(CodexQuotaPercentFormatter.text(usedPercent: projected, direction: .used)) projected by reset"
            }
            return "\(CodexQuotaPercentFormatter.text(usedPercent: projected, direction: .used)) projected by reset · \(range)"
        }
    }

    private static func rangeSummary(for forecast: CodexUsageForecast) -> String? {
        guard let lower = forecast.likelyLowerPercent,
              let upper = forecast.likelyUpperPercent,
              upper - lower >= 2 else {
            return nil
        }
        return "likely \(Int(lower.rounded()))-\(Int(upper.rounded()))%"
    }

}


struct PopupHistoryForecastPresentation: Equatable {
    let headline: String
    let detail: String?
    /// Whether the latest-versus-projected bar belongs under the header.
    let showsProjection: Bool
}

/// Plot geometry for one chart: every x comes from a real date in the shared domain and every y
/// from a percentage, so the Mac popup and the iOS chart place the same data identically.
struct HistoryPlotGeometry: Equatable {
    /// Gaps longer than this between two readings are drawn as a break, not a connecting line.
    static let maximumConnectedGap: TimeInterval = 1.5 * 86_400

    let domain: CodexHistoryDateDomain
    let plot: CGRect

    init(domain: CodexHistoryDateDomain, size: CGSize, inset: CGFloat = 3) {
        self.domain = domain
        self.plot = CGRect(
            x: inset,
            y: inset,
            width: max(0, size.width - inset * 2),
            height: max(0, size.height - inset * 2)
        )
    }

    func x(for date: Date) -> CGFloat {
        plot.minX + plot.width * CGFloat(domain.fraction(for: date))
    }

    func y(forPercent percent: Double) -> CGFloat {
        let clamped = min(max(percent, 0), 100)
        return plot.maxY - plot.height * CGFloat(clamped / 100)
    }

    /// A bar centred on its date. Zero has no height; it is marked separately on the baseline.
    func barRect(usedPercent: Double, date: Date) -> CGRect {
        let clamped = min(max(usedPercent, 0), 100)
        let dayWidth = plot.width * CGFloat(domain.dayFraction)
        let width = min(max(dayWidth * 0.62, 2), 10)
        let height = clamped > 0 ? max(2, plot.height * CGFloat(clamped / 100)) : 0
        let centre = x(for: date)
        let minX = min(max(centre - width / 2, plot.minX), max(plot.minX, plot.maxX - width))
        return CGRect(x: minX, y: plot.maxY - height, width: width, height: height)
    }

    /// Runs of points close enough in time to connect. A run of one is drawn as a dot.
    static func connectedRuns(_ points: [CodexUsageHistoryPoint]) -> [[CodexUsageHistoryPoint]] {
        var runs: [[CodexUsageHistoryPoint]] = []
        for point in points.sorted(by: { $0.date < $1.date }) {
            if let last = runs.last?.last, point.date.timeIntervalSince(last.date) <= maximumConnectedGap {
                runs[runs.count - 1].append(point)
            } else {
                runs.append([point])
            }
        }
        return runs
    }
}

enum HistoryPlotRenderer {
    struct Style {
        var weeklyColor: Color
        var fiveHourColor: Color
        var gridColor: Color
        var lineWidth: CGFloat = 1.8
    }

    static func draw(
        in context: inout GraphicsContext,
        size: CGSize,
        chart: CodexHistoryChart,
        style: Style
    ) {
        guard size.width > 0, size.height > 0 else { return }
        let geometry = HistoryPlotGeometry(domain: chart.domain, size: size)

        for ratio in [0.0, 50, 100] {
            var path = Path()
            let y = geometry.y(forPercent: ratio)
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(path, with: .color(style.gridColor), style: StrokeStyle(lineWidth: 1))
        }

        for point in chart.fiveHourPoints {
            let rect = geometry.barRect(usedPercent: point.usedPercent, date: point.date)
            if rect.height > 0 {
                context.fill(Path(roundedRect: rect, cornerRadius: min(2.5, rect.width / 2)), with: .color(style.fiveHourColor))
            } else {
                dot(in: &context, at: CGPoint(x: rect.midX, y: geometry.plot.maxY), radius: 1.6, color: style.fiveHourColor)
            }
        }

        for run in HistoryPlotGeometry.connectedRuns(chart.weeklyPoints) {
            let positions = run.map { CGPoint(x: geometry.x(for: $0.date), y: geometry.y(forPercent: $0.usedPercent)) }
            if positions.count == 1, let only = positions.first {
                dot(in: &context, at: only, radius: 2.8, color: style.weeklyColor)
                continue
            }
            var path = Path()
            path.move(to: positions[0])
            for position in positions.dropFirst() { path.addLine(to: position) }
            context.stroke(
                path,
                with: .color(style.weeklyColor),
                style: StrokeStyle(lineWidth: style.lineWidth, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private static func dot(in context: inout GraphicsContext, at point: CGPoint, radius: CGFloat, color: Color) {
        context.fill(
            Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(color)
        )
    }
}
