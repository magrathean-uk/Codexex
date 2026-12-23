#if os(macOS)
import Foundation
import CodexMeterCore

struct CodexStatusItemViewState: Equatable {
    let title: String
    let tooltip: String
    let isRefreshing: Bool
    let hasError: Bool
    let isStale: Bool
    let severity: CodexQuotaSeverity?
    let showsOpenAILogo: Bool
    let shouldDim: Bool
    /// API connection details are part of the state so an error, a validation or a key-kind
    /// change updates the item even when the balance itself is unchanged.
    let apiError: String?
    let apiIsValidated: Bool
    let apiKeyKind: OpenAIAPIKeyKind?
    /// What VoiceOver reads when nothing is wrong. "Live" is kept for a current, real reading.
    let sourceStatus: String

    var accessibilityValue: String {
        let status: String
        if isRefreshing { status = "Refreshing" }
        else if hasError { status = "Issue" }
        else if isStale { status = "Stale" }
        else if let severity { status = severity.title }
        else { status = sourceStatus }
        return "\(title), \(status)"
    }

    @MainActor
    init(model: CodexMenuBarModel, now: Date = Date()) {
        let signedOut = !model.previewModeEnabled && model.hasResolvedAuthState && !model.isSignedIn && model.snapshot == nil
        // A failed ChatGPT check leaves the sign-in unknown; it does not hide a verified API connection.
        let unresolvedFailure = model.hasResolvedAuthState ? nil : model.lastError
        let canShowAPI = model.hasResolvedAuthState || (unresolvedFailure != nil && model.apiMonitor.isValidated)
        if !model.previewModeEnabled, canShowAPI, !model.isSignedIn, model.apiMonitor.hasKey {
            let monitor = model.apiMonitor
            let balance = monitor.unofficialBalanceEnabled ? monitor.balance : nil
            let rawTitle = balance.map { $0.remainingUSD.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))) }
                ?? (monitor.keyKind == .billingSession ? "Reconnect API" : "API")
            // With an API key this text only explains why there is no balance; no check has failed.
            let balanceError = monitor.unofficialBalanceEnabled && monitor.keyKind == .billingSession ? monitor.balanceError : nil
            title = StatusBarLabel.boundedTitle(rawTitle)
            isRefreshing = monitor.isRefreshing
            hasError = monitor.error != nil || balanceError != nil
            isStale = balance.map { now.timeIntervalSince($0.fetchedAt) > 600 } ?? false
            severity = nil
            showsOpenAILogo = true
            shouldDim = !monitor.isValidated
            apiError = monitor.error ?? balanceError
            apiIsValidated = monitor.isValidated
            apiKeyKind = monitor.keyKind
            sourceStatus = monitor.isValidated ? (balance == nil ? "Verified" : "Live") : "Not verified"
            var lines = ["Codexex API", monitor.keyKind == .billingSession ? "Unofficial billing session" : "API key connection"]
            if let balance {
                lines.append("\(rawTitle) remaining · checked \(CodexTimeText.dayAndClock(balance.fetchedAt, now: now))")
            }
            lines.append(monitor.isValidated ? "Connection verified" : "Connection not verified")
            if let apiError { lines.append("Last check failed: \(apiError)") }
            if let expired = model.expiredSignInMessage { lines.append(expired) }
            if let unresolvedFailure { lines.append("ChatGPT check failed: \(unresolvedFailure)") }
            tooltip = lines.joined(separator: "\n")
            return
        }
        apiError = nil
        apiIsValidated = false
        apiKeyKind = nil
        sourceStatus = model.previewModeEnabled ? "Sample data"
            : signedOut ? "Not signed in"
            : model.snapshot == nil ? "No reading" : "Live"
        hasError = model.lastError != nil
        showsOpenAILogo = true
        let baseTitle = StatusBarLabel.makeTitle(
            snapshot: model.snapshot,
            isRefreshing: model.isRefreshing,
            hasError: hasError,
            displayMode: model.menuBarDisplayMode,
            showFiveHour: model.showFiveHourInMenubar,
            showWeekly: model.showWeeklyInMenubar,
            insights: model.usageInsights,
            isSignedOut: signedOut
        )
        let sourcedTitle = model.previewModeEnabled ? "Sample " + baseTitle : baseTitle
        // A failed check with a reading on screen is marked in the title, not by swapping the logo.
        title = StatusBarLabel.boundedTitle(hasError && model.snapshot != nil ? sourcedTitle + " !" : sourcedTitle)
        isRefreshing = model.isRefreshing
        isStale = model.isDataStale
        severity = hasError || model.isRefreshing ? nil : model.popupSummary?.severity
        shouldDim = model.shouldDimStatusItem
        let details = StatusBarLabel.tooltip(
            snapshot: model.snapshot,
            direction: model.menuBarDisplayMode.displayDirection,
            displayMode: model.menuBarDisplayMode,
            insights: model.usageInsights,
            lastUpdatedAt: model.lastUpdatedAt,
            isRefreshing: model.isRefreshing,
            errorText: model.lastError,
            isStale: model.isDataStale,
            isSignedOut: signedOut,
            now: now
        )
        tooltip = model.previewModeEnabled ? "Sample data\n" + details : details
    }
}

/// Inputs that change what the popup shows, and so how tall it is. Background history appends and
/// local indexing progress are deliberately absent: they change figures, not the layout, and
/// real height changes are reported by the content itself.
struct CodexPopupSizingState: Equatable {
    let hasStatusCard: Bool
    let hasLocalUsageCard: Bool
    let limitCount: Int
    let hasHistory: Bool
    let showHistory: Bool
    let showHistoryChart: Bool
    let hasVisibleSummary: Bool
    let hasAPICard: Bool
    let hasAPIBalance: Bool
    let isAPIOnly: Bool
    let hasError: Bool
    let hasHistoryFailure: Bool
    let appearance: CodexAppearanceMode

    /// Used only if the controller is already gone; never compared against a real state.
    static let placeholder = CodexPopupSizingState()

    private init() {
        hasStatusCard = false
        hasLocalUsageCard = false
        limitCount = 0
        hasHistory = false
        showHistory = false
        showHistoryChart = false
        hasVisibleSummary = false
        hasAPICard = false
        hasAPIBalance = false
        isAPIOnly = false
        hasError = false
        hasHistoryFailure = false
        appearance = .system
    }

    @MainActor
    init(model: CodexMenuBarModel) {
        hasAPICard = !model.previewModeEnabled && model.apiMonitor.hasKey
        hasAPIBalance = model.apiMonitor.balance != nil
        isAPIOnly = !model.previewModeEnabled && model.snapshot == nil && model.apiMonitor.hasKey
        hasStatusCard = model.shouldShowStatusCard
        hasLocalUsageCard = model.localUsageSummary != nil
        limitCount = model.snapshot?.limits.count ?? 0
        hasHistory = model.usageHistory.isEmpty == false
        showHistory = model.showHistoryEnabled
        showHistoryChart = model.showHistoryChartEnabled
        hasVisibleSummary = model.popupSummary != nil && model.isCurrentSummarySnoozed == false
        hasError = model.lastError != nil || model.apiMonitor.error != nil
        hasHistoryFailure = model.usageHistoryFailure != nil
        appearance = model.appearanceMode
    }
}
#endif
