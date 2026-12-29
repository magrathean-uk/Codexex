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
    let shouldDim: Bool
    /// When the item changes although nothing new was read; nil when only a model change can alter it.
    let nextTimedUpdate: Date?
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
            let rawTitle = balance.map {
                $0.hasNoPrepaidCredits ? "No prepaid credits" : OpenAIAPIFormatting.compactBalance($0.remainingUSD)
            } ?? (monitor.needsReconnect ? "Reconnect API" : "API")
            // With an API key this text only explains why there is no balance; no check has failed.
            let balanceError = monitor.unofficialBalanceEnabled && monitor.keyKind == .billingSession ? monitor.balanceError : nil
            title = StatusBarLabel.boundedTitle(rawTitle)
            isRefreshing = monitor.isRefreshing
            hasError = monitor.error != nil || balanceError != nil
            // The balance ages by the same limit as the quota.
            let freshness = CodexQuotaFreshness(
                observedAt: balance?.fetchedAt, ageLimit: model.quotaFreshness.ageLimit)
            isStale = freshness.isStale(at: now)
            nextTimedUpdate = freshness.nextDeadline(after: now)
            severity = nil
            shouldDim = !monitor.isValidated || isStale
            apiError = monitor.error ?? balanceError
            apiIsValidated = monitor.isValidated
            apiKeyKind = monitor.keyKind
            sourceStatus = monitor.isValidated ? (balance == nil ? "Verified" : "Live") : "Not verified"
            var lines = ["Codexex API", monitor.keyKind == .billingSession ? "Unofficial billing session" : "API key connection"]
            if let balance {
                let balanceText = balance.hasNoPrepaidCredits ? rawTitle : "\(rawTitle) remaining"
                lines.append("\(balanceText) · checked \(StatusBarLabel.absoluteTime(balance.fetchedAt))")
            }
            lines.append(monitor.isValidated ? "Connection verified" : "Connection not verified")
            if let apiError { lines.append("Last check failed: \(apiError)") }
            else if isStale { lines.append("This balance is out of date.") }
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
        let awaited = StatusBarLabel.awaitedResets(
            snapshot: model.snapshot,
            showFiveHour: model.showFiveHourInMenubar,
            showWeekly: model.showWeeklyInMenubar,
            now: now
        )
        nextTimedUpdate = StatusBarLabel.nextTitleChange(awaited: awaited, now: now)
        let baseTitle = StatusBarLabel.makeTitle(
            snapshot: model.snapshot,
            isRefreshing: model.isRefreshing,
            hasError: hasError,
            displayMode: model.menuBarDisplayMode,
            showFiveHour: model.showFiveHourInMenubar,
            showWeekly: model.showWeeklyInMenubar,
            insights: model.usageInsights,
            isSignedOut: signedOut,
            awaited: awaited,
            now: now
        )
        let sourcedTitle = model.previewModeEnabled ? "Sample " + baseTitle : baseTitle
        // A failed check with a reading on screen is marked in the title, not only by the image.
        title = StatusBarLabel.boundedTitle(hasError && model.snapshot != nil ? sourcedTitle + " !" : sourcedTitle)
        isRefreshing = model.isRefreshing
        isStale = model.isDataStale
        // Kept during a check, so the dot stays; `isStale` still withholds it from an old reading.
        severity = hasError ? nil : model.popupSummary?.severity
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
    let hasVisibleSummary: Bool
    let hasAPICard: Bool
    let hasAPIBalance: Bool
    let isAPIOnly: Bool
    let hasError: Bool
    let hasHistoryFailure: Bool
    let hasUnassignedHistory: Bool
    let appearance: CodexAppearanceMode
    /// The room on the screen that holds the menu bar item, which differs between displays.
    let maxHeight: CGFloat

    /// Used only if the controller is already gone; never compared against a real state.
    static let placeholder = CodexPopupSizingState()

    private init() {
        hasStatusCard = false
        hasLocalUsageCard = false
        limitCount = 0
        hasHistory = false
        hasVisibleSummary = false
        hasAPICard = false
        hasAPIBalance = false
        isAPIOnly = false
        hasError = false
        hasHistoryFailure = false
        hasUnassignedHistory = false
        appearance = .system
        maxHeight = 0
    }

    @MainActor
    init(model: CodexMenuBarModel, maxHeight: CGFloat) {
        self.maxHeight = maxHeight
        hasAPICard = !model.previewModeEnabled && model.apiMonitor.hasKey
        hasAPIBalance = model.apiMonitor.balance != nil
        isAPIOnly = !model.previewModeEnabled && model.snapshot == nil && model.apiMonitor.hasKey
        hasStatusCard = model.shouldShowStatusCard
        hasLocalUsageCard = model.localUsageSummary != nil
        limitCount = model.snapshot?.limits.count ?? 0
        hasHistory = model.usageHistory.isEmpty == false
        hasVisibleSummary = model.popupSummary.map { !model.isSummarySnoozed($0) } ?? false
        hasError = model.lastError != nil || model.apiMonitor.error != nil
        hasHistoryFailure = model.usageHistoryFailure != nil
        hasUnassignedHistory = !model.previewModeEnabled && model.unassignedHistoryCount > 0
        appearance = model.appearanceMode
    }
}
#endif
