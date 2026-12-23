#if os(macOS)
import AppKit
import CodexMeterCore
import Observation
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case accounts, general, appearance, data, about
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var systemImage: String {
        switch self {
        case .accounts: "person.crop.circle"
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .data: "folder"
        case .about: "info.circle"
        }
    }
}

enum SettingsAccountDestination: String, Hashable { case subscription, api }

/// Settings use the system split view, sidebar, grouped form, toolbar title and back navigation.
struct SettingsRootView: View {
    @Bindable var model: CodexMenuBarModel
    @State private var selection: SettingsSection
    @State private var accountPath: [SettingsAccountDestination]
    @AppStorage(CodexDiscreetPreference.defaultsKey) private var discreetExternalSummary = false
    @State private var isShowingResetConfirmation = false
    @State private var resetErrorMessage: String?
    @State private var isResetting = false
    @State private var isShowingNotices = false

    init(
        model: CodexMenuBarModel, initialSection: SettingsSection = .accounts,
        initialAccount: SettingsAccountDestination? = nil
    ) {
        self.model = model
        _selection = State(initialValue: initialSection)
        _accountPath = State(initialValue: initialAccount.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationSplitView {
            List(
                SettingsSection.allCases,
                selection: Binding<SettingsSection?>(
                    get: { selection }, set: { if let value = $0 { selection = value } }
                )
            ) { section in
                Label(section.title, systemImage: section.systemImage).tag(section)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 260)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack(path: $accountPath) {
                content
                    .formStyle(.grouped)
                    .navigationTitle(selection.title)
                    .navigationDestination(for: SettingsAccountDestination.self) { destination in
                        accountDetail(destination)
                            .formStyle(.grouped)
                    }
            }
            .id(selection)
        }
        .frame(minWidth: 760, minHeight: 540)
        .tint(CodexTheme.actionTint)
        .preferredColorScheme(model.appearanceMode.colorScheme)
        .onChange(of: selection) { _, _ in accountPath = [] }
        .alert("Reset Codexex?", isPresented: $isShowingResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset App", role: .destructive) {
                isResetting = true
                // Display updates stop before anything is deleted, so nothing rewrites the data.
                model.beginAppReset()
                Task { @MainActor in
                    if let helperFailure = await model.clearHelperStateForAppReset() {
                        model.cancelAppReset()
                        resetErrorMessage = helperFailure
                        isResetting = false
                        return
                    }
                    let result = CodexAppResetter.resetAndQuit(
                        finish: { model.finishAppReset() },
                        resume: { model.cancelAppReset() }
                    )
                    if result.succeeded == false {
                        resetErrorMessage = result.message
                        isResetting = false
                    }
                }
            }
        } message: {
            Text(
                "This deletes sign-in, settings, preview state, history, and helper data. Codexex will quit after reset."
            )
        }
        .alert(
            "Reset incomplete",
            isPresented: Binding(
                get: { resetErrorMessage != nil },
                set: { if $0 == false { resetErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { resetErrorMessage = nil }
        } message: {
            Text(
                (resetErrorMessage ?? "Codexex could not finish the reset.")
                    + " The reset is incomplete and some data has already been removed. Choose Reset again to finish it."
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .accounts: accountsSection
        case .general: generalSection
        case .appearance: appearanceSection
        case .data: dataSection
        case .about: aboutSection
        }
    }

    // MARK: Accounts

    private var accountsSection: some View {
        Form {
            Section("Connections") {
                NavigationLink(value: SettingsAccountDestination.subscription) {
                    SettingsRowLabel(
                        "ChatGPT subscription",
                        detail: model.previewModeEnabled
                            ? "Preview"
                            : model.isSignedIn ? model.accountHeadline : signedOutStatus,
                        systemImage: "person.crop.circle")
                }
                NavigationLink(value: SettingsAccountDestination.api) {
                    SettingsRowLabel(
                        "OpenAI API",
                        detail: apiStatus,
                        systemImage: "chart.bar.xaxis")
                }
            }
            Section("Preview") {
                Toggle(
                    isOn: Binding(
                        get: { model.previewModeEnabled },
                        set: { value in
                            if value {
                                model.enablePreviewMode()
                            } else {
                                model.disablePreviewMode()
                            }
                        })
                ) {
                    SettingsRowLabel(
                        "Sample data", detail: "Explore the app without a connection.",
                        systemImage: "square.stack.3d.up")
                }
                .disabled(model.isAuthBusy)
            }
        }
    }

    /// "Not connected" only once a check has said so; a failed first check says nothing about the sign-in.
    private var signedOutStatus: String {
        if model.hasResolvedAuthState { return "Not connected" }
        return model.isRefreshing ? "Checking…" : "Could not check"
    }

    /// A saved key stays saved while it is unchecked or its last check failed.
    private var apiStatus: String {
        if model.previewModeEnabled { return "Preview" }
        if model.apiMonitor.isValidated { return "Connected" }
        return model.apiMonitor.hasKey ? "Saved" : "Not connected"
    }

    @ViewBuilder
    private func accountDetail(_ destination: SettingsAccountDestination) -> some View {
        switch destination {
        case .api:
            Form {
                Section {
                    OpenAIMonitorView(monitor: model.apiMonitor, preview: model.previewModeEnabled)
                        .padding(.vertical, 4)
                }
            }
            .navigationTitle("API monitoring")
        case .subscription:
            subscriptionDetail
                .navigationTitle("ChatGPT subscription")
        }
    }

    private var subscriptionDetail: some View {
        Form {
            Section {
                LabeledContent {
                    accountPrimaryAction
                } label: {
                    SettingsRowLabel(
                        model.isSignedIn
                            ? model.accountHeadline
                            : model.isSigningIn ? "Connecting…" : signedOutStatus,
                        detail: model.isSignedIn
                            ? model.connectedPlanText
                            : "Subscription limits and resets",
                        systemImage: "person.crop.circle")
                }

                if let code = model.authDeviceCode {
                    CodexDeviceCodeCallout(
                        code: code,
                        message: model.lastError ?? model.authStatusMessage,
                        isChecking: model.isSigningIn,
                        isCancelling: model.isCancellingPendingSignIn,
                        canOpenBrowser: model.authVerificationURL != nil,
                        canCheck: model.canCheckPendingChatGPTSignIn || model.isSigningIn,
                        openBrowser: { model.openAuthVerificationPage() },
                        copyCode: { model.copyAuthCode() },
                        checkStatus: { model.checkPendingChatGPTSignIn() },
                        cancel: { model.cancelPendingChatGPTSignIn() }
                    )
                }

                if (model.isSignedIn && !model.previewModeEnabled) || model.isSigningOut {
                    LabeledContent {
                        if model.isSigningOut {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Signing out")
                        } else if model.isSignedIn, model.previewModeEnabled == false {
                            Button("Sign Out", role: .destructive) { model.signOut() }
                        } else {
                            Text(model.previewModeEnabled ? "Sample data active" : "Not signed in")
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        SettingsRowLabel("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            } header: {
                // Approval instructions belong to a pending sign-in only; a connected account has none.
                if model.isSignedIn == false, model.authDeviceCode == nil {
                    Text("Approve sign-in in your browser, then return here.")
                }
            } footer: {
                if model.authDeviceCode == nil, let error = model.lastError ?? model.expiredSignInMessage {
                    Text(error).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var accountPrimaryAction: some View {
        if model.isSigningOut {
            Text("Signing out…")
                .foregroundStyle(.secondary)
        } else if model.isSignedIn, model.previewModeEnabled == false {
            Button("Manage") { model.openManageSubscription() }
                .buttonStyle(.borderedProminent)
                .tint(CodexTheme.prominentTint)
        } else if model.authDeviceCode != nil {
            // Check, copy and the single Cancel live in the code group below.
            Text(model.isSigningIn ? "Checking…" : "Waiting for approval")
                .foregroundStyle(.secondary)
        } else {
            Button("Sign In") { model.startChatGPTSignIn() }
                .buttonStyle(.borderedProminent)
                .tint(CodexTheme.prominentTint)
                .disabled(model.canStartChatGPTSignIn == false)
        }
    }

    // MARK: General

    private var generalSection: some View {
        Form {
            Section("Startup") {
                Toggle(
                    isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { model.setLaunchAtLoginEnabled($0) }
                    )
                ) {
                    SettingsRowLabel(
                        "Launch at login",
                        detail: model.launchAtLoginStatusMessage ?? "Open Codexex when your Mac starts.",
                        systemImage: "power")
                }
                if model.launchAtLoginNeedsApproval {
                    Button("Open Login Items") { CodexLaunchAtLoginManager.openLoginItemsSettings() }
                }
            }

            Section("Refresh") {
                Toggle(
                    isOn: Binding(
                        get: { model.autoRefreshEnabled },
                        set: { model.setAutoRefreshEnabled($0) }
                    )
                ) {
                    SettingsRowLabel("Auto-refresh", systemImage: "arrow.clockwise")
                }

                Picker(
                    selection: Binding(
                        get: { model.refreshIntervalSeconds },
                        set: { model.setRefreshIntervalSeconds($0) }
                    )
                ) {
                    Text("5m").tag(300)
                    Text("10m").tag(600)
                    Text("60m").tag(3600)
                } label: {
                    SettingsRowLabel("Interval", systemImage: "timer")
                }
                .disabled(model.autoRefreshEnabled == false)
                .accessibilityLabel("Refresh interval")

                LabeledContent {
                    Button {
                        Task { await model.refreshNow(manual: true) }
                    } label: {
                        Label(
                            model.isRefreshing ? "Refreshing" : "Refresh",
                            systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRefreshing)
                } label: {
                    SettingsRowLabel(
                        "Refresh now", detail: "Pull the latest quota data.",
                        systemImage: "arrow.triangle.2.circlepath")
                }
            }

            Section("Quota notifications") {
                Toggle(
                    isOn: Binding(
                        get: { model.quotaNotificationsEnabled || model.isRequestingNotificationPermission },
                        set: { model.setQuotaNotificationsEnabled($0) }
                    )
                ) {
                    SettingsRowLabel(
                        "Quota notifications",
                        detail: model.isRequestingNotificationPermission
                            ? "Waiting for macOS notification permission."
                            : model.quotaNotificationStatusMessage
                                ?? "Alerts about your 5-hour and weekly allowance. You choose which ones.",
                        systemImage: "bell")
                }
                if model.quotaNotificationsEnabled {
                    ForEach(CodexQuotaNotificationKind.allCases, id: \.self) { kind in
                        Toggle(
                            isOn: Binding(
                                get: { model.isQuotaNotificationEnabled(kind) },
                                set: { model.setQuotaNotification(kind, enabled: $0) }
                            )
                        ) {
                            SettingsRowLabel(
                                kind.settingTitle,
                                detail: CodexQuotaNotificationPlanner.explanation(of: kind),
                                systemImage: kind.settingImage)
                        }
                    }
                }
                Toggle(isOn: $discreetExternalSummary) {
                    SettingsRowLabel(
                        CodexDiscreetPreference.settingTitle,
                        detail: CodexDiscreetPreference.optInExplanation,
                        systemImage: "eye.slash")
                }
            }
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Form {
            Section("Theme") {
                Picker(
                    selection: Binding(
                        get: { model.appearanceMode },
                        set: { model.setAppearanceMode($0) }
                    )
                ) {
                    Text("System").tag(CodexAppearanceMode.system)
                    Text("Light").tag(CodexAppearanceMode.light)
                    Text("Dark").tag(CodexAppearanceMode.dark)
                } label: {
                    SettingsRowLabel("Appearance", systemImage: "circle.lefthalf.filled")
                }
            }

            Section("Quota presentation") {
                Picker(
                    selection: Binding(
                        get: { model.menuBarDisplayMode },
                        set: { model.setMenuBarDisplayMode($0) }
                    )
                ) {
                    Text("Used").tag(CodexMenuBarDisplayMode.used)
                    Text("Left").tag(CodexMenuBarDisplayMode.remaining)
                    Text("Pace").tag(CodexMenuBarDisplayMode.pace)
                } label: {
                    SettingsRowLabel(
                        "Mode", detail: "Menu bar usage, remaining quota, or weekly pace.",
                        systemImage: "menubar.rectangle")
                }
                .accessibilityLabel("Menu bar display")

                Toggle(
                    isOn: Binding(
                        get: { model.showWeeklyInMenubar },
                        set: { model.setShowWeeklyInMenubar($0) }
                    )
                ) {
                    SettingsRowLabel("Weekly window", systemImage: "calendar")
                }
                .accessibilityLabel("Show weekly window")
            }
        }
    }

    // MARK: Data

    private var dataSection: some View {
        Form {
            Section {
                LabeledContent {
                    HStack {
                        Button("Choose…") { model.chooseCodexSessionsFolder() }
                        if model.isLocalUsageStopped == false {
                            Button("Stop Reading") { model.stopReadingLocalSessions() }
                        }
                    }
                } label: {
                    SettingsRowLabel(
                        "Sessions folder",
                        detail: model.isLocalUsageStopped
                            ? "Not reading. Choose a folder to start again."
                            : model.localUsageSettingsDetail,
                        systemImage: "folder")
                }
            } header: {
                Text("Local activity")
            } footer: {
                if model.isLocalUsageStopped == false {
                    Text("Stop Reading also deletes what Codexex saved about the sessions folder. Your session files stay as they are.")
                }
            }

            Section {
                LabeledContent {
                    Button("Copy") { model.copyDiagnosticsReport() }
                } label: {
                    SettingsRowLabel(
                        "Copy diagnostics",
                        detail: model.diagnosticsStatusMessage ?? "Nothing is copied until you choose Copy.",
                        systemImage: model.diagnosticsCopyFailed ? "exclamationmark.triangle" : "doc.on.doc")
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Diagnostics")
            } footer: {
                Text(
                    CodexDiagnosticsReport.scopeDescription
                        + " For help, send the report to \(CodexAppLinks.supportAddress).")
                    .textSelection(.enabled)
            }

            Section {
                LabeledContent {
                    Button(isResetting ? "Resetting…" : "Reset", role: .destructive) {
                        isShowingResetConfirmation = true
                    }
                    .disabled(isResetting)
                } label: {
                    SettingsRowLabel(
                        "Reset app", detail: "Return Codexex to first launch.",
                        systemImage: "trash")
                }
            } header: {
                Text("Reset")
            } footer: {
                Text("Remove all local data and return to first launch.")
            }
        }
    }

    // MARK: About

    private var aboutSection: some View {
        Form {
            Section {
                LabeledContent {
                    Text(Bundle.main.codexexVersionString)
                } label: {
                    Label {
                        Text("Codexex")
                        Text("Menu bar meter for Codex usage")
                    } icon: {
                        SettingsAppIconView(size: 32)
                    }
                }

                Link(destination: CodexAppLinks.supportURL) {
                    SettingsRowLabel(
                        "Get support", detail: CodexAppLinks.supportAddress,
                        systemImage: "questionmark.circle")
                }
                Link(destination: CodexAppLinks.termsURL) {
                    SettingsRowLabel("Terms of Use", systemImage: "doc.text")
                }
                Link(destination: CodexAppLinks.privacyURL) {
                    SettingsRowLabel("Privacy Policy", systemImage: "hand.raised")
                }
                if ThirdPartyNoticesView.fileURL == nil {
                    SettingsRowLabel(
                        "Open-source notices", detail: ThirdPartyNoticesView.missingMessage,
                        systemImage: "doc.plaintext")
                } else {
                    Button {
                        isShowingNotices = true
                    } label: {
                        SettingsRowLabel("Open-source notices", systemImage: "doc.plaintext")
                    }
                    .buttonStyle(.link)
                }
            } header: {
                Text("Application")
            } footer: {
                Text("Codexex sends anonymous crash reports and daily usage counts to Magrathean. The Privacy Policy describes them.")
            }
        }
        .sheet(isPresented: $isShowingNotices) { ThirdPartyNoticesView() }
    }
}

private extension CodexQuotaNotificationKind {
    var settingTitle: String {
        switch self {
        case .fiveHourPressure: "5-hour allowance running low"
        case .fiveHourResetSoon: "5-hour reset reminder"
        case .weeklyForecastRisk: "Weekly allowance at risk"
        }
    }

    var settingImage: String {
        switch self {
        case .fiveHourPressure: "gauge.with.dots.needle.67percent"
        case .fiveHourResetSoon: "clock.arrow.circlepath"
        case .weeklyForecastRisk: "calendar.badge.exclamationmark"
        }
    }
}

/// A settings row title with an optional secondary line and a leading symbol, laid out by the form.
private struct SettingsRowLabel: View {
    let title: String
    let detail: String?
    let systemImage: String

    init(_ title: String, detail: String? = nil, systemImage: String) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            Text(title)
            if let detail {
                Text(detail)
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

private struct SettingsAppIconView: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: appIconImage)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var appIconImage: NSImage {
        if let namedImage = NSImage(named: "AppIcon"), namedImage.isValid {
            return prepared(namedImage)
        }

        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            let image = NSImage(contentsOf: iconURL)
        {
            return prepared(image)
        }

        if NSApplication.shared.applicationIconImage.isValid {
            return prepared(NSApplication.shared.applicationIconImage)
        }

        let image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        return prepared(image)
    }

    private func prepared(_ image: NSImage) -> NSImage {
        let copy = image.copy() as? NSImage ?? image
        copy.size = NSSize(width: 256, height: 256)
        copy.isTemplate = false
        return copy
    }
}
#endif
