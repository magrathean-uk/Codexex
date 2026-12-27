import CodexMeterCore
import SwiftUI

enum CodexiOSSettingsKeys {
    static let autoCheckSignInOnReturn = "ios.autoCheckSignInOnReturn"
    static let refreshWhenActive = "ios.refreshWhenActive"
    static let showHistory = "ios.showHistory"
    static let refreshIntervalSeconds = "ios.refreshIntervalSeconds"
    static let hasCompletedOnboarding = "ios.hasCompletedOnboarding"
    static let previewModeEnabled = "ios.previewModeEnabled"
    static let appearanceMode = "ios.appearanceMode"
    static let defaultHistoryMode = "ios.defaultHistoryMode"
    static let showUsedQuota = "ios.showUsedQuota"
    static let matrixThemeEnabled = "ios.matrixThemeEnabled"
    static let quotaNotificationsEnabled = "ios.quotaNotificationsEnabled"
    static let quotaNotificationFingerprints = "ios.quotaNotificationFingerprints"
    /// Shared with the Mac so one definition names the preference; OFF by default.
    static let discreetExternalSummary = CodexDiscreetPreference.defaultsKey

    static let all: [String] = [
        autoCheckSignInOnReturn,
        refreshWhenActive,
        showHistory,
        refreshIntervalSeconds,
        hasCompletedOnboarding,
        previewModeEnabled,
        appearanceMode,
        defaultHistoryMode,
        showUsedQuota,
        matrixThemeEnabled,
        quotaNotificationsEnabled,
        quotaNotificationFingerprints,
        discreetExternalSummary,
        CodexiOSSignInExpiryMarker.key,
        CodexiOSModel.retryDeadlineKey,
        CodexiOSModel.widgetQuotaOwnerKey,
        CodexiOSModel.liveActivityOwnerKey,
        // Written by earlier versions; a reset still deletes them.
        "ios.resetDisplayStyle",
        "ios.showPaceConfidence",
        "ios.summarySnoozeFingerprint",
        "ios.summarySnoozeExpiresAt"
    ] + CodexQuotaNotificationKind.allCases.map(\.enabledKey)
}

/// One explanation of the Live Activity's temporary, system-controlled nature, shown beside Start.
enum CodexiOSLiveActivityCopy {
    static let startFooter =
        "Temporary: iOS ends a Live Activity after about 8 hours and may keep the last reading on the Lock Screen for up to 4 more. "
        + "iOS decides when updates arrive, so figures can lag; an orange cue marks an old reading. Start it again any time."
    static let runningFooter =
        "Shows quota on the Lock Screen and Dynamic Island until iOS ends it or you stop it. "
        + "iOS controls update timing, so an old reading is marked rather than refreshed silently."
    static let pushRegistration =
        "To wake Codexex for updates, this device's push token is registered with Magrathean's server, push.magrathean.uk. It receives no account or quota data."
    static let startWarning =
        "This is temporary and iOS controls when it updates, so it can lag and ends after about 8 hours. Please do not manually close Codexex from the app switcher. "
        + pushRegistration
    static let backgroundRefreshBlocked =
        "iOS blocks background checks for Codexex, so figures change only while the app is open. Check Background App Refresh in iOS Settings."
}

enum CodexiOSLegalLinks {
    static let privacyPolicy = URL(string: "https://magrathean.uk/solutions/codexex/privacy/")!
    static let termsOfService = URL(string: "https://magrathean.uk/solutions/codexex/terms/")!
    static let supportAddress = "contact+codexex@magrathean.uk"
    static let support = URL(string: "mailto:\(supportAddress)")!
}

enum CodexiOSAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system:
            return "System"
        case .light:
            return "Light"
        case .dark:
            return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

enum CodexiOSHistoryMode: String, CaseIterable, Identifiable {
    case dailyPeaks
    case monthly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dailyPeaks:
            return "Peaks"
        case .monthly:
            return "Month"
        }
    }

}

struct CodexiOSSettingsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(CodexiOSSettingsKeys.appearanceMode) private var appearanceMode = CodexiOSAppearanceMode.system.rawValue
    @AppStorage(CodexiOSSettingsKeys.showUsedQuota) private var showUsedQuota = false
    @AppStorage(CodexiOSSettingsKeys.showHistory) private var showHistory = true
    @AppStorage(CodexiOSSettingsKeys.matrixThemeEnabled) private var matrixThemeEnabled = false
    @AppStorage(CodexiOSSettingsKeys.discreetExternalSummary) private var discreetExternalSummary = false
    @Bindable var model: CodexiOSModel
    let onMatrixThemeEnabled: () -> Void
    @State private var isShowingResetConfirmation = false
    @State private var isShowingLiveActivityStartWarning = false

    init(model: CodexiOSModel, onMatrixThemeEnabled: @escaping () -> Void = {}) {
        self.model = model
        self.onMatrixThemeEnabled = onMatrixThemeEnabled
    }

    var body: some View {
        Form {
            Section("Accounts") {
                NavigationLink {
                    CodexiOSSubscriptionConnectionView(model: model)
                } label: {
                    connectionRow("ChatGPT", symbol: "person.crop.circle", status: CodexiOSSubscriptionConnectionView.status(for: model))
                }
                .accessibilityIdentifier("ios.settings.subscription")
                NavigationLink {
                    CodexiOSAPIConnectionView(monitor: model.apiMonitor, preview: model.previewModeEnabled)
                } label: {
                    connectionRow("OpenAI API", symbol: "key", status: apiConnectionStatus)
                }
                .accessibilityIdentifier("ios.settings.api")
            }
            Section("Appearance") {
                Picker("Appearance", selection: $appearanceMode) {
                    ForEach(CodexiOSAppearanceMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Show used quota", isOn: $showUsedQuota)
                    .accessibilityIdentifier("ios.settings.showUsedQuota")
                Toggle("Matrix theme", isOn: $matrixThemeEnabled)
                    .accessibilityIdentifier("ios.settings.matrixTheme")
            }
            Section {
                Toggle("Quota notifications", isOn: quotaNotificationsBinding)
                    .disabled(model.isUpdatingQuotaNotifications)
                    .accessibilityIdentifier("ios.settings.quotaNotifications")
                if model.quotaNotificationsEnabled {
                    ForEach(CodexQuotaNotificationKind.allCases, id: \.self) { kind in
                        Toggle(isOn: quotaNotificationBinding(kind)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.settingTitle)
                                Text(CodexQuotaNotificationPlanner.explanation(of: kind))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(model.isUpdatingQuotaNotifications)
                        .accessibilityIdentifier("ios.settings.quotaNotifications.\(kind.rawValue)")
                    }
                }
                if model.quotaNotificationStatusMessage != nil {
                    Button("Open Settings") { Task { await model.openNotificationSettings() } }
                        .accessibilityIdentifier("ios.settings.notificationSettings")
                }
            } header: { Text("Notifications") } footer: {
                Text(model.quotaNotificationStatusMessage ?? quotaNotificationsFooter)
            }
            Section {
                Toggle(CodexDiscreetPreference.settingTitle, isOn: $discreetExternalSummary)
                    .accessibilityIdentifier("ios.settings.discreetExternalSummary")
            } header: { Text("Widgets, Live Activity and notifications") } footer: {
                Text(CodexDiscreetPreference.optInExplanation)
            }
            if model.isSignedIn || model.previewModeEnabled || model.isLiveActivityRunning {
                Section {
                    Button {
                        if model.isLiveActivityRunning { Task { await model.stopLiveActivity() } }
                        else { isShowingLiveActivityStartWarning = true }
                    } label: {
                        LabeledContent(model.isLiveActivityRunning ? "Stop Live Activity" : "Start Live Activity",
                                       value: model.isLiveActivityTransitioning ? "Updating" : model.isLiveActivityRunning ? "On" : "Off")
                    }
                    .disabled(model.isLiveActivityTransitioning || (!model.isLiveActivityRunning && (!model.canStartLiveActivity || !model.hasCheckedLiveActivityAvailability || !model.isLiveActivityAvailable)))
                    .accessibilityIdentifier("ios.settings.liveActivity")
                    if !model.previewModeEnabled {
                        NavigationLink("Background updates") { CodexiOSBackgroundUpdateSettingsView(model: model) }
                    }
                } header: { Text("Live Activity") } footer: {
                    Text(liveActivityFooter)
                }
            }
            Section {
                Toggle("Preview mode", isOn: previewModeBinding)
                Toggle("Show history", isOn: $showHistory)
                NavigationLink("Refresh") { CodexiOSRefreshSettingsView(model: model) }
                Button("Reset App", role: .destructive) { isShowingResetConfirmation = true }
                    .disabled(model.isResetting)
                    .accessibilityIdentifier("ios.settings.reset")
            } header: { Text("Data") } footer: { Text("History stays on this device. Its backups include history and settings, but the sign-in and saved keys cannot move to another device.") }
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                Link("Privacy Policy", destination: CodexiOSLegalLinks.privacyPolicy)
                    .accessibilityIdentifier("ios.settings.privacyPolicy")
                Link("Terms of Service", destination: CodexiOSLegalLinks.termsOfService)
                    .accessibilityIdentifier("ios.settings.termsOfService")
                NavigationLink("Open-source notices") { CodexiOSOpenSourceNoticesView() }
                    .accessibilityIdentifier("ios.settings.openSourceNotices")
                Link(destination: CodexiOSLegalLinks.support) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Get support")
                        Text(verbatim: CodexiOSLegalLinks.supportAddress).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("ios.settings.support")
            } header: { Text("About") } footer: {
                Text("Codexex sends anonymous crash reports and daily usage counts to Magrathean. There is no setting for this; the Privacy Policy describes what is sent.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .tint(CodexiOSTheme.actionTint)
        .preferredColorScheme(CodexiOSAppearanceMode(rawValue: appearanceMode)?.colorScheme)
        .task { await model.refreshQuotaNotificationAuthorization() }
        .onChange(of: showUsedQuota) { _, enabled in
            Task { await model.updateLiveActivityPresentation(showFiveHour: model.snapshot?.showsFiveHourLimit ?? false, showUsedQuota: enabled) }
        }
        .onChange(of: discreetExternalSummary) { _, enabled in
            Task { await model.discreetExternalSummaryDidChange(enabled) }
        }
        .onChange(of: matrixThemeEnabled) { _, enabled in if enabled { onMatrixThemeEnabled() } }
        .confirmationDialog("Reset Codexex?", isPresented: $isShowingResetConfirmation, titleVisibility: .visible) {
            Button("Reset App", role: .destructive) { Task { await model.resetApp() } }
                .disabled(model.isResetting)
            Button("Cancel", role: .cancel) {}
        } message: { Text("Deletes sign-in, settings, and local history.") }
        .alert("Keep Codexex running", isPresented: $isShowingLiveActivityStartWarning) {
            Button("Not now", role: .cancel) {}
            Button("Start Live Activity") { Task { await model.startLiveActivity() } }
        } message: { Text(CodexiOSLiveActivityCopy.startWarning) }
        .alert("Reset not finished", isPresented: resetFailureBinding) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.resetFailureMessage ?? "") }
    }

    private func connectionRow(_ title: String, symbol: String, status: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Text(status).foregroundStyle(.secondary).font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var liveActivityFooter: String {
        if !model.isLiveActivityRunning, let reason = model.liveActivityMessage ?? model.liveActivityStartUnavailableReason {
            return reason
        }
        if !model.isLiveActivityRunning && !model.hasCheckedLiveActivityAvailability {
            return "Checking Live Activity availability."
        }
        if !model.isLiveActivityRunning && !model.isLiveActivityAvailable {
            return "Live Activities are unavailable. Check iOS Settings."
        }
        let footer = model.isLiveActivityRunning ? CodexiOSLiveActivityCopy.runningFooter : CodexiOSLiveActivityCopy.startFooter
        return model.isBackgroundRefreshBlocked ? "\(CodexiOSLiveActivityCopy.backgroundRefreshBlocked) \(footer)" : footer
    }

    private var resetFailureBinding: Binding<Bool> {
        Binding(get: { model.resetFailureMessage != nil }, set: { if !$0 { model.resetFailureMessage = nil } })
    }

    private var quotaNotificationsBinding: Binding<Bool> {
        Binding(
            get: { model.quotaNotificationsEnabled },
            set: { enabled in Task { await model.setQuotaNotificationsEnabled(enabled) } }
        )
    }

    private func quotaNotificationBinding(_ kind: CodexQuotaNotificationKind) -> Binding<Bool> {
        Binding(
            get: { model.isQuotaNotificationEnabled(kind) },
            set: { model.setQuotaNotification(kind, enabled: $0) }
        )
    }

    /// Before the alerts are on, the footer says when each one is sent; afterwards its own switch does.
    private var quotaNotificationsFooter: String {
        let levels = model.quotaNotificationsEnabled
            ? [] : CodexQuotaNotificationKind.allCases.map {
                "\($0.settingTitle): \(CodexQuotaNotificationPlanner.explanation(of: $0))"
            }
        return (levels + ["Calculated on this device."]).joined(separator: "\n")
    }

    private var previewModeBinding: Binding<Bool> {
        Binding(get: { model.previewModeEnabled }, set: { $0 ? model.enablePreviewMode() : model.disablePreviewMode() })
    }

    private var apiConnectionStatus: String {
        model.previewModeEnabled ? "Preview" : model.apiMonitor.connectionStatus.shortStatus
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
}

private struct CodexiOSOpenSourceNoticesView: View {
    /// Separate paragraphs, because one very long text can exceed what a single layer can draw.
    private static let paragraphs = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
        .replacingOccurrences(of: "\r\n", with: "\n")
        .components(separatedBy: "\n\n") ?? ["The open-source notices are missing from this copy of Codexex."]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Self.paragraphs.indices, id: \.self) { index in
                    Text(verbatim: Self.paragraphs[index])
                        .font(.footnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .navigationTitle("Open-source notices").navigationBarTitleDisplayMode(.inline)
    }
}

private struct CodexiOSRefreshSettingsView: View {
    let model: CodexiOSModel
    @AppStorage(CodexiOSSettingsKeys.autoCheckSignInOnReturn) private var autoCheck = true
    @AppStorage(CodexiOSSettingsKeys.refreshWhenActive) private var refreshWhenActive = true
    @AppStorage(CodexiOSSettingsKeys.refreshIntervalSeconds) private var interval = 300
    var body: some View {
        Form {
            Section { Toggle("Check after Safari login", isOn: $autoCheck) }
            Section {
                Toggle("Refresh when app opens", isOn: $refreshWhenActive)
                Picker("Update interval", selection: Binding(get: { max(interval, 300) }, set: { interval = max($0, 300) })) {
                    Text("5 minutes").tag(300)
                    Text("10 minutes").tag(600)
                    Text("1 hour").tag(3600)
                }.disabled(!refreshWhenActive)
            } footer: { Text("Opening the app checks every connected source if its last check is older than the interval. While the app stays open, the same interval repeats. After a check that failed for a passing reason, Codexex tries again sooner. Background updates are separate.") }
        }
        .navigationTitle("Refresh").navigationBarTitleDisplayMode(.inline)
        .onChange(of: interval) { model.refreshIntervalDidChange() }
    }
}

private struct CodexiOSBackgroundUpdateSettingsView: View {
    @Bindable var model: CodexiOSModel
    var body: some View {
        Form {
            Section {
                LabeledContent("Registration", value: codexiOSSharedPushRegistrationManager.registrationState.title)
                LabeledContent("Last wake", value: codexiOSSharedPushRegistrationManager.lastWake?.summary() ?? "Not received")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if model.isBackgroundRefreshBlocked { Text(CodexiOSLiveActivityCopy.backgroundRefreshBlocked) }
                    Text(CodexiOSLiveActivityCopy.pushRegistration)
                    Text("Registration, wake and test results describe delivery only. They do not show how fresh your allowance is.")
                }
            }
            if model.isLiveActivityRunning {
                Section {
                    Button("Test background update") { Task { await codexiOSSharedPushRegistrationManager.requestTestWake() } }
                        .disabled(codexiOSSharedPushRegistrationManager.registrationState != .registered || codexiOSSharedPushRegistrationManager.isRequestingTestWake || codexiOSSharedPushRegistrationManager.isTestWakeCoolingDown)
                        .accessibilityIdentifier("ios.settings.testBackgroundUpdate")
                    if let status = codexiOSSharedPushRegistrationManager.testWakeStatus { Text(status).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("Background updates").navigationBarTitleDisplayMode(.inline)
    }
}
