#if os(macOS)
import Foundation
import Observation
import SwiftUI
import CodexMeterCore

struct PopupRootView: View {
    @Bindable var model: CodexMenuBarModel
    @State private var showsLocalUsageDetails = false
    @State private var showsHistoryDetails = false
    /// The API monitor also sets its notice when the popup opens; only a press of Refresh shows it.
    @State private var showsRefreshNotice = false
    @State private var mainContentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var bannerHeight: CGFloat = 0
    var onOpenSettings: () -> Void = {}
    /// Height the hosting window can give this popup; the scroll fallback is sized from it.
    var availableHeight: CGFloat = GlassTokens.popupMaxHeight
    /// Called when the content's real height changes (disclosure, wrapped text), so a visible
    /// popup can be fitted again.
    var onContentSizeChange: () -> Void = {}
    /// Keeps the readings that name an account. A test puts a counter here.
    var keepAssignedReadings: ([CodexUsageHistorySample]) -> [CodexUsageHistorySample] = { samples in
        samples.contains { $0.accountScope == nil } ? samples.filter { $0.accountScope != nil } : samples
    }
    private let previewReferenceDate: Date

    init(
        model: CodexMenuBarModel,
        onOpenSettings: @escaping () -> Void = {},
        previewReferenceDate: Date = Date(),
        availableHeight: CGFloat = GlassTokens.popupMaxHeight,
        initiallyShowsHistory: Bool = false,
        onContentSizeChange: @escaping () -> Void = {}
    ) {
        _showsHistoryDetails = State(initialValue: initiallyShowsHistory)
        self.availableHeight = availableHeight
        self.onContentSizeChange = onContentSizeChange
        self.model = model
        self.onOpenSettings = onOpenSettings
        self.previewReferenceDate = previewReferenceDate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.previewModeEnabled {
                PopupSampleDataBanner { model.disablePreviewMode() }
                    .padding(.horizontal, GlassTokens.pagePadding)
                    .padding(.top, GlassTokens.pagePadding)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { bannerHeight = $0 }
            }
            popupContent
        }
        .frame(width: GlassTokens.popupWidth, alignment: .topLeading)
        .frame(maxHeight: availableHeight, alignment: .topLeading)
        .preferredColorScheme(model.appearanceMode.colorScheme)
        .onAppear {
            showsRefreshNotice = false
        }
        .onChange(of: contentHeight) { _, _ in
            onContentSizeChange()
        }
    }

    /// Height of everything that is not the scrolling body, so the scroll fallback is sized from
    /// the real available height instead of a fixed reserve.
    private var fixedChromeHeight: CGFloat {
        CodexPopoverSizing.fixedChromeHeight(
            footerHeight: footerHeight,
            bannerHeight: bannerHeight,
            showsBanner: model.previewModeEnabled
        )
    }

    private var contentHeight: CGFloat { mainContentHeight + fixedChromeHeight }

    private var scrollBodyMaxHeight: CGFloat {
        CodexPopoverSizing.scrollBodyHeight(
            availableHeight: availableHeight,
            fixedChromeHeight: fixedChromeHeight
        )
    }

    private var popupContent: some View {
        // Both layouts are built each time, so the history is filtered once for the two of them.
        let history = presentedHistory
        return ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) {
                paddedMainContent(history: history)
                paddedFooter
            }
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 0) {
                scrollableMainContent(history: history)
                paddedFooter
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private func paddedMainContent(history: [CodexUsageHistorySample]) -> some View {
        mainContent(history: history)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { mainContentHeight = $0 }
            .padding(.horizontal, GlassTokens.pagePadding)
            .padding(.top, GlassTokens.pagePadding)
            .padding(.bottom, GlassTokens.contentSpacing / 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func scrollableMainContent(history: [CodexUsageHistorySample]) -> some View {
        ScrollView {
            paddedMainContent(history: history)
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: scrollBodyMaxHeight)
    }

    private var paddedFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsRefreshNotice, model.refreshesAPIOnly, let notice = model.apiMonitor.refreshNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(.horizontal, GlassTokens.pagePadding)
        .padding(.bottom, GlassTokens.pagePadding)
        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { footerHeight = $0 }
    }

    /// Every source is its own conditional section: connection state, allowance, forecast,
    /// then the compact History and Local activity destinations.
    private func mainContent(history: [CodexUsageHistorySample]) -> some View {
        VStack(alignment: .leading, spacing: GlassTokens.contentSpacing) {
            if showsAPISection, presentedSnapshot == nil {
                OpenAIMonitorView(monitor: model.apiMonitor, configuration: false)
            }
            if model.shouldShowStatusCard, shouldShowStatusCardForConnections {
                PopupStatusCardView(model: model)
            }

            if let snapshot = presentedSnapshot {
                PopupResetDashboardView(model: model, snapshot: snapshot)
            }

            if let summary = presentedSummary {
                PopupSummaryCardView(
                    summary: summary,
                    onSnooze: { model.snoozeSummary(summary) }
                )
            }

            if showsHistorySection(history) {
                historySection(history)
            }

            if shouldShowLocalUsageSection {
                localUsageSection
            }

            if showsAPISection, presentedSnapshot != nil {
                OpenAIMonitorView(monitor: model.apiMonitor, configuration: false)
            }
        }
    }

    private var showsAPISection: Bool {
        !model.previewModeEnabled && model.apiMonitor.hasKey
    }

    /// An API-only user with nothing to recover stays out of the ChatGPT status card; a pending
    /// approval, a sign-in in progress, a sign-in that ended by itself or an error always reaches it.
    private var shouldShowStatusCardForConnections: Bool {
        model.isSignedIn
            || model.previewModeEnabled
            || model.apiMonitor.hasKey == false
            || model.authDeviceCode != nil
            || model.isSigningIn
            || model.expiredSignInMessage != nil
            || model.lastError != nil
    }

    private var shouldShowLocalUsageSection: Bool {
        model.localUsageSummary != nil || model.localUsageLoadState != .idle
    }

    private func historySection(_ history: [CodexUsageHistorySample]) -> some View {
        PopupDetailDisclosure(
            title: "History",
            trailing: historyScopeText(history),
            isExpanded: $showsHistoryDetails
        ) {
            UsageHistoryCardView(
                samples: history,
                historyMode: model.defaultHistoryMode,
                showFiveHour: showsFiveHourHistory(history),
                historyFailure: model.usageHistoryFailure,
                expectedResetAt: presentedSnapshot?.codexLimit?.resolvedPeriods.weekly?.resetsAt,
                hasCurrentReading: presentedSnapshot != nil,
                unassignedCount: presentedUnassignedCount,
                onHistoryModeChange: { model.setDefaultHistoryMode($0) }
            )
        }
    }

    /// Recorded five-hour observations are shown whatever the menu bar switch says.
    private func showsFiveHourHistory(_ history: [CodexUsageHistorySample]) -> Bool {
        model.showFiveHourInMenubar || history.contains { $0.fiveHour != nil }
    }

    private func historyScopeText(_ history: [CodexUsageHistorySample]) -> String {
        if model.usageHistoryFailure != nil, history.isEmpty {
            return "Unavailable"
        }
        let count = history.count
        return count == 1 ? "1 reading" : "\(count) readings"
    }

    private var localUsagePresentation: CodexLocalUsagePresentation {
        if model.previewModeEnabled == false {
            return .resolve(summary: model.localUsageSummary, loadState: model.localUsageLoadState)
        }
        return .resolve(summary: presentedLocalUsageSummary, loadState: .available)
    }

    /// One native disclosure; its detail separates the source from subscription usage, shows
    /// what the selected folder returned and offers at most one folder action.
    private var localUsageSection: some View {
        let presentation = localUsagePresentation
        return PopupDetailDisclosure(
            title: "Local activity",
            trailing: presentation.scopeText,
            isExpanded: $showsLocalUsageDetails
        ) {
            VStack(alignment: .leading, spacing: 8) {
                Text(CodexLocalUsagePresentation.separationNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = presentation.message {
                    PopupPlainSection {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if presentation.showsSummary, let summary = presentedLocalUsageSummary {
                    CodexLocalUsageCardView(
                        summary: summary,
                        folderPath: model.previewModeEnabled
                            ? nil : (model.codexSessionsPath ?? "~/.codex/sessions")
                    )
                }
                if presentation.showsFolderAction {
                    Button("Choose Sessions Folder") {
                        model.chooseCodexSessionsFolder()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    /// The one refresh location, beside the check age.
    private var footer: some View {
        HStack(alignment: .center, spacing: 8) {
            if showsCheckAge {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(checkAgeText(now: context.date))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("mac.popup.checkAge")
                }
            }

            PopupFooterControl(
                title: "Settings",
                systemImage: "gearshape",
                tone: .secondary,
                accessibilityIdentifier: "mac.popup.settings",
                expands: showsCheckAge == false
            ) {
                onOpenSettings()
            }

            PopupFooterControl(
                title: isRefreshingNow ? "Checking…" : "Refresh",
                systemImage: "arrow.clockwise",
                tone: usesMonochromeRecoveryControls ? .secondary : .primary,
                accessibilityIdentifier: "mac.popup.refresh",
                expands: showsCheckAge == false
            ) {
                refreshNow()
            }
            .disabled(isRefreshingNow)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var showsCheckAge: Bool {
        guard model.refreshesAPIOnly == false else { return false }
        return model.lastUpdatedAt != nil || presentedSnapshot != nil
    }

    private func checkAgeText(now: Date) -> String {
        CodexTimeText.checkedText(model.lastUpdatedAt, now: now) + (isRefreshingNow ? " · Updating…" : "")
    }

    private var isRefreshingNow: Bool {
        model.refreshesAPIOnly ? model.apiMonitor.isRefreshing : model.isRefreshing
    }

    private func refreshNow() {
        guard isRefreshingNow == false else { return }
        if model.refreshesAPIOnly {
            showsRefreshNotice = true
            model.apiMonitor.refresh()
        } else {
            Task { await model.refreshNow(manual: true) }
        }
    }

    private var usesMonochromeRecoveryControls: Bool {
        guard presentedSnapshot == nil else { return false }
        return model.lastError != nil || (
            model.hasResolvedAuthState && model.isSignedIn == false
        )
    }

    private func showsHistorySection(_ history: [CodexUsageHistorySample]) -> Bool {
        PopupPresentation.showsHistorySection(
            readingCount: history.count,
            hasFailure: model.usageHistoryFailure != nil,
            unassignedCount: presentedUnassignedCount
        )
    }

    private var presentedSnapshot: CodexSnapshot? {
        if model.previewModeEnabled {
            return model.snapshot ?? CodexPreviewData.snapshot(now: previewReferenceDate)
        }
        return model.snapshot
    }

    /// Filters the stored history at each call, so `popupContent` calls it once and passes it on.
    private var presentedHistory: [CodexUsageHistorySample] {
        if model.previewModeEnabled {
            return model.usageHistory.isEmpty
                ? CodexPreviewData.history(now: previewReferenceDate) : model.usageHistory
        }
        // History belongs to the signed-in account; with no account there is no series, and
        // legacy unassigned readings never stand in for one.
        guard model.snapshot != nil || model.isSignedIn else { return [] }
        return keepAssignedReadings(model.usageHistory)
    }

    private var presentedUnassignedCount: Int {
        model.previewModeEnabled ? 0 : model.unassignedHistoryCount
    }

    private var presentedLocalUsageSummary: CodexLocalUsageSummary? {
        if model.previewModeEnabled {
            return model.localUsageSummary ?? CodexPreviewData.localUsageSummary(now: previewReferenceDate)
        }
        return model.localUsageSummary
    }

    private var presentedSummary: PopupSummaryPresentation? {
        let fallback = PopupPresentation.summary(
            snapshot: presentedSnapshot,
            insights: model.usageInsights,
            showFiveHour: model.showFiveHourInMenubar
        )
        let summary = CodexLocalIntelligence.popupSummary(
            insights: model.usageInsights,
            localUsage: presentedLocalUsageSummary,
            fallback: fallback
        )
        guard let summary else { return nil }
        return model.isSummarySnoozed(summary) ? nil : summary
    }
}

private struct PopupFooterControl: View {
    enum Tone {
        case primary
        case secondary
    }

    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let systemImage: String
    let tone: Tone
    let accessibilityIdentifier: String
    var expands = true
    let action: () -> Void

    var body: some View {
        PopupAppKitButton(
            title: title,
            systemImage: systemImage,
            tone: tone == .primary ? .primary : .secondary,
            minimumWidth: expands ? 92 : 84,
            accessibilityIdentifier: accessibilityIdentifier,
            isEnabled: isEnabled,
            action: action
        )
        .frame(maxWidth: expands ? .infinity : nil, minHeight: GlassTokens.pillHeight)
    }
}

/// A compact destination row that reveals its detail below. Collapsed, it costs one line, so
/// the primary figures stay in the first view.
private struct PopupDetailDisclosure<Content: View>: View {
    let title: String
    let trailing: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            content()
                .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                Text(trailing)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(.rect)
            .onTapGesture { isExpanded.toggle() }
        }
        .accessibilityIdentifier("mac.popup.disclosure.\(title)")
    }
}

struct PopupLoadingBar: View {
    var monochrome = false

    var body: some View {
        ProgressView()
            .progressViewStyle(.linear)
            .tint(monochrome ? Color.secondary : CodexTheme.accent)
    }
}


/// Marks preview readings and gives an obvious way back to live monitoring.
struct PopupSampleDataBanner: View {
    let onExit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Label("Sample data", systemImage: "testtube.2")
                .font(.callout.weight(.semibold))
            Spacer(minLength: 8)
            Button("Leave sample data", action: onExit)
                .controlSize(.small)
                .accessibilityIdentifier("mac.popup.leaveSampleData")
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
