#if os(macOS)
import AppKit
import SwiftUI
import CodexMeterCore

struct PopupResetDashboardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var model: CodexMenuBarModel
    let snapshot: CodexSnapshot
    let onOpenSettings: () -> Void

    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0.55, green: 0.96, blue: 0.68)
            : Color(red: 0.04, green: 0.43, blue: 0.21)
    }

    private var fiveHourWindow: CodexQuotaWindow? {
        guard snapshot.showsFiveHourLimit else { return nil }
        return snapshot.codexLimit?.fiveHourWindow
    }

    private var weeklyWindow: CodexQuotaWindow? {
        snapshot.codexLimit?.weeklyWindow
    }

    /// A valid reading whose period could not be established; shown once, never as 5-hour or weekly.
    private var unknownPeriodWindow: CodexQuotaWindow? {
        snapshot.codexLimit?.unknownPeriodWindow
    }

    /// Pace is a menu bar mode; plain readings in the popup are shown as used under it,
    /// matching the menu bar's latest-reading figure.
    private var direction: CodexQuotaDisplayDirection {
        model.menuBarDisplayMode.displayDirection
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let activeFiveHourWindow = activeFiveHourWindow(now: context.date)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.bottom, 24)

                    Text(activeFiveHourWindow == nil && weeklyWindow != nil ? "Weekly allowance" : activeFiveHourWindow == nil && unknownPeriodWindow != nil ? "Allowance" : "Your next reset")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 15)

                    if let activeFiveHourWindow {
                        fiveHourHero(activeFiveHourWindow, now: context.date)
                    } else if let weeklyWindow {
                        weeklyAllowanceHero(weeklyWindow)
                    } else if let unknownPeriodWindow {
                        weeklyAllowanceHero(unknownPeriodWindow)
                    } else {
                        Text("Reset time unavailable")
                            .font(.title2.weight(.semibold))
                    }

                    if let weeklyWindow {
                        weeklyReset(
                            weeklyWindow,
                            now: context.date,
                            showsAllowance: activeFiveHourWindow != nil
                        )
                        .padding(.top, 28)
                    }

                    if let credits = CodexQuotaPresentationRules.visibleCredits(snapshot.codexLimit?.credits) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("Codex credits")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(credits.displayText)
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .foregroundStyle(credits.isNegativeBalance ? Color.red : .primary)
                        }
                        .font(.body)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("mac.popup.codexCredits")
                        .padding(.top, 16)
                    }

                    if model.lastError != nil {
                        Label("Could not refresh. Showing the last check.", systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .padding(.top, 22)
                    }

                    if model.apiMonitor.hasKey && !model.previewModeEnabled {
                        OpenAIMonitorView(monitor: model.apiMonitor, configuration: false)
                    }
                    footer
                        .padding(.top, 20)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: GlassTokens.popupMaxHeight)
        }
        .foregroundStyle(.primary)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Codexex")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            Button("Settings", systemImage: "gearshape", action: onOpenSettings)
                .accessibilityIdentifier("mac.popup.settings")

            Button("Refresh", systemImage: "arrow.clockwise") {
                refresh()
            }
            .disabled(model.isRefreshing)
            .accessibilityIdentifier("mac.popup.refresh")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.large)
    }

    private func fiveHourHero(_ window: CodexQuotaWindow, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let resetsAt = window.resetsAt {
                Text(resetsAt.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 64, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Text("\(dayLabel(for: resetsAt, now: now)) · 5-hour window")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)

                Text(relativeReset(resetsAt, now: now))
                    .font(.system(size: 32, weight: .semibold))
                    .padding(.top, 18)
            }

            Text(availabilityText(for: window, name: "5-hour"))
                .font(.body.weight(.medium))
                .foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 13)
        }
    }

    private func weeklyAllowanceHero(_ window: CodexQuotaWindow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(percentageText(for: window))
                .font(.system(size: 62, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            ProgressView(value: displayedPercent(for: window), total: 100)
                .tint(accent)
                .accessibilityHidden(true)
                .padding(.top, 19)
        }
    }

    private func weeklyReset(
        _ window: CodexQuotaWindow,
        now: Date,
        showsAllowance: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Weekly reset")
                .font(.title.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if let resetsAt = window.resetsAt {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(resetsAt.formatted(.dateTime.weekday(.wide))) \(resetsAt.formatted(.dateTime.day().month(.wide)))")
                        .font(.title2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("\(resetsAt.formatted(date: .omitted, time: .shortened)) · \(relativeReset(resetsAt, now: now))")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("Reset time unavailable")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }

            if showsAllowance {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Weekly allowance")
                        .font(.body)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(percentageText(for: window))
                        .font(.title.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.top, 5)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var footer: some View {
        HStack {
            if let lastUpdatedAt = model.lastUpdatedAt {
                Text("Checked \(lastUpdatedAt.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(.secondary)
            } else {
                Text("Not checked yet")
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button("Refresh") { refresh() }
                .buttonStyle(.bordered)
                .foregroundStyle(accent)
                .disabled(model.isRefreshing)
                .accessibilityIdentifier("mac.popup.refreshFooter")
        }
        .font(.callout)
    }

    private func refresh() {
        Task { await model.refreshNow(manual: true) }
    }

    private func activeFiveHourWindow(now: Date) -> CodexQuotaWindow? {
        guard let fiveHourWindow, let resetsAt = fiveHourWindow.resetsAt, resetsAt > now else {
            return nil
        }
        return fiveHourWindow
    }

    private func displayedPercent(for window: CodexQuotaWindow) -> Double {
        window.displayPercent(direction)
    }

    private func percentageText(for window: CodexQuotaWindow) -> String {
        CodexQuotaPercentFormatter.labeledText(usedPercent: window.usedPercent, direction: direction)
    }

    private func availabilityText(for window: CodexQuotaWindow, name: String) -> String {
        if direction == .used {
            return "\(window.usedPercentText) of your \(name) allowance has been used."
        }
        if window.remainingPercent <= 0 {
            return "Your \(name) allowance is currently used up."
        }
        return "\(window.remainingPercentText) of your \(name) allowance is still available."
    }

    private func dayLabel(for date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? "Today"
            : date.formatted(.dateTime.weekday(.wide))
    }

    private func relativeReset(_ date: Date, now: Date) -> String {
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
#endif
