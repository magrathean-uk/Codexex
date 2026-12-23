import SwiftUI
import CodexMeterCore

private struct DashboardTimelineSchedule: TimelineSchedule {
    let retryAvailableAt: Date?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> some Sequence<Date> {
        sequence(first: startDate) { previous in
            let next = previous.addingTimeInterval(60)
            if let retryAvailableAt, retryAvailableAt > previous, retryAvailableAt < next {
                return retryAvailableAt
            }
            return next
        }
    }
}

struct CodexiOSResetDashboardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(CodexiOSSettingsKeys.showUsedQuota) private var showUsedQuota = false
    @AppStorage(CodexiOSSettingsKeys.refreshIntervalSeconds) private var refreshIntervalSeconds = 300

    @Bindable var model: CodexiOSModel
    let snapshot: CodexSnapshot

    private var fiveHourWindow: CodexQuotaWindow? {
        guard snapshot.showsFiveHourLimit, let limit = snapshot.codexLimit else { return nil }
        return CodexiOSQuotaPresentation.fiveHourWindow(for: limit)
    }

    private var weeklyWindow: CodexQuotaWindow? {
        guard let limit = snapshot.codexLimit else { return nil }
        return CodexiOSQuotaPresentation.weeklyWindow(for: limit)
    }

    /// A valid reading that is neither 5-hour nor weekly; shown once, under its real length when it has one.
    private var unknownPeriodWindow: CodexQuotaWindow? {
        snapshot.codexLimit?.unknownPeriodWindow
    }

    var body: some View {
        TimelineView(DashboardTimelineSchedule(retryAvailableAt: model.retryAvailableAt)) { context in
            let staleMessage = Self.staleMessage(capturedAt: snapshot.capturedAt, resetDates: [fiveHourWindow?.resetsAt, weeklyWindow?.resetsAt, unknownPeriodWindow?.resetsAt], error: model.errorMessage, retryAvailableAt: model.retryAvailableAt, now: context.date, ageLimit: MonitoringWidgetSnapshot.ageLimit(refreshInterval: Double(refreshIntervalSeconds)))

            VStack(alignment: .leading, spacing: 0) {
                if let staleMessage {
                    Label(dynamicTypeSize.isAccessibilitySize ? Self.staleSummary(capturedAt: snapshot.capturedAt, now: context.date) : staleMessage, systemImage: "exclamationmark.circle")
                        .font(CodexiOSTheme.dashboardBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 24)
                }

                if let usageBlock = snapshot.codexLimit?.usageBlock {
                    Label(usageBlock.message, systemImage: "nosign")
                        .font(CodexiOSTheme.dashboardBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 24)
                        .accessibilityIdentifier("ios.dashboard.usageBlock")
                }

                if let fiveHourWindow {
                    allowancePeriod(fiveHourWindow, name: "5-hour", now: context.date)
                }
                if let weeklyWindow {
                    allowancePeriod(weeklyWindow, name: "Weekly", now: context.date)
                        .padding(.top, fiveHourWindow == nil ? 0 : CodexiOSTheme.dashboardSectionSpacing)
                }
                if let unknownPeriodWindow {
                    allowancePeriod(unknownPeriodWindow, name: Self.unknownPeriodName(for: unknownPeriodWindow), now: context.date)
                        .padding(.top, fiveHourWindow == nil && weeklyWindow == nil ? 0 : CodexiOSTheme.dashboardSectionSpacing)
                }
                if fiveHourWindow == nil && weeklyWindow == nil && unknownPeriodWindow == nil {
                    missingAllowance
                }

                // The age of the reading stays with the allowance, ahead of secondary detail.
                if staleMessage == nil {
                    footerStatus(now: context.date)
                        .font(CodexiOSTheme.dashboardCaption)
                        .padding(.top, CodexiOSTheme.dashboardSectionSpacing)
                }

                if let credits = CodexQuotaPresentationRules.visibleCredits(snapshot.codexLimit?.credits) {
                    creditsRow(credits)
                        .padding(.top, CodexiOSTheme.dashboardSectionSpacing)
                }

                if dynamicTypeSize.isAccessibilitySize, staleMessage != nil {
                    Text(Self.staleDetails(error: model.errorMessage, retryAvailableAt: model.retryAvailableAt, now: context.date))
                        .font(CodexiOSTheme.dashboardBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, CodexiOSTheme.dashboardSectionSpacing)
                }
            }
            // Edges, width and insets belong to the parent so every section shares them.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(CodexiOSTheme.dashboardText)
    }

    private func creditsRow(_ credits: CodexCredits) -> some View {
        LabeledContent("Codex credits") {
            Text(credits.displayText)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(CodexiOSTheme.dashboardBody)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ios.dashboard.codexCredits")
    }

    private func allowancePeriod(_ window: CodexQuotaWindow, name: String?, now: Date) -> some View {
        let percentage = percentageText(for: window)
        let reset = Self.resetText(for: window.resetsAt, now: now)
        let tint = CodexMeterDesign.Tone.allowance(
            usedPercent: window.usedPercent,
            resetPassed: CodexResetStatus(resetAt: window.resetsAt, now: now).isPassed
        ).color

        return VStack(alignment: .leading, spacing: 8) {
            Text(Self.periodTitle(name))
                .font(.title2.weight(.semibold))
            Text(percentage)
                .font(CodexiOSTheme.dashboardMetric)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
                .codexMeterValueTransition(percentage, reduceMotion: reduceMotion)
            Text(reset)
                .font(CodexiOSTheme.dashboardBody)
                .foregroundStyle(CodexiOSTheme.dashboardSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            CodexMeterBar(fraction: displayedPercent(for: window) / 100, tint: tint)
                .padding(.top, 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.periodSummary(name: name, percentage: percentage, reset: reset))
        .accessibilityIdentifier("ios.dashboard.allowance.\(name == "Weekly" ? "weekly" : name == "5-hour" ? "fiveHour" : "unknown")")
    }

    /// "Weekly allowance", or "Allowance" when the length of the period is unknown.
    static func periodTitle(_ name: String?) -> String {
        name.map { "\($0) allowance" } ?? "Allowance"
    }

    static func unknownPeriodName(for window: CodexQuotaWindow) -> String? {
        guard let minutes = window.windowDurationMinutes, minutes > 0 else { return nil }
        return window.windowText
    }

    static func periodSummary(name: String?, percentage: String, reset: String) -> String {
        "\(periodTitle(name)), \(percentage), \(reset)"
    }

    static func resetText(for date: Date?, now: Date) -> String {
        CodexTimeText.resetLine(CodexResetStatus(resetAt: date, now: now), now: now)
    }

    static func isRetryCoolingDown(until date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return date > now
    }

    /// Shown on a refresh failure, an old observation, or a passed reset; the last check stays named.
    static func staleMessage(capturedAt: Date, resetDates: [Date?], error: String?, retryAvailableAt: Date?, now: Date, ageLimit: TimeInterval = CodexQuotaFreshness.defaultAgeLimit) -> String? {
        let freshness = CodexQuotaFreshness(observedAt: capturedAt, ageLimit: ageLimit, refreshFailed: error != nil)
        guard freshness.isStale(at: now, resetDates: resetDates) else { return nil }
        return "Showing allowance from the last check. \(CodexTimeText.checkedText(capturedAt, now: now)). \(staleDetails(error: error, retryAvailableAt: retryAvailableAt, now: now))"
    }

    static func staleSummary(capturedAt: Date, now: Date) -> String {
        "\(CodexTimeText.checkedText(capturedAt, now: now))."
    }

    static func staleDetails(error: String?, retryAvailableAt: Date?, now: Date) -> String {
        var message = error.flatMap { $0.isEmpty ? nil : $0 } ?? ""
        if isRetryCoolingDown(until: retryAvailableAt, now: now), let retryAvailableAt {
            if !message.isEmpty { message += " " }
            message += "Try again after \(retryAvailableAt.formatted(date: .abbreviated, time: .standard))."
        } else {
            if !message.isEmpty { message += " " }
            message += "Use Refresh to check your current allowance."
        }
        return message
    }

    private var missingAllowance: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Allowance not reported")
                .font(.title2.weight(.semibold))
            Text("The last check reported no 5-hour or weekly allowance.")
                .font(CodexiOSTheme.dashboardBody)
                .foregroundStyle(CodexiOSTheme.dashboardSecondaryText)
        }
    }

    private func footerStatus(now: Date) -> some View {
        // The last check stays visible while an update runs.
        Text(CodexTimeText.checkedText(model.lastUpdatedAt, now: now) + (model.isRefreshing ? " · Updating…" : ""))
            .foregroundStyle(CodexiOSTheme.dashboardSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func displayedPercent(for window: CodexQuotaWindow) -> Double {
        CodexiOSQuotaDisplay.percent(for: window, showUsedQuota: showUsedQuota)
    }

    private func percentageText(for window: CodexQuotaWindow) -> String {
        Self.percentageText(for: window, showUsed: showUsedQuota)
    }

    static func percentageText(for window: CodexQuotaWindow, showUsed: Bool) -> String {
        CodexQuotaPercentFormatter.labeledText(
            usedPercent: window.usedPercent,
            direction: CodexQuotaDisplayDirection(showsUsedQuota: showUsed)
        )
    }
}
