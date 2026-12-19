#if os(macOS)
import Foundation
import Observation
import SwiftUI
import CodexMeterCore

enum PopupRootDisplayMode {
    case live
    case settingsPreview
}

struct PopupRootView: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Bindable var model: CodexMenuBarModel
    @State private var showsLocalUsageDetails = false
    @State private var showsHistoryDetails = false
    @State private var mainContentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var bannerHeight: CGFloat = 0
    var onOpenSettings: () -> Void = {}
    /// Height the hosting window can give this popup; the scroll fallback is sized from it.
    var availableHeight: CGFloat = GlassTokens.popupMaxHeight
    /// Called when the content's real height changes (disclosure, wrapped text), so a visible
    /// popup can be fitted again.
    var onContentSizeChange: () -> Void = {}
    var displayMode: PopupRootDisplayMode = .live
    var reduceMotionOverride: Bool?
    private let previewReferenceDate: Date

    init(
        model: CodexMenuBarModel,
        onOpenSettings: @escaping () -> Void = {},
        displayMode: PopupRootDisplayMode = .live,
        reduceMotionOverride: Bool? = nil,
        previewReferenceDate: Date = Date(),
        availableHeight: CGFloat = GlassTokens.popupMaxHeight,
        onContentSizeChange: @escaping () -> Void = {}
    ) {
        self.availableHeight = availableHeight
        self.onContentSizeChange = onContentSizeChange
        self.model = model
        self.onOpenSettings = onOpenSettings
        self.displayMode = displayMode
        self.reduceMotionOverride = reduceMotionOverride
        self.previewReferenceDate = previewReferenceDate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.previewModeEnabled, displayMode == .live {
                PopupSampleDataBanner { model.disablePreviewMode() }
                    .padding(.horizontal, GlassTokens.pagePadding)
                    .padding(.top, GlassTokens.pagePadding)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { bannerHeight = $0 }
            }
            popupContent
        }
        .frame(width: GlassTokens.popupWidth, alignment: .topLeading)
        .frame(maxHeight: displayMode == .live ? availableHeight : nil, alignment: .topLeading)
        .preferredColorScheme(model.appearanceMode.colorScheme)
        .onAppear {
            model.setReduceMotionEnabled(reduceMotionEnabled)
        }
        .onChange(of: accessibilityReduceMotion) { _, newValue in
            guard reduceMotionOverride == nil else { return }
            model.setReduceMotionEnabled(newValue)
        }
        .onChange(of: contentHeight) { _, _ in
            onContentSizeChange()
        }
    }

    /// Height of everything that is not the scrolling body, so the scroll fallback is sized from
    /// the real available height instead of a fixed reserve.
    private var fixedChromeHeight: CGFloat {
        let footer = footerHeight > 0 ? footerHeight : GlassTokens.popupFooterReservedHeight
        return footer + bannerHeight
    }

    private var contentHeight: CGFloat { mainContentHeight + fixedChromeHeight }

    private var scrollBodyMaxHeight: CGFloat {
        CodexPopoverSizing.scrollBodyHeight(
            availableHeight: availableHeight,
            fixedChromeHeight: fixedChromeHeight
        )
    }

    private var reduceMotionEnabled: Bool {
        reduceMotionOverride ?? accessibilityReduceMotion
    }

    private var popupContent: some View {
        Group {
            if displayMode == .live {
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        paddedMainContent
                        paddedFooter
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 0) {
                        scrollableMainContent
                        paddedFooter
                    }
                }
            } else {
                scrollableMainContent
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private var paddedMainContent: some View {
        mainContent
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { mainContentHeight = $0 }
            .padding(.horizontal, GlassTokens.pagePadding)
            .padding(.top, GlassTokens.pagePadding)
            .padding(.bottom, GlassTokens.contentSpacing / 2)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var scrollableMainContent: some View {
        ScrollView {
            paddedMainContent
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: displayMode == .live ? scrollBodyMaxHeight : GlassTokens.popupMaxHeight - GlassTokens.popupFooterReservedHeight)
    }

    private var paddedFooter: some View {
        footer
            .padding(.horizontal, GlassTokens.pagePadding)
            .padding(.bottom, GlassTokens.pagePadding)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { footerHeight = $0 }
    }

    /// Every source is its own conditional section: connection state, allowance, forecast,
    /// then the compact History and Local activity destinations.
    private var mainContent: some View {
        VStack(alignment: .leading, spacing: GlassTokens.contentSpacing) {
            if showsAPISection, presentedSnapshot == nil {
                OpenAIMonitorView(monitor: model.apiMonitor, configuration: false)
            }
            if shouldShowStatusCard, shouldShowStatusCardForConnections {
                PopupStatusCardView(model: model)
            }

            if let snapshot = presentedSnapshot {
                PopupResetDashboardView(
                    model: model,
                    snapshot: snapshot,
                    onOpenSettings: onOpenSettings
                )
            }

            if let summary = presentedSummary {
                PopupSummaryCardView(
                    summary: summary,
                    performAction: performSummaryAction(_:),
                    onSnooze: displayMode == .live ? { model.snoozeSummary(summary) } : nil
                )
            }

            if showHistorySection {
                historySection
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
        displayMode == .live && !model.previewModeEnabled && model.apiMonitor.hasKey
    }

    /// An API-only user with nothing to recover stays out of the ChatGPT status card; a pending
    /// approval, a sign-in in progress or an error always reaches it.
    private var shouldShowStatusCardForConnections: Bool {
        model.isSignedIn
            || model.previewModeEnabled
            || model.apiMonitor.hasKey == false
            || model.authDeviceCode != nil
            || model.isSigningIn
            || model.lastError != nil
    }

    private var shouldShowLocalUsageSection: Bool {
        if displayMode == .settingsPreview {
            return presentedLocalUsageSummary != nil
        }
        return model.localUsageSummary != nil || model.localUsageLoadState != .idle
    }

    private var historySection: some View {
        PopupDetailDisclosure(
            title: "History",
            trailing: historyScopeText,
            isExpanded: $showsHistoryDetails
        ) {
            UsageHistoryCardView(
                samples: presentedHistory,
                showsChart: model.showHistoryChartEnabled,
                historyMode: model.defaultHistoryMode,
                showPaceConfidence: model.showPaceConfidence,
                showFiveHour: showsFiveHourHistory,
                resetDisplayStyle: model.resetDisplayStyle,
                historyFailure: displayMode == .live ? model.usageHistoryFailure : nil,
                expectedResetAt: presentedSnapshot?.codexLimit?.resolvedPeriods.weekly?.resetsAt,
                onHistoryModeChange: { model.setDefaultHistoryMode($0) }
            )
        }
    }

    /// Recorded five-hour observations are shown whatever the menu bar switch says.
    private var showsFiveHourHistory: Bool {
        model.showFiveHourInMenubar || presentedHistory.contains { $0.fiveHour != nil }
    }

    private var historyScopeText: String {
        if displayMode == .live, model.usageHistoryFailure != nil, presentedHistory.isEmpty {
            return "Unavailable"
        }
        let count = presentedHistory.count
        return count == 1 ? "1 reading" : "\(count) readings"
    }

    private var localUsageSection: some View {
        PopupDetailDisclosure(
            title: "Local activity",
            trailing: localUsageScopeText,
            isExpanded: $showsLocalUsageDetails
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if let message = localUsageUnavailableMessage {
                    PopupPlainSection {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(message)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Choose Sessions Folder") {
                                model.chooseCodexSessionsFolder()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                if let summary = presentedLocalUsageSummary {
                    CodexLocalUsageCardView(summary: summary) {
                        model.chooseCodexSessionsFolder()
                    }
                } else {
                    PopupPlainSection {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.localUsageLoadState.statusText)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Choose Sessions Folder") {
                                model.chooseCodexSessionsFolder()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private var localUsageScopeText: String {
        if localUsageUnavailableMessage != nil {
            return "Access needed"
        }
        if let summary = presentedLocalUsageSummary {
            return summary.coverage.label
        }
        return model.localUsageLoadState.statusText
    }

    private var localUsageUnavailableMessage: String? {
        guard displayMode == .live,
              case .unavailable(let message) = model.localUsageLoadState else {
            return nil
        }
        return message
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
        guard displayMode == .settingsPreview || refreshesAPIOnly == false else { return false }
        return presentedLastUpdatedAt != nil || presentedSnapshot != nil
    }

    private func checkAgeText(now: Date) -> String {
        CodexTimeText.checkedText(presentedLastUpdatedAt, now: now) + (isRefreshingNow ? " · Updating…" : "")
    }

    /// With no ChatGPT reading and a saved API connection, the footer refreshes that connection.
    private var refreshesAPIOnly: Bool {
        displayMode == .live
            && !model.previewModeEnabled
            && model.snapshot == nil
            && model.isSignedIn == false
            && model.apiMonitor.hasKey
    }

    private var isRefreshingNow: Bool {
        refreshesAPIOnly ? model.apiMonitor.isRefreshing : model.isRefreshing
    }

    private func refreshNow() {
        guard isRefreshingNow == false else { return }
        if refreshesAPIOnly {
            model.apiMonitor.refresh()
        } else {
            Task { await model.refreshNow(manual: true) }
        }
    }

    private var usesMonochromeRecoveryControls: Bool {
        guard displayMode == .live, presentedSnapshot == nil else { return false }
        return model.lastError != nil || (
            model.hasResolvedAuthState && model.isSignedIn == false
        )
    }

    private var showHistorySection: Bool {
        guard model.showHistoryEnabled else { return false }
        if presentedHistory.isEmpty == false { return true }
        return displayMode == .live && model.usageHistoryFailure != nil
    }

    private var shouldShowStatusCard: Bool {
        displayMode == .live && model.shouldShowStatusCard
    }

    private var presentedSnapshot: CodexSnapshot? {
        if displayMode == .settingsPreview {
            return model.snapshot ?? CodexPreviewData.snapshot(now: previewReferenceDate)
        }
        if model.previewModeEnabled {
            return model.snapshot ?? CodexPreviewData.snapshot(now: previewReferenceDate)
        }
        return model.snapshot
    }

    private var presentedHistory: [CodexUsageHistorySample] {
        if displayMode == .settingsPreview,
           model.usageHistory.isEmpty,
           model.snapshot == nil {
            return CodexPreviewData.history(now: previewReferenceDate)
        }
        if displayMode == .live,
           model.previewModeEnabled,
           model.usageHistory.isEmpty {
            return CodexPreviewData.history(now: previewReferenceDate)
        }
        if displayMode == .live, !model.previewModeEnabled {
            // History belongs to the signed-in account; with no account there is no series, and
            // legacy unassigned readings never stand in for one.
            guard model.snapshot != nil || model.isSignedIn else { return [] }
            return model.usageHistory.filter { $0.accountScope != nil }
        }
        return model.usageHistory
    }

    private var presentedInsights: CodexUsageInsights? {
        if displayMode == .live {
            return model.usageInsights
        }
        return CodexUsageHistoryAnalytics.insights(
            snapshot: presentedSnapshot,
            samples: presentedHistory,
            now: presentedLastUpdatedAt ?? previewReferenceDate
        )
    }

    private var presentedLocalUsageSummary: CodexLocalUsageSummary? {
        if displayMode == .settingsPreview,
           model.localUsageSummary == nil {
            return CodexPreviewData.localUsageSummary(now: previewReferenceDate)
        }
        if displayMode == .live,
           model.previewModeEnabled {
            return model.localUsageSummary ?? CodexPreviewData.localUsageSummary(now: previewReferenceDate)
        }
        return model.localUsageSummary
    }

    private var presentedSummary: PopupSummaryPresentation? {
        let fallback = PopupPresentation.summary(
            snapshot: presentedSnapshot,
            insights: presentedInsights,
            previewModeEnabled: displayMode == .live && model.previewModeEnabled,
            hasRefreshIssue: displayMode == .live && model.lastError != nil,
            showFiveHour: model.showFiveHourInMenubar
        )
        let summary = CodexLocalIntelligence.popupSummary(
            insights: presentedInsights,
            localUsage: presentedLocalUsageSummary,
            fallback: fallback
        )
        guard displayMode == .live, let summary else { return summary }
        return model.isSummarySnoozed(summary) ? nil : summary
    }

    private var presentedLastUpdatedAt: Date? {
        if displayMode == .settingsPreview {
            return model.lastUpdatedAt ?? previewReferenceDate
        }
        return model.lastUpdatedAt
    }

    private func performSummaryAction(_ action: PopupSummaryAction) {
        switch action {
        case .openSettings:
            onOpenSettings()
        case .refresh:
            Task { await model.refreshNow(manual: true) }
        case .useSampleData:
            model.enablePreviewMode()
        }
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
