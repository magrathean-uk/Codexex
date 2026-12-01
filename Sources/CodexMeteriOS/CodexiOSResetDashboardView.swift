import SwiftUI
import CodexMeterCore

struct CodexiOSResetDashboardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(CodexiOSSettingsKeys.showUsedQuota) private var showUsedQuota = false

    @Bindable var model: CodexiOSModel
    let snapshot: CodexSnapshot
    let onMatrixThemeEnabled: () -> Void

    static let background = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.10, green: 0.11, blue: 0.11, alpha: 1)
            : UIColor(red: 0.97, green: 0.98, blue: 0.97, alpha: 1)
    })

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

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let activeFiveHourWindow = activeFiveHourWindow(now: context.date)

            VStack(alignment: .leading, spacing: 0) {
                Text("Your allowance")
                    .font(CodexiOSTheme.dashboardTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, CodexiOSTheme.dashboardSectionSpacing)

                if model.errorMessage != nil {
                    Label("Showing allowance from the last check on \(snapshot.capturedAt.formatted(date: .abbreviated, time: .shortened)). Could not refresh. Use Refresh to try again.", systemImage: "exclamationmark.circle")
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
                if activeFiveHourWindow == nil && weeklyWindow == nil {
                    unavailableResetHero
                }

                if let credits = CodexQuotaPresentationRules.visibleCredits(snapshot.codexLimit?.credits) {
                    creditsRow(credits)
                        .padding(.top, CodexiOSTheme.dashboardSectionSpacing)
                }

                footer
                    .padding(.top, CodexiOSTheme.dashboardSectionSpacing)
            }
            .padding(.horizontal, CodexiOSTheme.dashboardSectionSpacing)
            .padding(.top, CodexiOSTheme.dashboardSpacing)
            .padding(.bottom, 32)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .foregroundStyle(CodexiOSTheme.dashboardText)
        .navigationTitle("Codexex")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { navigationActions }
    }

    private func creditsRow(_ credits: CodexCredits) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))

        return layout {
            Text("Codex credits")
                .foregroundStyle(CodexiOSTheme.dashboardSecondaryText)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            Text(credits.displayText)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(CodexiOSTheme.dashboardText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(CodexiOSTheme.dashboardBody)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ios.dashboard.codexCredits")
    }

    private var navigationActions: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            NavigationLink {
                CodexiOSSettingsView(model: model, onMatrixThemeEnabled: onMatrixThemeEnabled)
            } label: {
                Image(systemName: "gearshape")
                    .frame(minWidth: CodexiOSTheme.dashboardMinimumTapTarget, minHeight: CodexiOSTheme.dashboardMinimumTapTarget)
            }
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("ios.dashboard.settings")

            Button {
                Task { await model.refresh() }
            } label: {
                Group {
                    if model.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .frame(minWidth: CodexiOSTheme.dashboardMinimumTapTarget, minHeight: CodexiOSTheme.dashboardMinimumTapTarget)
            }
            .disabled(model.isRefreshing)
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
        .accessibilityIdentifier("ios.dashboard.allowance.\(name == "Weekly" ? "weekly" : "fiveHour")")
    }

    static func periodSummary(name: String, percentage: String, reset: String) -> String {
        "\(name) allowance, \(percentage), \(reset)"
    }

    static func resetText(for date: Date?, now: Date) -> String {
        guard let date else { return "Reset time unavailable" }
        let formattedDate = date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        let time = date.formatted(date: .omitted, time: .shortened)
        return "Resets \(formattedDate) at \(time) · \(relativeReset(date, now: now))"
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

    private var footer: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    if model.errorMessage == nil { footerStatus }
                    refreshButton
                }
            } else {
                HStack(spacing: 12) {
                    if model.errorMessage == nil { footerStatus }
                    Spacer(minLength: 8)
                    refreshButton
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

    private var refreshButton: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            Text("Refresh")
                .frame(minWidth: CodexiOSTheme.dashboardMinimumTapTarget, minHeight: CodexiOSTheme.dashboardMinimumTapTarget)
                .contentShape(Rectangle())
        }
        .foregroundStyle(accent)
        .disabled(model.isRefreshing)
        .accessibilityIdentifier("ios.dashboard.refreshFooter")
    }

    private func activeFiveHourWindow(now: Date) -> CodexQuotaWindow? {
        guard let fiveHourWindow else { return nil }
        guard let resetsAt = fiveHourWindow.resetsAt else { return fiveHourWindow }
        return resetsAt > now ? fiveHourWindow : nil
    }

    private func displayedPercent(for window: CodexQuotaWindow) -> Double {
        showUsedQuota ? window.clampedUsedPercent : window.remainingPercent
    }

    private func percentageText(for window: CodexQuotaWindow) -> String {
        Self.percentageText(for: window, showUsed: showUsedQuota)
    }

    static func percentageText(for window: CodexQuotaWindow, showUsed: Bool) -> String {
        let value = showUsed ? window.clampedUsedPercent : window.remainingPercent
        return "\(Int(value.rounded()))% \(showUsed ? "used" : "left")"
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
