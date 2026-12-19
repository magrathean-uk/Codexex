import SwiftUI
import UIKit
import CodexMeterCore

struct CodexiOSRootView: View {
    @AppStorage(CodexiOSSettingsKeys.showHistory) private var showHistory = true
    @AppStorage(CodexiOSSettingsKeys.appearanceMode) private var appearanceMode = CodexiOSAppearanceMode.system.rawValue
    @AppStorage(CodexiOSSettingsKeys.defaultHistoryMode) private var defaultHistoryMode = CodexiOSHistoryMode.dailyPeaks.rawValue
    @AppStorage(CodexiOSSettingsKeys.matrixThemeEnabled) private var matrixThemeEnabled = false
    @Bindable var model: CodexiOSModel
    @State private var isShowingMatrixQuota = false
    @State private var isShowingLiveActivityStartWarning = false

    private var showFiveHourPresentation: Bool {
        model.snapshot?.showsFiveHourLimit ?? false
    }

    private var showsAPIMonitor: Bool {
        model.apiMonitor.hasKey && !model.previewModeEnabled
    }

    /// A saved API connection never hides subscription loading, approval, expiry or retry.
    /// Only a plain signed-out API-only dashboard leaves the sign-in prompt out.
    private var showsAccountSections: Bool {
        !model.apiMonitor.hasKey || model.previewModeEnabled || model.liveAccountState != .signedOut
    }

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = model.snapshot {
                    signedInContent(snapshot)
                } else {
                    noSnapshotList
                }
            }
            .navigationTitle("Codexex")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                if model.snapshot == nil {
                    ToolbarItem(placement: .topBarTrailing) { settingsActionButton }
                }
            }
        }
        .preferredColorScheme(CodexiOSAppearanceMode(rawValue: appearanceMode)?.colorScheme)
        .tint(CodexiOSTheme.actionTint)
        .onAppear {
            normalizeHistoryMode()
            isShowingMatrixQuota = matrixThemeEnabled
        }
        .onChange(of: matrixThemeEnabled) { _, enabled in
            isShowingMatrixQuota = enabled
        }
        .fullScreenCover(isPresented: $isShowingMatrixQuota) {
            CodexiOSMatrixThemeHost(model: model) {
                matrixThemeEnabled = false
                isShowingMatrixQuota = false
            }
        }
        .alert(
            "Keep Codexex running",
            isPresented: $isShowingLiveActivityStartWarning
        ) {
            Button("Not now", role: .cancel) {}
            Button("Start Live Activity") {
                Task { await model.startLiveActivity() }
            }
        } message: {
            Text("Codexex uses content-free wake notifications, then refreshes directly from OpenAI on your phone. Please do not manually close it from the app switcher.")
        }
    }

    private func signedInContent(_ snapshot: CodexSnapshot) -> some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.previewModeEnabled {
                    CodexiOSSampleDataBanner { model.disablePreviewMode() }
                        .padding(.horizontal, 20)
                        .frame(maxWidth: 620)
                        .frame(maxWidth: .infinity)
                }
                if showsAPIMonitor {
                    OpenAIMonitorView(monitor: model.apiMonitor, configuration: false)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .id(Self.apiSourceID)
                }
                CodexiOSResetDashboardView(
                    model: model,
                    snapshot: snapshot,
                    onMatrixThemeEnabled: { isShowingMatrixQuota = true }
                )
                .id(Self.subscriptionSourceID)
                if showHistory {
                    NavigationLink {
                        CodexiOSHistoryScreen(model: model)
                    } label: {
                        Label("Usage history", systemImage: "chart.xyaxis.line")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .buttonSizing(.flexible)
                    .accessibilityIdentifier("ios.dashboard.history")
                    .padding(.horizontal, 24)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 24)
                }
            }
        }
        // A widget tap selects its own source on the dashboard.
        .onChange(of: model.requestedWidgetLink, initial: true) { _, link in
            guard let link, !link.isConnectionRecovery else { return }
            withAnimation { proxy.scrollTo(link == .api ? Self.apiSourceID : Self.subscriptionSourceID, anchor: .top) }
            model.clearWidgetLink()
        }
        }
    }

    private static let apiSourceID = "dashboard.source.api"
    private static let subscriptionSourceID = "dashboard.source.subscription"

    private var noSnapshotList: some View {
        List {
            if showsAPIMonitor {
                Section {
                    OpenAIMonitorView(monitor: model.apiMonitor, configuration: false)
                    Button {
                        model.apiMonitor.refresh()
                    } label: {
                        Label("Refresh API", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.apiMonitor.isRefreshing)
                    .accessibilityIdentifier("ios.dashboard.refresh")
                }
            }
            if showsAccountSections {
                if shouldShowStatusCard {
                    statusSection
                }
                if model.isCheckingSavedAccount {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView("Loading quota")
                            Text("Checking the saved ChatGPT session before showing account actions.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if model.liveAccountState != .unavailable {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Private ChatGPT sign-in")
                                    .font(.headline)
                                Text("Signing in with your ChatGPT account uses no account or quota relay, no Mac bridge, and no browser cookies. It happens on-device and tokens stay in Keychain. Optional OpenAI API billing sign-in is separate.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "lock.shield")
                        }
                        .padding(.vertical, 4)
                    }
                }
                // Only a signed-in (or preview) account owns a series; nothing is retained across sign-out.
                if showHistory, model.activeAccountScope != nil || model.previewModeEnabled {
                    Section("Usage history") {
                        CodexiOSHistoryCard(
                            samples: model.usageHistory,
                            mode: selectedHistoryMode,
                            showFiveHour: showFiveHourPresentation,
                            showsTitle: false,
                            failure: model.usageHistoryFailure,
                            onModeChange: { defaultHistoryMode = $0.rawValue }
                        )
                        .padding(.vertical, 6)
                    }
                }
                actionsSection
            }
        }
    }

    private var shouldShowStatusCard: Bool {
        model.snapshot == nil || model.hasPendingSignIn || model.errorMessage != nil
    }

    private var statusSection: some View {
        Section {
            Text(model.statusMessage)
                .foregroundStyle(.secondary)

            if let lastUpdatedAt = model.lastUpdatedAt,
               model.liveAccountState == .unavailable {
                LabeledContent("Last updated", value: lastUpdatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote)
            }

            if let error = model.errorMessage, error != model.statusMessage {
                Label(error, systemImage: "exclamationmark.circle")
            }

            if let code = model.deviceCode {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Device code")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(code)
                        .font(.system(.title2, design: .monospaced, weight: .bold))
                        .textSelection(.enabled)
                }
            }

            authButtons
        } header: {
            Text(statusCardTitle)
        }
    }

    private var actionsSection: some View {
        Section {
            refreshActionButton
            liveActivityActionButton
        }
    }

    private var settingsActionButton: some View {
        NavigationLink {
            CodexiOSSettingsView(model: model) {
                isShowingMatrixQuota = true
            }
        } label: {
            Label("Settings", systemImage: "gearshape")
        }
        .accessibilityIdentifier("ios.dashboard.settings")
    }

    @ViewBuilder
    private var refreshActionButton: some View {
        if shouldShowStatusCard == false {
            Button {
                Task { await model.refresh() }
            } label: {
                if model.isRefreshing {
                    Label {
                        Text("Refreshing")
                    } icon: {
                        ProgressView()
                    }
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .disabled(model.isRefreshing || model.isRetryCoolingDown)
            .accessibilityIdentifier("ios.dashboard.refresh")
        }
    }

    @ViewBuilder
    private var liveActivityActionButton: some View {
        if model.isSignedIn || model.previewModeEnabled || model.isLiveActivityRunning {
            Button {
                if model.isLiveActivityRunning {
                    Task { await model.stopLiveActivity() }
                } else {
                    isShowingLiveActivityStartWarning = true
                }
            } label: {
                Label(
                    model.isLiveActivityRunning ? "Stop Live Activity" : "Start Live Activity",
                    systemImage: model.isLiveActivityRunning ? "stop.circle" : "waveform"
                )
            }
            .disabled(
                model.isLiveActivityTransitioning
                    || (model.isLiveActivityRunning == false
                        && (model.canStartLiveActivity == false
                            || model.hasCheckedLiveActivityAvailability == false
                            || model.isLiveActivityAvailable == false))
            )
            .accessibilityIdentifier("ios.dashboard.liveActivity")
            .accessibilityValue(
                model.isLiveActivityTransitioning
                    ? "Updating"
                    : (model.isLiveActivityRunning ? "On" : "Off")
            )
            // Live Activity problems belong to this control, not to the quota reading.
            if model.isLiveActivityRunning == false,
               let note = model.liveActivityMessage ?? model.liveActivityStartUnavailableReason {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("ios.dashboard.liveActivityNote")
            }
        }
    }

    @ViewBuilder
    private var authButtons: some View {
        if model.isCheckingSavedAccount {
            Label {
                Text("Loading quota")
            } icon: {
                ProgressView()
            }
            .foregroundStyle(.secondary)
        } else if model.hasPendingSignIn {
            Group {
                Button(CodexSignInApprovalAction.openBrowser.title) { Task { await model.openSignInPage() } }
                    .buttonStyle(.borderedProminent)
                    .tint(CodexiOSTheme.prominentTint)
                    .controlSize(.large)
                    .buttonSizing(.flexible)
                Button("Copy Code") { model.copyCode() }
                Button("Check Status") { Task { await model.checkSignIn() } }
                Button("Start Over") { Task { await model.restartSignIn() } }
                Button("Cancel") { Task { await model.cancelSignIn() } }
            }
        } else if model.isSignedIn {
            Group {
                Button("Refresh quota") { Task { await model.refresh() } }
                    .disabled(model.isRefreshing || model.isRetryCoolingDown)
                    .buttonStyle(.borderedProminent)
                    .tint(CodexiOSTheme.prominentTint)
                    .controlSize(.large)
                    .buttonSizing(.flexible)
                Button("Sign out", role: .destructive) { Task { await model.signOut() } }
            }
        } else if model.liveAccountState == .unavailable {
            Group {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Text(model.isRefreshing ? "Retrying subscription" : "Retry subscription")
                }
                .buttonStyle(.borderedProminent)
                .tint(CodexiOSTheme.prominentTint)
                .controlSize(.large)
                .buttonSizing(.flexible)
                .disabled(model.isRefreshing || model.isRetryCoolingDown)

                Button("Sign Out", role: .destructive) {
                    Task { await model.signOut() }
                }
            }
        } else {
            Button {
                Task { await model.beginSignIn() }
            } label: {
                Text(model.isSigningIn ? "Starting sign-in" : "Sign in with ChatGPT")
            }
            .buttonStyle(.borderedProminent)
            .tint(CodexiOSTheme.prominentTint)
            .controlSize(.large)
            .buttonSizing(.flexible)
            .disabled(model.isSigningIn)
        }
    }


    private var selectedHistoryMode: CodexiOSHistoryMode {
        CodexiOSHistoryMode(rawValue: defaultHistoryMode) ?? .dailyPeaks
    }

    private func normalizeHistoryMode() {
        guard CodexiOSHistoryMode(rawValue: defaultHistoryMode) == nil else { return }
        defaultHistoryMode = CodexiOSHistoryMode.dailyPeaks.rawValue
    }

    private var statusCardTitle: String {
        switch model.liveAccountState {
        case .checking:
            return "Loading quota"
        case .pendingSignIn:
            return "Finish sign-in"
        case .authExpired:
            return "Sign-in expired"
        case .unavailable:
            return "Current allowance unavailable"
        case .signedOut:
            return "Sign in"
        case .signedIn:
            return model.errorMessage == nil ? "Signed in" : "Quota unavailable"
        }
    }
}

private struct CodexiOSMatrixThemeHost: View {
    @Bindable var model: CodexiOSModel
    let onClose: () -> Void
    @State private var isShowingSettings = false

    var body: some View {
        NavigationStack {
            CodexiOSMatrixQuotaView(
                model: model,
                onClose: onClose,
                onOpenSettings: { isShowingSettings = true }
            )
            .navigationDestination(isPresented: $isShowingSettings) {
                CodexiOSSettingsView(model: model)
            }
        }
    }
}

enum CodexiOSQuotaDisplay {
    static func percent(for window: CodexQuotaWindow, showUsedQuota: Bool) -> Double {
        window.displayPercent(CodexQuotaDisplayDirection(showsUsedQuota: showUsedQuota))
    }

    static func percentText(for window: CodexQuotaWindow, showUsedQuota: Bool) -> String {
        window.percentText(CodexQuotaDisplayDirection(showsUsedQuota: showUsedQuota))
    }

    static func label(showUsedQuota: Bool) -> String {
        CodexQuotaDisplayDirection(showsUsedQuota: showUsedQuota).label
    }

    static func accessibilityValue(for window: CodexQuotaWindow, showUsedQuota: Bool) -> String {
        CodexQuotaPercentFormatter.accessibilityText(
            usedPercent: window.usedPercent,
            direction: CodexQuotaDisplayDirection(showsUsedQuota: showUsedQuota)
        )
    }
}

struct CodexiOSQuotaHeadline: Equatable {
    let title: String
    let window: CodexQuotaWindow
}

enum CodexiOSQuotaPresentation {
    static func shouldShowRowPercentage(
        for window: CodexQuotaWindow,
        headline: CodexiOSQuotaHeadline?
    ) -> Bool {
        headline?.window != window
    }

    static func headline(
        for limit: CodexLimit,
        showFiveHour: Bool
    ) -> CodexiOSQuotaHeadline? {
        var candidates: [CodexiOSQuotaHeadline] = []
        if let weekly = weeklyWindow(for: limit) {
            candidates.append(.init(title: "Weekly", window: weekly))
        }
        if showFiveHour, let fiveHour = fiveHourWindow(for: limit) {
            candidates.append(.init(title: "5H", window: fiveHour))
        }
        return candidates.min { lhs, rhs in
            lhs.window.remainingPercent < rhs.window.remainingPercent
        }
    }

    static func weeklyWindow(for limit: CodexLimit) -> CodexQuotaWindow? {
        limit.weeklyWindow
    }

    static func fiveHourWindow(for limit: CodexLimit) -> CodexQuotaWindow? {
        limit.fiveHourWindow
    }
}

struct CodexiOSHistoryScreen: View {
    @AppStorage(CodexiOSSettingsKeys.defaultHistoryMode) private var mode = CodexiOSHistoryMode.dailyPeaks.rawValue
    @Bindable var model: CodexiOSModel

    var body: some View {
        Form {
            if model.previewModeEnabled {
                Section { CodexiOSSampleDataBanner { model.disablePreviewMode() } }
                    .listRowBackground(Color.clear)
            }
            Section {
                CodexiOSHistoryCard(
                    samples: model.usageHistory,
                    mode: CodexiOSHistoryMode(rawValue: mode) ?? .dailyPeaks,
                    showFiveHour: model.snapshot?.showsFiveHourLimit ?? false,
                    showsTitle: false,
                    failure: model.usageHistoryFailure,
                    isDetailed: true,
                    onModeChange: { mode = $0.rawValue }
                )
                .padding(.vertical, 6)
            }
        }
        .navigationTitle("Usage history")
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum CodexiOSHistoryPresentation {
    static func analyticsMode(for mode: CodexiOSHistoryMode) -> CodexHistoryViewMode {
        switch mode {
        case .dailyPeaks: .dailyPeaks
        case .monthly: .monthly
        }
    }

    /// Explains an empty chart from an already-derived view; nothing is recomputed here.
    static func emptyMessage(
        view: CodexHistoryViewModel, mode: CodexiOSHistoryMode, showFiveHour: Bool, failure: String? = nil
    ) -> String? {
        switch view.availability(failure: failure) {
        case .firstUse:
            return "No observations yet. History builds each time quota is checked. Return to quota and tap Refresh to check now."
        case .unavailable where view.sampleCount == 0:
            return "Usage history could not be read or saved, so no observations are shown. Your current quota is unaffected. Tap Refresh to try again."
        default:
            break
        }
        switch mode {
        case .dailyPeaks:
            guard view.chart.isEmpty else { return nil }
            let series = showFiveHour ? "weekly or 5-hour" : "weekly"
            return "No \(series) observations in the last 30 days. History builds as quota is checked. Return to quota and tap Refresh to check now."
        case .monthly:
            guard view.monthly == nil else { return nil }
            return "No weekly observations in the last 30 days. History builds as quota is checked. Return to quota and tap Refresh to check now."
        }
    }

    static func emptyMessage(
        samples: [CodexUsageHistorySample], mode: CodexiOSHistoryMode, showFiveHour: Bool, now: Date = Date()
    ) -> String? {
        let view = CodexHistoryViewCache().view(
            CodexHistoryViewCache.Inputs(
                samples: samples,
                mode: analyticsMode(for: mode),
                showFiveHour: showFiveHour,
                now: now
            )
        )
        return emptyMessage(view: view, mode: mode, showFiveHour: showFiveHour)
    }
}

private struct CodexiOSHistoryCard: View {
    let samples: [CodexUsageHistorySample]
    let mode: CodexiOSHistoryMode
    let showFiveHour: Bool
    var showsTitle = true
    var failure: String?
    /// A taller chart with room for more date ticks.
    var isDetailed = false
    let onModeChange: (CodexiOSHistoryMode) -> Void

    // Sorted observations are prepared once per history change; only this mode is derived.
    @State private var cache = CodexHistoryViewCache()

    var body: some View {
        let now = Date()
        let view = cache.view(
            CodexHistoryViewCache.Inputs(
                samples: samples,
                accountScope: samples.last?.accountScope,
                mode: CodexiOSHistoryPresentation.analyticsMode(for: mode),
                showFiveHour: showFiveHour,
                now: now
            )
        )
        VStack(alignment: .leading, spacing: 12) {
            if showsTitle {
                Text("Usage history")
                    .font(.headline)
            }

            Picker("History", selection: Binding(get: { mode }, set: onModeChange)) {
                ForEach(CodexiOSHistoryMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            historyContent(view, now: now)
        }
    }

    @ViewBuilder
    private func historyContent(_ view: CodexHistoryViewModel, now: Date) -> some View {
        let availability = view.availability(failure: failure)
        if let message = CodexiOSHistoryPresentation.emptyMessage(view: view, mode: mode, showFiveHour: showFiveHour, failure: failure) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ios.history.empty")
        } else {
            if availability == .unavailable {
                Text(availability.explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ios.history.unavailable")
            }
            CodexiOSHistoryGraph(chart: view.chart, detailed: isDetailed)
            switch mode {
            case .dailyPeaks:
                VStack(alignment: .leading, spacing: 4) {
                    if showFiveHour,
                       let text = PopupPresentation.historySeriesLegend(latest: view.chart.latestFiveHour, peak: view.chart.fiveHourPeak) {
                        chip("5H", text)
                    }
                    if let text = PopupPresentation.historySeriesLegend(latest: view.chart.latestWeekly, peak: view.chart.weeklyPeak) {
                        chip("Weekly", text)
                    }
                    forecastRows(view, availability: availability, now: now)
                }
            case .monthly:
                VStack(alignment: .leading, spacing: 4) {
                    if let month = view.monthly {
                        chip("Highest day", CodexQuotaPercentFormatter.labeledText(usedPercent: month.peakPercent, direction: .used))
                        chip("Avg daily peak", CodexQuotaPercentFormatter.text(usedPercent: month.averageDailyPeakPercent, direction: .used))
                        chip("Observed", "\(month.dayCount) of 30 days")
                    } else {
                        chip("Data", "No weekly readings in 30 days")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func forecastRows(_ view: CodexHistoryViewModel, availability: CodexHistoryAvailability, now: Date) -> some View {
        if availability != .unavailable {
            let presentation = PopupPresentation.historyForecast(view.weeklyForecast, availability: availability, now: now)
            chip("Forecast", presentation.headline)
            if let detail = presentation.detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chip(_ label: String, _ value: String) -> some View {
        LabeledContent(label, value: value)
            .font(.subheadline)
    }
}

private struct CodexiOSHistoryGraph: View {
    let chart: CodexHistoryChart
    var detailed = false

    var body: some View {
        let ticks = chart.domain.ticks(maxCount: detailed ? 6 : 3, calendar: .autoupdatingCurrent)
        VStack(spacing: 2) {
            Canvas { context, size in
                HistoryPlotRenderer.draw(
                    in: &context,
                    size: size,
                    chart: chart,
                    style: HistoryPlotRenderer.Style(
                        weeklyColor: CodexiOSTheme.secondary,
                        fiveHourColor: CodexiOSTheme.primary.opacity(0.42),
                        gridColor: Color.secondary.opacity(0.25),
                        lineWidth: 2
                    )
                )
            }
            .frame(height: detailed ? 150 : 58)

            GeometryReader { proxy in
                ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                    Text(tick.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .position(
                            x: min(max(proxy.size.width * CGFloat(tick.fraction), 20), max(20, proxy.size.width - 20)),
                            y: proxy.size.height / 2
                        )
                }
            }
            .frame(height: 14)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Usage history")
        .accessibilityValue(accessibilitySummary)
        .accessibilityIdentifier("ios.dashboard.history.graph")
    }

    private var accessibilitySummary: String {
        [
            seriesSummary(name: "Weekly", points: chart.weeklyPoints),
            chart.fiveHourPoints.isEmpty ? nil : seriesSummary(name: "5-hour", points: chart.fiveHourPoints)
        ]
        .compactMap { $0 }
        .joined(separator: ". ")
    }

    private func seriesSummary(name: String, points: [CodexUsageHistoryPoint]) -> String {
        guard let latest = points.last else { return "\(name) data unavailable" }
        let peak = points.map(\.usedPercent).max() ?? latest.usedPercent
        let range: String
        if let first = points.first, first.date != latest.date {
            range = "\(first.date.formatted(date: .abbreviated, time: .omitted)) to \(latest.date.formatted(date: .abbreviated, time: .omitted))"
        } else {
            range = latest.date.formatted(date: .abbreviated, time: .omitted)
        }
        return "\(name) latest \(Int(latest.usedPercent.rounded())) percent, peak \(Int(peak.rounded())) percent, \(range)"
    }
}

enum CodexiOSTheme {
    // Brand tints and the chart colours; everything else uses system materials and semantic colours.
    static let dashboardText = Color.primary
    static let dashboardSecondaryText = Color.secondary
    static let dashboardMetric = MagraType.heroMetric
    static let dashboardBody = MagraType.body
    static let dashboardCaption = MagraType.caption
    static let dashboardSpacing = MagraSpace.l
    static let dashboardSectionSpacing = MagraSpace.heroSpacing

    static let prominentTint = Color(red: 0.05, green: 0.35, blue: 0.72)
    static let actionTint = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.45, green: 0.73, blue: 1.00, alpha: 1)
            : UIColor(red: 0.05, green: 0.35, blue: 0.72, alpha: 1)
    })
    static let primary = Color(red: 0.10, green: 0.15, blue: 1.00)
    static let secondary = Color(red: 0.13, green: 0.84, blue: 0.91)
}
