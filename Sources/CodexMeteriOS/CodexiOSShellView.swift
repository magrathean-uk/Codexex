import CodexMeterCore
import SwiftUI

struct CodexiOSShellView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CodexiOSSettingsKeys.autoCheckSignInOnReturn) private var autoCheckSignInOnReturn = true
    @AppStorage(CodexiOSSettingsKeys.refreshWhenActive) private var refreshWhenActive = true
    @AppStorage(CodexiOSSettingsKeys.refreshIntervalSeconds) private var refreshIntervalSeconds = 300
    @AppStorage(CodexiOSSettingsKeys.appearanceMode) private var appearanceMode = CodexiOSAppearanceMode.system.rawValue
    @AppStorage(CodexiOSSettingsKeys.hasCompletedOnboarding) private var storedHasCompletedOnboarding = false
    @Bindable var model: CodexiOSModel

    var body: some View {
        Group {
            if Self.showsLaunchLoading(for: model, hasCompletedOnboarding: hasCompletedOnboarding) {
                CodexiOSLaunchLoadingView(message: model.statusMessage)
                    .transition(.opacity)
            } else if hasCompletedOnboarding {
                CodexiOSRootView(model: model)
                    .transition(.opacity)
            } else {
                CodexiOSOnboardingView(model: model)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hasCompletedOnboarding)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.isCheckingSavedAccount)
        .task {
            await model.start()
        }
        .task(id: refreshTaskID) {
            await runAutoRefreshLoop()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task {
                await model.handleSceneDidBecomeActive(
                    autoCheckSignInOnReturn: autoCheckSignInOnReturn,
                    refreshWhenActive: refreshWhenActive
                )
            }
        }
        .onOpenURL { url in
            #if DEBUG
            if url.scheme == "codexex", url.host == "background-test" {
                Task { await runBackgroundTest() }
                return
            }
            #endif
            if let link = MonitoringWidgetLink(url: url) {
                Task { await model.handleWidgetLink(link) }
                return
            }
            guard url.scheme == "codexex", url.host == "refresh" else { return }
            Task { await model.refresh() }
        }
        .sheet(isPresented: connectionRecoveryBinding) { connectionRecoverySheet }
        // The recovery sheet covers this view, so it presents the code itself.
        .modifier(CodexiOSSignInCodePrompt(model: model, isActive: !connectionRecoveryBinding.wrappedValue))
        .preferredColorScheme(CodexiOSAppearanceMode(rawValue: appearanceMode)?.colorScheme)
    }

    /// A widget with nothing connected opens the matching connection screen instead of a dashboard.
    private var connectionRecoveryBinding: Binding<Bool> {
        Binding(
            get: { hasCompletedOnboarding && model.requestedWidgetLink?.isConnectionRecovery == true },
            set: { if !$0 { model.clearWidgetLink() } }
        )
    }

    @ViewBuilder private var connectionRecoverySheet: some View {
        NavigationStack {
            Group {
                if model.requestedWidgetLink == .connectAPI {
                    CodexiOSAPIConnectionView(monitor: model.apiMonitor, preview: model.previewModeEnabled)
                } else {
                    CodexiOSSubscriptionConnectionView(model: model)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.clearWidgetLink() }
                }
            }
        }
        .modifier(CodexiOSSignInCodePrompt(model: model, isActive: true))
    }

    /// The launch screen only stands in while there is nothing else to show: the last reading, or a
    /// saved API connection with its own status, stays visible while the subscription check runs.
    static func showsLaunchLoading(for model: CodexiOSModel, hasCompletedOnboarding: Bool) -> Bool {
        guard model.isCheckingSavedAccount, !model.hasFinishedStart else { return false }
        guard hasCompletedOnboarding else { return true }
        let showsAPI = model.apiMonitor.hasKey && !model.previewModeEnabled
        return model.snapshot == nil && !showsAPI
    }

    private var hasCompletedOnboarding: Bool {
        model.hasCompletedOnboarding || storedHasCompletedOnboarding
    }

    /// Contains the scene phase, because the running loop would only see the phase it was started with.
    private var refreshTaskID: String {
        "\(scenePhase == .active)-\(refreshWhenActive)-\(max(refreshIntervalSeconds, 300))"
    }

    #if DEBUG
    private func runBackgroundTest() async {
        let push = codexiOSSharedPushRegistrationManager
        push.recordDebugTestPhase("waiting-for-startup")
        let startupDeadline = Date().addingTimeInterval(10)
        while model.isCheckingSavedAccount || model.isRefreshing || model.isSigningIn || model.isLiveActivityTransitioning {
            guard !Task.isCancelled, Date() < startupDeadline else {
                push.recordDebugTestPhase("startup-not-ready")
                return
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        push.recordDebugTestPhase("refreshing-quota")
        await model.refresh()
        guard !Task.isCancelled, !model.previewModeEnabled, model.isSignedIn, model.snapshot != nil else {
            push.recordDebugTestPhase("signed-in-quota-unavailable")
            return
        }
        if !model.isLiveActivityRunning {
            push.recordDebugTestPhase("starting-activity")
            await model.startLiveActivity()
        }
        guard !Task.isCancelled, model.isLiveActivityRunning else {
            push.recordDebugTestPhase("activity-unavailable")
            return
        }
        push.recordDebugTestPhase("waiting-for-registration")
        let registrationDeadline = Date().addingTimeInterval(10)
        while push.registrationState != .registered {
            guard !Task.isCancelled, Date() < registrationDeadline else {
                push.recordDebugTestPhase("registration-not-ready")
                return
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        guard !push.isTestWakeCoolingDown else {
            push.recordDebugTestPhase("test-cooldown")
            return
        }
        push.recordDebugTestPhase("requesting-wake")
        await push.requestTestWake()
        push.recordDebugTestPhase(push.testWakeStatus?.hasPrefix("Requested") == true ? "wake-requested" : "wake-request-failed")
    }
    #endif

    private func runAutoRefreshLoop() async {
        guard refreshWhenActive, scenePhase == .active else { return }
        while Task.isCancelled == false {
            // The model knows when a source is due; a short tick also finds an early retry after a failure.
            try? await Task.sleep(for: .seconds(30))
            guard Task.isCancelled == false else { return }
            // A phase change ends this timer, but not a check that has started.
            await Task { await model.refreshDueSources() }.value
        }
    }
}

/// Shows a newly issued code before Safari asks for it. Putting it off leaves the code and its
/// actions on the sign-in screen underneath.
private struct CodexiOSSignInCodePrompt: ViewModifier {
    let model: CodexiOSModel
    let isActive: Bool

    func body(content: Content) -> some View {
        content.alert("Your code: \(model.deviceCode ?? "")", isPresented: isPresented) {
            Button("Copy code and open browser") { Task { await model.copyCodeAndOpenSignInPage() } }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Your browser asks for this code. Enter it there, then return here.")
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { isActive && model.isSignInCodePresented },
            set: { if !$0 && isActive { model.isSignInCodePresented = false } }
        )
    }
}

private struct CodexiOSLaunchLoadingView: View {
    let message: String
    var body: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Codexex").font(.largeTitle.bold())
            Text(message).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

