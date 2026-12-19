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
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Bindable var model: CodexMenuBarModel
    @State private var selection: SettingsSection
    @State private var accountPath: [SettingsAccountDestination]
    @AppStorage(CodexDiscreetPreference.defaultsKey) private var discreetExternalSummary = false
    @State private var isShowingResetConfirmation = false
    @State private var resetErrorMessage: String?
    @State private var isResetting = false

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
            .navigationSplitViewColumnWidth(190)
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
        .onAppear { model.setReduceMotionEnabled(accessibilityReduceMotion) }
        .onChange(of: accessibilityReduceMotion) { _, value in model.setReduceMotionEnabled(value) }
        .alert("Reset Codexex?", isPresented: $isShowingResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset App", role: .destructive) {
                isResetting = true
                Task { @MainActor in
                    if let helperFailure = await model.clearHelperStateForAppReset() {
                        resetErrorMessage = helperFailure
                        isResetting = false
                        return
                    }
                    let result = CodexAppResetter.resetAndQuit()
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
            Text(resetErrorMessage ?? "Codexex could not finish the reset.")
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
                            : model.isSignedIn ? model.accountHeadline : "Not connected",
                        systemImage: "person.crop.circle")
                }
                NavigationLink(value: SettingsAccountDestination.api) {
                    SettingsRowLabel(
                        "OpenAI API",
                        detail: model.apiMonitor.isValidated ? "Connected" : "Not connected",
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
                            : model.isSigningIn ? "Connecting…" : "Not connected",
                        detail: model.isSignedIn
                            ? (model.accountDetail ?? "Subscription")
                            : "Subscription limits and resets",
                        systemImage: "person.crop.circle")
                }

                if let code = model.authDeviceCode {
                    SettingsDeviceCodeCallout(
                        code: code,
                        isCancelling: model.isCancellingPendingSignIn,
                        openSafari: { model.openAuthVerificationPage() },
                        copyCode: { model.copyAuthCode() },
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
                Text("Approve sign-in in your browser, then return here.")
            } footer: {
                if let error = model.lastError {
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
            Button(model.isCancellingPendingSignIn ? "Clearing…" : "Clear Code") {
                model.clearAuthCode()
            }
            .disabled(model.isCancellingPendingSignIn)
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
                        get: { model.quotaNotificationsEnabled },
                        set: { model.setQuotaNotificationsEnabled($0) }
                    )
                ) {
                    SettingsRowLabel(
                        "Quota notifications",
                        detail: model.quotaNotificationStatusMessage
                            ?? "Opt-in alerts for 5-hour pressure, reset, and weekly risk.",
                        systemImage: "bell")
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
            Section("Local activity") {
                LabeledContent {
                    Button("Choose…") { model.chooseCodexSessionsFolder() }
                } label: {
                    SettingsRowLabel(
                        "Sessions folder", detail: model.localUsageSettingsDetail,
                        systemImage: "folder")
                }
            }

            Section {
                LabeledContent {
                    Button("Copy") { model.copyDiagnosticsReport() }
                } label: {
                    SettingsRowLabel(
                        "Copy diagnostics",
                        detail: model.diagnosticsStatusMessage
                            ?? "Useful when reporting quota or refresh issues.",
                        systemImage: "doc.on.doc")
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Copies a redacted support report.")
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
            Section("Application") {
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

                Link(destination: CodexAppLinks.termsURL) {
                    SettingsRowLabel("Terms of Use", systemImage: "doc.text")
                }
                Link(destination: CodexAppLinks.privacyURL) {
                    SettingsRowLabel("Privacy Policy", systemImage: "hand.raised")
                }
            }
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

private struct SettingsDeviceCodeCallout: View {
    let code: String
    let isCancelling: Bool
    let openSafari: () -> Void
    let copyCode: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRowLabel("Device code", detail: "Use this code to finish sign-in.", systemImage: "key")

            Text(code)
                .font(.system(.title, design: .monospaced, weight: .bold))
                .minimumScaleFactor(0.78)
                .lineLimit(1)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button {
                    openSafari()
                } label: {
                    Label("Open", systemImage: "safari")
                }
                .buttonStyle(.borderedProminent)
                .tint(CodexTheme.prominentTint)
                .keyboardShortcut(.defaultAction)
                .disabled(isCancelling)

                Button {
                    copyCode()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .disabled(isCancelling)

                Spacer(minLength: 0)

                Button {
                    cancel()
                } label: {
                    Label(isCancelling ? "Cancelling…" : "Cancel", systemImage: "xmark")
                }
                .disabled(isCancelling)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
