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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(CodexiOSSettingsKeys.showUsedQuota) private var showUsedQuota = false

    @Bindable var model: CodexiOSModel
    let snapshot: CodexSnapshot

    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0.55, green: 0.96, blue: 0.68)
            : Color(red: 0.04, green: 0.43, blue: 0.21)
    }

    private var fiveHourWindow: CodexQuotaWindow? {
        guard snapshot.showsFiveHourLimit, let limit = snapshot.codexLimit else { return nil }
        return CodexiOSQuotaPresentation.fiveHourWindow(for: limit)
    }

    private var weeklyWindow: CodexQuotaWindow? {
        guard let limit = snapshot.codexLimit else { return nil }
        return CodexiOSQuotaPresentation.weeklyWindow(for: limit)
    }

    /// A valid reading whose period could not be established; shown once, never as 5-hour or weekly.
    private var unknownPeriodWindow: CodexQuotaWindow? {
        snapshot.codexLimit?.unknownPeriodWindow
    }

    var body: some View {
        TimelineView(DashboardTimelineSchedule(retryAvailableAt: model.retryAvailableAt)) { context in
            let staleMessage = Self.staleMessage(capturedAt: snapshot.capturedAt, resetDates: [fiveHourWindow?.resetsAt, weeklyWindow?.resetsAt], error: model.errorMessage, retryAvailableAt: model.retryAvailableAt, now: context.date)

            VStack(alignment: .leading, spacing: 0) {
                if let staleMessage {
                    Label(dynamicTypeSize.isAccessibilitySize ? Self.staleSummary(capturedAt: snapshot.capturedAt, now: context.date) : staleMessage, systemImage: "exclamationmark.circle")
                        .font(CodexiOSTheme.dashboardBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 24)
                }

                if let fiveHourWindow {
                    allowancePeriod(fiveHourWindow, name: "5-hour", now: context.date)
                }
                if let weeklyWindow {
                    allowancePeriod(weeklyWindow, name: "Weekly", now: context.date)
                        .padding(.top, fiveHourWindow == nil ? 0 : CodexiOSTheme.dashboardSectionSpacing)
                }
                if let unknownPeriodWindow {
                    allowancePeriod(unknownPeriodWindow, name: "Allowance", now: context.date)
                        .padding(.top, fiveHourWindow == nil && weeklyWindow == nil ? 0 : CodexiOSTheme.dashboardSectionSpacing)
                }
                if fiveHourWindow == nil && weeklyWindow == nil && unknownPeriodWindow == nil {
                    unavailableResetHero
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

    private func allowancePeriod(_ window: CodexQuotaWindow, name: String, now: Date) -> some View {
        let percentage = percentageText(for: window)
        let reset = Self.resetText(for: window.resetsAt, now: now)

        return VStack(alignment: .leading, spacing: 8) {
            Text("\(name) allowance")
                .font(.title2.weight(.semibold))
            Text(percentage)
                .font(CodexiOSTheme.dashboardMetric)
                .monospacedDigit()
                .foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
            Text(reset)
                .font(CodexiOSTheme.dashboardBody)
                .foregroundStyle(CodexiOSTheme.dashboardSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView(value: displayedPercent(for: window), total: 100)
                .tint(accent)
                .accessibilityHidden(true)
                .padding(.top, 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.periodSummary(name: name, percentage: percentage, reset: reset))
        .accessibilityIdentifier("ios.dashboard.allowance.\(name == "Weekly" ? "weekly" : name == "Allowance" ? "unknown" : "fiveHour")")
    }

    static func periodSummary(name: String, percentage: String, reset: String) -> String {
        "\(name) allowance, \(percentage), \(reset)"
    }

    static func resetText(for date: Date?, now: Date) -> String {
        CodexTimeText.resetLine(CodexResetStatus(resetAt: date, now: now), now: now)
    }

    static func isRetryCoolingDown(until date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return date > now
    }

    /// Shown on a refresh failure, an old observation, or a passed reset; the last check stays named.
    static func staleMessage(capturedAt: Date, resetDates: [Date?], error: String?, retryAvailableAt: Date?, now: Date) -> String? {
        let freshness = CodexQuotaFreshness(observedAt: capturedAt, refreshFailed: error != nil)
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

    private var unavailableResetHero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reset time unavailable")
                .font(.title2.weight(.semibold))
            Text("Refresh to check your current allowance.")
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
