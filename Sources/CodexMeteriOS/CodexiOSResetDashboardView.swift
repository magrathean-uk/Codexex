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
    let onMatrixThemeEnabled: () -> Void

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
            let activeFiveHourWindow = activeFiveHourWindow(now: context.date)
            let cooldown = Self.isRetryCoolingDown(until: model.retryAvailableAt, now: context.date)
            let staleMessage = Self.staleMessage(capturedAt: snapshot.capturedAt, weeklyReset: weeklyWindow?.resetsAt, error: model.errorMessage, retryAvailableAt: model.retryAvailableAt, now: context.date)

            VStack(alignment: .leading, spacing: 0) {
                if let staleMessage {
                    Label(dynamicTypeSize.isAccessibilitySize ? Self.staleSummary(capturedAt: snapshot.capturedAt) : staleMessage, systemImage: "exclamationmark.circle")
                        .font(CodexiOSTheme.dashboardBody)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 24)
                }

                if let activeFiveHourWindow {
                    allowancePeriod(activeFiveHourWindow, name: "5-hour", now: context.date)
                }
                if let weeklyWindow {
                    allowancePeriod(weeklyWindow, name: "Weekly", now: context.date)
                        .padding(.top, activeFiveHourWindow == nil ? 0 : CodexiOSTheme.dashboardSectionSpacing)
                }
                if let unknownPeriodWindow {
                    allowancePeriod(unknownPeriodWindow, name: "Allowance", now: context.date)
                        .padding(.top, activeFiveHourWindow == nil && weeklyWindow == nil ? 0 : CodexiOSTheme.dashboardSectionSpacing)
                }
                if activeFiveHourWindow == nil && weeklyWindow == nil && unknownPeriodWindow == nil {
                    unavailableResetHero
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

                footer(isStale: staleMessage != nil, cooldown: cooldown)
                    .padding(.top, CodexiOSTheme.dashboardSectionSpacing)
            }
            .padding(.horizontal, CodexiOSTheme.dashboardSectionSpacing)
            .padding(.top, CodexiOSTheme.dashboardSpacing)
            .padding(.bottom, 32)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
            .toolbar { navigationActions(cooldown: cooldown) }
        }
        .foregroundStyle(CodexiOSTheme.dashboardText)
        .navigationTitle("Codexex")
        .navigationSubtitle("Your allowance")
        .toolbarTitleDisplayMode(.inlineLarge)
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

    private func navigationActions(cooldown: Bool) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            NavigationLink {
                CodexiOSSettingsView(model: model, onMatrixThemeEnabled: onMatrixThemeEnabled)
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .accessibilityIdentifier("ios.dashboard.settings")

            Button {
                Task { await model.refresh() }
            } label: {
                if model.isRefreshing {
                    ProgressView()
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .disabled(model.isRefreshing || cooldown)
            .accessibilityLabel(model.isRefreshing ? "Refreshing quota" : "Refresh quota")
            .accessibilityIdentifier("ios.dashboard.refresh")
        }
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
        guard let date else { return "Reset time unavailable" }
        let formattedDate = date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        let time = date.formatted(date: .omitted, time: .shortened)
        if date <= now {
            return "Reset passed on \(date.formatted(date: .abbreviated, time: .shortened))"
        }
        return "Resets \(formattedDate) at \(time) · \(relativeReset(date, now: now))"
    }

    static func isRetryCoolingDown(until date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return date > now
    }

    static func staleMessage(capturedAt: Date, weeklyReset: Date?, error: String?, retryAvailableAt: Date?, now: Date) -> String? {
        let expired = weeklyReset.map { $0 <= now } ?? false
        guard error != nil || expired else { return nil }
        return "Showing allowance from the last check on \(capturedAt.formatted(date: .abbreviated, time: .shortened)). \(staleDetails(error: error, retryAvailableAt: retryAvailableAt, now: now))"
    }

    static func staleSummary(capturedAt: Date) -> String {
        "Last check: \(capturedAt.formatted(date: .abbreviated, time: .shortened))."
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

    private func footer(isStale: Bool, cooldown: Bool) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    if !isStale { footerStatus }
                    refreshButton(cooldown: cooldown)
                }
            } else {
                HStack(spacing: 12) {
                    if !isStale { footerStatus }
                    Spacer(minLength: 8)
                    refreshButton(cooldown: cooldown)
                }
            }
        }
        .font(CodexiOSTheme.dashboardCaption)
    }

    private var footerStatus: some View {
        Group {
            if let lastUpdatedAt = model.lastUpdatedAt {
                Text("Checked \(lastUpdatedAt.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(CodexiOSTheme.dashboardSecondaryText)
            } else {
                Text("Not checked yet")
                    .foregroundStyle(CodexiOSTheme.dashboardSecondaryText)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func refreshButton(cooldown: Bool) -> some View {
        Button {
            Task { await model.refresh() }
        } label: {
            Text("Refresh")
        }
        .buttonStyle(.bordered)
        .tint(accent)
        .disabled(model.isRefreshing || cooldown)
        .accessibilityIdentifier("ios.dashboard.refreshFooter")
    }

    private func activeFiveHourWindow(now: Date) -> CodexQuotaWindow? {
        guard let fiveHourWindow else { return nil }
        guard let resetsAt = fiveHourWindow.resetsAt else { return fiveHourWindow }
        return resetsAt > now ? fiveHourWindow : nil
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

    private static func relativeReset(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(ceil(date.timeIntervalSince(now) / 60)))
        if minutes <= 0 { return "now" }
        if minutes >= 24 * 60 {
            let days = minutes / (24 * 60)
            return "in \(days) \(days == 1 ? "day" : "days")"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours == 0 { return "in \(remainingMinutes)m" }
        return "in \(hours)h \(String(format: "%02d", remainingMinutes))m"
    }
}
