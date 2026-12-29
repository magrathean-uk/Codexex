#if os(macOS)
import SwiftUI
import CodexMeterCore

struct UsageHistoryCardView: View {
    let samples: [CodexUsageHistorySample]
    let historyMode: PopupHistoryMode
    let showFiveHour: Bool
    /// Set when history could not be read or saved; the quota above is unaffected.
    let historyFailure: String?
    /// The active account's current weekly reset, when the caller has it. Stored readings of a
    /// different (older) cycle never drive the pace line.
    let expectedResetAt: Date?
    /// Stored readings that name no account; they are never part of `samples`.
    let unassignedCount: Int
    let onHistoryModeChange: (PopupHistoryMode) -> Void

    // Prepared once per history change; only the selected mode is derived.
    @State private var cache = CodexHistoryViewCache()

    init(
        samples: [CodexUsageHistorySample],
        historyMode: PopupHistoryMode,
        showFiveHour: Bool,
        historyFailure: String? = nil,
        expectedResetAt: Date? = nil,
        unassignedCount: Int = 0,
        onHistoryModeChange: @escaping (PopupHistoryMode) -> Void
    ) {
        self.samples = samples
        self.historyMode = historyMode
        self.showFiveHour = PopupPresentation.visibleHistorySeries(showFiveHour: showFiveHour).contains(.fiveHour)
        self.historyFailure = historyFailure
        self.expectedResetAt = expectedResetAt
        self.unassignedCount = unassignedCount
        self.onHistoryModeChange = onHistoryModeChange
    }

    var body: some View {
        let now = Date()
        let model = cache.view(
            CodexHistoryViewCache.Inputs(
                samples: samples,
                accountScope: samples.last?.accountScope,
                mode: historyMode.analyticsMode,
                showFiveHour: showFiveHour,
                expectedResetAt: expectedResetAt,
                now: now
            )
        )
        PopupPlainSection {
            VStack(alignment: .leading, spacing: 6) {
                forecastSummary(model, now: now)
                contentSection(model, now: now)
                if unassignedCount > 0 {
                    Text("Earlier readings were recorded before accounts were kept apart and are not shown. They are deleted after 90 days.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mac.popup.history.unassigned")
                }
            }
        }
    }

    private var weeklySeriesColor: Color {
        CodexMeterDesign.Series.weekly.color
    }

    private func forecastSummary(_ model: CodexHistoryViewModel, now: Date) -> some View {
        let forecast = model.weeklyForecast
        let availability = model.availability(failure: historyFailure)
        let presentation = PopupPresentation.historyForecast(
            forecast,
            availability: availability,
            hasUnassignedReadings: unassignedCount > 0,
            now: now
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Pace")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.secondary)
                    .textCase(.uppercase)

                Text(presentation.headline)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(headlineColor(forecast, availability: availability))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 6)

                PopupHistoryModeSelector(
                    historyMode: historyMode,
                    onHistoryModeChange: onHistoryModeChange
                )
            }
            .lineLimit(1)

            // Detail sits on its own line so the mode selector never squeezes it.
            if let detail = presentation.detail {
                Text(detail)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mac.popup.history.forecastDetail")
            }

            if presentation.showsProjection,
               historyMode != .dailyPeaks,
               let current = forecast.currentPercent,
               let projected = forecast.projectedPercentAtReset {
                ForecastUsageBar(
                    currentPercent: current,
                    projectedPercent: projected
                )

                Text("Latest \(CodexQuotaPercentFormatter.labeledText(usedPercent: current, direction: .used)) · \(CodexQuotaPercentFormatter.projectedText(projectedUsedPercent: projected)) at reset")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func headlineColor(_ forecast: CodexUsageForecast, availability: CodexHistoryAvailability) -> Color {
        guard availability == .supportedEstimate else { return Color.primary.opacity(0.84) }
        switch forecast.confidence {
        case .tooEarly, .learning, .estimatedFromHistory:
            return Color.primary.opacity(0.84)
        case .patternMatched, .machineLearned, .stable, .volatile:
            return forecast.tone.color.opacity(0.95)
        }
    }

    @ViewBuilder
    private func contentSection(_ model: CodexHistoryViewModel, now: Date) -> some View {
        let chart = model.chart
        VStack(alignment: .leading, spacing: 6) {
            MiniUsageHistoryGraph(
                chart: chart,
                weeklyColor: weeklySeriesColor
            )

            switch model.mode {
            case .dailyPeaks:
                VStack(alignment: .leading, spacing: 2) {
                    if showFiveHour,
                       let text = PopupPresentation.historySeriesLegend(latest: chart.latestFiveHour, peak: chart.fiveHourPeak) {
                        legendItem(label: "5H", value: text, color: CodexMeterDesign.Series.fiveHour.color)
                    }
                    legendItem(
                        label: "Weekly",
                        value: PopupPresentation.historySeriesLegend(latest: chart.latestWeekly, peak: chart.weeklyPeak)
                            ?? "no readings in the last 30 days",
                        color: weeklySeriesColor
                    )
                }
            case .cycle:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { cycleChips(model, now: now) }
                    VStack(alignment: .leading, spacing: 2) { cycleChips(model, now: now) }
                }
            case .monthly:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { monthlyChips(model) }
                    VStack(alignment: .leading, spacing: 2) { monthlyChips(model) }
                }
            }
        }
    }

    @ViewBuilder
    private func cycleChips(_ model: CodexHistoryViewModel, now: Date) -> some View {
        let forecast = model.weeklyForecast
        if let range = likelyRangeChipValue(for: forecast) {
            cycleChip(label: "Likely", value: "\(range) by reset")
        }
        if let latest = model.chart.latestWeekly {
            cycleChip(
                label: "Latest",
                value: "\(CodexQuotaPercentFormatter.labeledText(usedPercent: latest.usedPercent, direction: .used)) · \(CodexTimeText.dayAndClock(latest.date, now: now))"
            )
        }
        cycleChip(label: "Data", value: "\(model.chart.weeklyPoints.count) readings")
        if let resetAt = forecast.resetAt {
            cycleChip(label: "Reset", value: resetChipValue(for: resetAt))
        }
    }

    @ViewBuilder
    private func monthlyChips(_ model: CodexHistoryViewModel) -> some View {
        if let monthlyHistory = model.monthly {
            cycleChip(label: "Highest day", value: CodexQuotaPercentFormatter.labeledText(usedPercent: monthlyHistory.peakPercent, direction: .used))
            cycleChip(label: "Avg daily peak", value: CodexQuotaPercentFormatter.text(usedPercent: monthlyHistory.averageDailyPeakPercent, direction: .used))
            cycleChip(label: "Observed", value: "\(monthlyHistory.dayCount) of 30 days")
        } else {
            cycleChip(label: "Data", value: "No weekly readings in 30 days")
        }
    }

    private func likelyRangeChipValue(for forecast: CodexUsageForecast) -> String? {
        guard forecast.evidence == .currentCycle,
              forecast.isMeasuredZeroPressure == false,
              let lower = forecast.likelyLowerPercent,
              let upper = forecast.likelyUpperPercent,
              upper - lower >= 2 else {
            return nil
        }
        return "\(Int(lower.rounded()))-\(Int(upper.rounded()))%"
    }

    private func legendItem(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)

            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)

            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .frame(minHeight: 16)
    }

    private func cycleChip(label: String, value: String) -> some View {
        HStack(spacing: 3) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)

            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .allowsTightening(true)
        }
        .frame(height: 16, alignment: .leading)
    }

    private func resetChipValue(for resetAt: Date) -> String {
        let text = CodexFormatting.relativeResetText(now: Date(), resetAt: resetAt)
        let prefix = "resets "
        if text.hasPrefix(prefix) {
            return String(text.dropFirst(prefix.count))
        }
        return text
    }
}

struct PopupHistoryModeSelector: View {
    let historyMode: PopupHistoryMode
    let onHistoryModeChange: (PopupHistoryMode) -> Void

    var body: some View {
        Menu {
            ForEach(PopupHistoryMode.allCases, id: \.self) { mode in
                Button {
                    onHistoryModeChange(mode)
                } label: {
                    if mode == historyMode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
                .accessibilityLabel(mode.title)
                .accessibilityValue(mode == historyMode ? "Selected" : "")
            }
        } label: {
            Text("View: \(historyMode.popupCompactTitle)")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(CodexTheme.actionTint)
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("History mode")
        .accessibilityValue(historyMode.title)
    }
}

private extension PopupHistoryMode {
    var popupCompactTitle: String {
        switch self {
        case .dailyPeaks:
            return "Peaks"
        case .thisCycle:
            return "Cycle"
        case .monthly:
            return "Month"
        }
    }
}

private extension PopupHistoryMode {
    var analyticsMode: CodexHistoryViewMode {
        switch self {
        case .dailyPeaks: .dailyPeaks
        case .thisCycle: .cycle
        case .monthly: .monthly
        }
    }
}

private struct MiniUsageHistoryGraph: View {
    let chart: CodexHistoryChart
    let weeklyColor: Color

    private var calendar: Calendar { .autoupdatingCurrent }

    var body: some View {
        let ticks = chart.domain.ticks(maxCount: 3, calendar: calendar)
        VStack(spacing: 2) {
            Canvas { context, size in
                HistoryPlotRenderer.draw(
                    in: &context,
                    size: size,
                    chart: chart,
                    style: HistoryPlotRenderer.Style(
                        weeklyColor: weeklyColor.opacity(0.9),
                        fiveHourColor: CodexMeterDesign.Series.fiveHour.color,
                        gridColor: CodexTheme.hairline
                    )
                )
            }
            .frame(height: GlassTokens.historyGraphHeight - 12)
            .allowsHitTesting(false)

            GeometryReader { proxy in
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                    Text(tick.label)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .position(
                            x: min(max(proxy.size.width * CGFloat(tick.fraction), 18), max(18, proxy.size.width - 18)),
                            y: proxy.size.height / 2
                        )
                }
            }
            .frame(height: 12)
        }
        .frame(height: GlassTokens.historyGraphHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            PopupUsageHistoryAccessibility.graphAccessibilityLabel(
                fiveHourPoints: chart.fiveHourPoints,
                weeklyPoints: chart.weeklyPoints
            )
        )
        .accessibilityValue(
            PopupUsageHistoryAccessibility.graphAccessibilityValue(chart: chart, calendar: calendar)
        )
        .accessibilityIdentifier("mac.popup.history.graph")
    }
}

enum PopupUsageHistoryAccessibility {
    static func graphAccessibilityLabel(
        fiveHourPoints: [CodexUsageHistoryPoint],
        weeklyPoints: [CodexUsageHistoryPoint]
    ) -> String {
        fiveHourPoints.isEmpty ? "Weekly usage history" : "5-hour and weekly usage history"
    }

    static func graphAccessibilityValue(
        chart: CodexHistoryChart,
        calendar: Calendar,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let range = spokenRange(of: chart.domain, calendar: calendar, locale: locale)
        let summaries = [
            seriesSummary(name: "5-hour", latest: chart.latestFiveHour, peak: chart.fiveHourPeak),
            seriesSummary(name: "Weekly", latest: chart.latestWeekly, peak: chart.weeklyPeak)
        ].compactMap { $0 }

        guard summaries.isEmpty == false else {
            return "\(range). No usage data."
        }

        return ([range] + summaries).joined(separator: ". ") + "."
    }

    /// The first and last day of the chart, whatever the drawn axis has room for.
    private static func spokenRange(of domain: CodexHistoryDateDomain, calendar: Calendar, locale: Locale) -> String {
        // A day domain ends at the midnight after its last day. A cycle ends on the day it resets.
        let lastDay = domain.bucket == .day ? domain.end.addingTimeInterval(-1) : domain.end
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        // A weekly cycle starts and ends on the same weekday, so the range names dates.
        formatter.setLocalizedDateFormatFromTemplate("d MMM")
        return "\(formatter.string(from: domain.start)) to \(formatter.string(from: lastDay))"
    }

    private static func seriesSummary(name: String, latest: CodexUsageHistoryPoint?, peak: Double?) -> String? {
        guard let latest, let peak else { return nil }
        return "\(name) latest \(percentText(latest.usedPercent)), peak \(percentText(peak))"
    }

    private static func percentText(_ percent: Double) -> String {
        "\(Int(percent.rounded()))%"
    }
}

private struct ForecastUsageBar: View {
    let currentPercent: Double
    let projectedPercent: Double

    var body: some View {
        ProgressView(value: (currentPercent / 100).clamped(to: 0...1), total: 1)
            .progressViewStyle(.linear)
            .tint(CodexMeterDesign.Tone.allowance.color)
            .overlay {
                GeometryReader { proxy in
                    let projectedX = proxy.size.width * (projectedPercent / 100).clamped(to: 0...1)
                    Rectangle()
                        .fill(CodexMeterDesign.Tone.attention.color)
                        .frame(width: 2, height: 10)
                        .position(x: min(max(projectedX, 1), proxy.size.width - 1), y: proxy.size.height / 2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Projected usage by reset")
            .accessibilityValue("\(CodexQuotaPercentFormatter.text(usedPercent: currentPercent, direction: .used)) used, projected \(CodexQuotaPercentFormatter.projectionText(usedPercent: projectedPercent)) by reset")
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
#endif
