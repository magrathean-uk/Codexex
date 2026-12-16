#if os(macOS)
import AppKit
import Observation
import SwiftUI

enum OnboardingStep: String, Hashable { case welcome, subscription, api }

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
                .navigationTitle("Welcome")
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
                    }
                }
        }
        .formStyle(.grouped)
        .tint(CodexTheme.actionTint)
        .preferredColorScheme(model.appearanceMode.colorScheme)
        .onChange(of: model.isSignedIn) { _, signedIn in
            if signedIn && !model.previewModeEnabled { onDismiss() }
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
                NavigationLink(value: OnboardingStep.api) {
                    choiceLabel(
                        "API monitoring", detail: "Access, costs and credits",
                        icon: "chart.bar.xaxis")
                }
            } header: {
                heading("Welcome to Codexex", subtitle: "Choose what you want to monitor.")
            }
            Section {
                Button("Try with sample data") {
                    model.enablePreviewMode()
                    onDismiss()
                }
                .buttonStyle(.link)
            }
        }
    }

    private var subscription: some View {
        Form {
            if let code = model.authDeviceCode {
                Section {
                    Text(code)
                        .font(.system(.title, design: .monospaced, weight: .semibold))
                        .textSelection(.enabled)
                    HStack(spacing: 10) {
                        Button("Open browser") { model.openAuthVerificationPage() }
                            .buttonStyle(.borderedProminent)
                            .tint(CodexTheme.prominentTint)
                            .keyboardShortcut(.defaultAction)
                            .disabled(
                                model.authVerificationURL == nil || model.isCancellingPendingSignIn)
                        Button("Copy code") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(code, forType: .string)
                        }.disabled(model.isCancellingPendingSignIn)
                    }
                    HStack(spacing: 10) {
                        Button("Check status") { model.checkPendingChatGPTSignIn() }
                            .disabled(!model.canCheckPendingChatGPTSignIn)
                        Button(model.isCancellingPendingSignIn ? "Cancelling…" : "Cancel") {
                            model.cancelPendingChatGPTSignIn()
                        }
                        .disabled(model.isCancellingPendingSignIn)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 12) {
                        heading("Connect your subscription", subtitle: "Approve access in your browser.")
                        Text("Enter this code").font(.headline).textCase(nil)
                    }
                } footer: {
                    Text(
                        model.isSigningIn
                            ? "Waiting for browser approval…"
                            : "Return here after approval and check status."
                    )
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
                    } label: {
                        Label {
                            Text("Sign in")
                            Text("Use the ChatGPT account you want to monitor.")
                        } icon: {
                            Image(systemName: "1.circle")
                        }
                    }
                } header: {
                    heading("Connect your subscription", subtitle: "Approve access in your browser.")
                }
            }
            if let error = model.lastError {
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
                heading("Connect API monitoring", subtitle: "Choose the connections you want to use.")
            }
            Section {
                HStack {
                    Spacer()
                    Button("Continue") {
                        model.completeOnboarding()
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(CodexTheme.prominentTint)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.apiMonitor.isValidated)
                }
            }
        }
    }

    private func heading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title.weight(.semibold)).foregroundStyle(.primary)
            Text(subtitle).font(.body).foregroundStyle(.secondary)
        }
        .textCase(nil)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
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
