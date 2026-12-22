#if os(macOS)
import Foundation

extension CodexMenuBarModel {
    /// The selected folder with what was read from it; a previous folder's coverage never appears here.
    var localUsageSettingsDetail: String {
        let path = codexSessionsPath ?? "~/.codex/sessions"
        let presentation = CodexLocalUsagePresentation.resolve(
            summary: localUsageSummary, loadState: localUsageLoadState)
        if presentation.showsSummary, let summary = localUsageSummary {
            return "\(path) · \(summary.coverage.label)"
        }
        return "\(path) · \(presentation.message ?? presentation.scopeText)"
    }

    var canStartChatGPTSignIn: Bool {
        isAuthBusy == false
            && authFlowID == nil
            && !(hasResolvedAuthState == false && isRefreshing)
    }

    var canCheckPendingChatGPTSignIn: Bool {
        authFlowID != nil && previewModeEnabled == false && isAuthBusy == false
    }

    /// Nothing is connected yet. An API key that is already saved counts as a finished setup.
    var needsSetup: Bool {
        hasCompletedOnboarding == false && apiMonitor.hasKey == false
    }

    /// Without a ChatGPT sign-in, the popup's Refresh checks the saved API connection. A ChatGPT check that failed
    /// or has not been answered is tried again instead.
    var refreshesAPIOnly: Bool {
        previewModeEnabled == false
            && snapshot == nil
            && isSignedIn == false
            && hasResolvedAuthState
            && lastError == nil
            && apiMonitor.hasKey
    }

    var shouldShowStatusCard: Bool {
        if previewModeEnabled,
           snapshot != nil,
           authDeviceCode == nil,
           isSigningIn == false,
           lastError == nil {
            return false
        }
        return snapshot == nil || authDeviceCode != nil || isSigningIn || lastError != nil
    }

    var statusCardTitle: String {
        if previewModeEnabled {
            return "Preview Mode"
        }
        if authDeviceCode != nil {
            return isSigningIn ? "Waiting for approval" : "Finish sign-in"
        }
        if isSigningOut {
            return "Signing out"
        }
        if isSigningIn {
            return "Signing in"
        }
        if lastError != nil, snapshot == nil {
            return "Couldn’t load quota"
        }
        if isSignedIn == false, hasResolvedAuthState {
            return "Sign in required"
        }
        if isRefreshing {
            return "Checking quota"
        }
        if snapshot == nil {
            return "Waiting for quota data"
        }
        if lastError != nil {
            return "Last check failed"
        }
        return "Account"
    }

    var statusCardMessage: String {
        if let code = authDeviceCode {
            if isSigningIn {
                return "Use code \(code) in your browser. This check will stop on its own so you can try again here."
            }
            return "Use code \(code) in your browser, then check status here."
        }
        if let lastError {
            return userFacingStatusMessage(for: lastError)
        }
        if isRefreshing, snapshot == nil, isSignedIn || hasResolvedAuthState == false {
            return "Reading current limits."
        }
        return authStatusMessage
    }

    var accountHeadline: String {
        if previewModeEnabled {
            return "Preview Mode"
        }
        if authDeviceCode != nil {
            return isSigningIn ? "Waiting for approval" : "Open browser"
        }
        if isSigningOut {
            return "Signing out"
        }
        if isSigningIn {
            return "Signing in"
        }
        if let snapshot,
           let email = snapshot.account.email,
           email.isEmpty == false {
            return email
        }
        if isSignedIn {
            return "Signed in"
        }
        if hasResolvedAuthState {
            return "Not signed in"
        }
        return "Checking"
    }

    /// Shown under the identity once connected, so the account is named once, then its plan.
    var connectedPlanText: String {
        if previewModeEnabled { return "Sample data" }
        return snapshot?.account.displayPlan.map { "\($0) plan" } ?? "Subscription"
    }

    var accountDetail: String? {
        if previewModeEnabled {
            return "Sample data is active. Leave Preview Mode to read your live quota."
        }
        if let deviceCode = authDeviceCode {
            if isSigningIn {
                return "Code \(deviceCode) · Waiting for approval in your browser."
            }
            return "Code \(deviceCode) · Open your browser, approve sign-in, then check status here."
        }
        if isSigningOut {
            return "Finishing account sign-out."
        }
        if isSigningIn {
            return "Requesting a device code from ChatGPT."
        }
        if let snapshot {
            return snapshot.account.displaySubtitle
        }
        if let lastError {
            return lastError
        }
        if hasResolvedAuthState {
            return "Sign in to load quota."
        }
        return nil
    }

    private func userFacingStatusMessage(for error: String) -> String {
        let lowercased = error.lowercased()
        if lowercased.contains("codexex-helper") || lowercased.contains("embedded helper") {
            return "Codexex couldn’t start its bundled helper. Reopen the app or refresh quota."
        }
        return error
    }
}
#endif
