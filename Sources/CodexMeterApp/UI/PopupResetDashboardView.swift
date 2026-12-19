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
            let fiveHourStatus = fiveHourWindow.map { CodexResetStatus(resetAt: $0.resetsAt, now: context.date) }
            let showsFiveHourClock: Bool = { if case .upcoming = fiveHourStatus { return true } else { return false } }()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.bottom, 24)

                    Text(showsFiveHourClock ? "Your next reset" : fiveHourWindow != nil ? "5-hour allowance" : weeklyWindow != nil ? "Weekly allowance" : unknownPeriodWindow != nil ? "Allowance" : "Your next reset")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 15)

                    if let fiveHourWindow {
                        fiveHourHero(fiveHourWindow, now: context.date)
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
                            showsAllowance: fiveHourWindow != nil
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
                    footer(now: context.date)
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
        let status = CodexResetStatus(resetAt: window.resetsAt, now: now)
        return VStack(alignment: .leading, spacing: 0) {
            if case .upcoming(let resetsAt) = status {
                Text(CodexTimeText.clock(resetsAt))
                    .font(.system(size: 64, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Text("\(CodexTimeText.dayLabel(resetsAt, now: now)) · 5-hour window")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)

                Text(CodexTimeText.relativeDuration(from: now, to: resetsAt))
                    .font(.system(size: 32, weight: .semibold))
                    .padding(.top, 18)
            } else {
                // Unknown or passed reset: the last known amount stays visible, labelled as such.
                weeklyAllowanceHero(window)
                Text(CodexTimeText.resetLine(status, now: now))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(status.isPassed ? Color.orange : .secondary)
                    .padding(.top, 13)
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

            if case .upcoming(let resetsAt) = CodexResetStatus(resetAt: window.resetsAt, now: now) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(CodexTimeText.dayAndClock(resetsAt, now: now))
                        .font(.title2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(CodexTimeText.relativeDuration(from: now, to: resetsAt))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(CodexTimeText.resetLine(CodexResetStatus(resetAt: window.resetsAt, now: now), now: now))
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

    private func footer(now: Date) -> some View {
        HStack {
            // The last check stays visible while an update runs.
            Text(CodexTimeText.checkedText(model.lastUpdatedAt, now: now) + (model.isRefreshing ? " · Updating…" : ""))
                .foregroundStyle(.secondary)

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
}
#endif
