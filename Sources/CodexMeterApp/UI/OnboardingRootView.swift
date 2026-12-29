#if os(macOS)
import AppKit
import Observation
import SwiftUI
import CodexMeterCore

enum OnboardingStep: String, Hashable { case welcome, subscription, api, finished }

#if DEBUG
struct OnboardingActionFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
#endif

private extension View {
    @ViewBuilder func onboardingAction(_ name: String) -> some View {
        #if DEBUG
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: OnboardingActionFrames.self, value: [name: proxy.frame(in: .global)])
            }
        }
        #else
        self
        #endif
    }
}

/// First-launch setup on the system navigation stack: grouped forms, navigation links and the toolbar back button.
struct OnboardingRootView: View {
    @Bindable var model: CodexMenuBarModel
    var onDismiss: () -> Void
    @State private var path: [OnboardingStep]

    init(
        model: CodexMenuBarModel, onDismiss: @escaping () -> Void,
        initialStep: OnboardingStep = .welcome
    ) {
        self.model = model
        self.onDismiss = onDismiss
        _path = State(initialValue: initialStep == .welcome ? [] : [initialStep])
    }

    var body: some View {
        NavigationStack(path: $path) {
            welcome
                .navigationTitle("Welcome to Codexex")
                .navigationSubtitle("Step 1 of 2")
                .navigationDestination(for: OnboardingStep.self) { step in
                    switch step {
                    case .welcome: welcome
                    case .subscription:
                        subscription
                            .navigationTitle("Subscription")
                            .navigationSubtitle("Step 2 of 2")
                    case .api:
                        api
                            .navigationTitle("API monitoring")
                            .navigationSubtitle("Step 2 of 2")
                    case .finished:
                        finished
                            .navigationTitle("Setup complete")
                            .navigationSubtitle("")
                            .navigationBarBackButtonHidden()
                    }
                }
        }
        .formStyle(.grouped)
        .tint(CodexTheme.actionTint)
        .preferredColorScheme(model.appearanceMode.colorScheme)
        .onChange(of: model.isSignedIn) { _, signedIn in
            if signedIn {
                if !model.previewModeEnabled { path = [.finished] }
            } else if model.needsSetup, path == [.finished] {
                path = []
            }
        }
        .onAppear { if model.authDeviceCode != nil { path = [.subscription] } }
    }

    private var welcome: some View {
        Form {
            Section {
                NavigationLink(value: OnboardingStep.subscription) {
                    choiceLabel(
                        "ChatGPT subscription", detail: "Limits and reset times",
                        icon: "gauge.with.dots.needle.bottom.50percent")
                }
                .onboardingAction("ChatGPT subscription")
                NavigationLink(value: OnboardingStep.api) {
                    choiceLabel(
                        "API monitoring", detail: "Access, costs and credits",
                        icon: "chart.bar.xaxis")
                }
                .onboardingAction("API monitoring")
            } header: {
                Text("Choose what you want to monitor.")
            }
            Section {
                Button("Try with sample data") {
                    model.enablePreviewMode()
                    path = [.finished]
                }
                .buttonStyle(.link)
                .onboardingAction("Try with sample data")
            }
        }
    }

    private var subscription: some View {
        Form {
            if let code = model.authDeviceCode {
                Section {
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
                } header: {
                    Text("Approve access in your browser, then return here.")
                }
            } else {
                Section {
                    LabeledContent {
                        Button(model.isSigningIn ? "Starting…" : "Sign in with ChatGPT") {
                            model.startChatGPTSignIn()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(CodexTheme.prominentTint)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canStartChatGPTSignIn)
                        .onboardingAction("Sign in with ChatGPT")
                    } label: {
                        Label {
                            Text("Sign in")
                            Text("Use the ChatGPT account you want to monitor.")
                        } icon: {
                            Image(systemName: "1.circle")
                        }
                    }
                } header: {
                    Text("Approve access in your browser.")
                }
            }
            if model.authDeviceCode == nil, let error = model.lastError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var api: some View {
        Form {
            Section {
                OpenAIMonitorView(monitor: model.apiMonitor)
                    .padding(.vertical, 4)
            } header: {
                Text("Choose the connections you want to use.")
            }
            Section {
                HStack {
                    Spacer()
                    Button("Continue") {
                        model.completeOnboarding()
                        path = [.finished]
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(CodexTheme.prominentTint)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.apiMonitor.canContinue)
                    .onboardingAction("Continue")
                }
            }
        }
    }

    /// The window closes after this page, so it says where Codexex continues.
    private var finished: some View {
        Form {
            Section {
                choiceLabel(
                    "Codexex runs in the menu bar",
                    detail: "Click its item at the top of the screen to see your usage. If you cannot see the item, open Codexex again to show Settings.",
                    icon: "menubar.rectangle")
            }
            Section {
                Toggle(
                    isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { model.setLaunchAtLoginEnabled($0) }
                    )
                ) {
                    choiceLabel(
                        "Launch at login",
                        detail: model.launchAtLoginStatusMessage ?? "Open Codexex when your Mac starts.",
                        icon: "power")
                }
                if model.launchAtLoginNeedsApproval {
                    Button("Open Login Items") { CodexLaunchAtLoginManager.openLoginItemsSettings() }
                }
            }
            Section {
                HStack {
                    Spacer()
                    Button("Done", action: onDismiss)
                        .buttonStyle(.borderedProminent)
                        .tint(CodexTheme.prominentTint)
                        .keyboardShortcut(.defaultAction)
                        .onboardingAction("Done")
                }
            }
        }
    }

    private func choiceLabel(_ title: String, detail: String, icon: String) -> some View {
        Label {
            Text(title)
            Text(detail)
        } icon: {
            Image(systemName: icon)
        }
    }
}
#endif
