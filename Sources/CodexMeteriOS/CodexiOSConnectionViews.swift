import SwiftUI
import CodexMeterCore

struct CodexiOSSubscriptionConnectionView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: CodexiOSModel

    static func status(for model: CodexiOSModel) -> String {
        if model.previewModeEnabled { return "Preview" }
        if model.isSigningIn || model.isCheckingSavedAccount { return "Checking" }
        if model.hasPendingSignIn { return "Waiting" }
        if model.isSignedIn { return "Connected" }
        if model.liveAccountState == .authExpired { return "Sign in again" }
        if model.liveAccountState == .unavailable { return "Unavailable" }
        return "Not connected"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: Self.status(for: model))
                if model.isSignedIn, let plan = model.snapshot?.account.displayPlan { LabeledContent("Plan", value: plan) }
            } footer: { Text("View your usage limits and reset times. On Plus, Pro and Business, ChatGPT and Codex can share one allowance.") }
            if model.previewModeEnabled {
                Section { Text("Turn off Preview mode in Settings to connect an account.").foregroundStyle(.secondary) }
            } else if model.hasPendingSignIn {
                // The code stays selectable while a check runs; only a progress row is added.
                Section {
                    if let code = model.deviceCode {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Device code").font(.subheadline).foregroundStyle(.secondary)
                            Text(code).font(.title2.monospaced().bold()).textSelection(.enabled)
                                .accessibilityIdentifier("ios.signIn.deviceCode")
                            if let address = model.verificationURL {
                                Text(verbatim: address.absoluteString).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                                    .accessibilityIdentifier("ios.signIn.address")
                            }
                            Button(CodexSignInApprovalOutcome.copyTitle, systemImage: "doc.on.doc") { model.copyCode() }
                                .buttonStyle(.bordered).accessibilityIdentifier("ios.signIn.copyCode")
                        }.padding(.vertical, 8)
                    }
                    if model.isSigningIn || model.isCheckingSavedAccount {
                        ProgressView("Checking approval…")
                    }
                } footer: { Text("Enter this code in your browser, then return here.") }
                    .transition(.opacity)
                Section {
                    Button(model.hasOpenedSignInPage ? CodexSignInApprovalAction.checkStatus.title : CodexSignInApprovalAction.openBrowser.title) {
                        Task { if model.hasOpenedSignInPage { await model.checkSignIn() } else { await model.openSignInPage() } }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).buttonSizing(.flexible)
                    .tint(CodexiOSTheme.prominentTint)
                    .disabled(model.isSigningIn || model.isCheckingSavedAccount)
                    .accessibilityIdentifier("ios.signIn.primaryAction")
                    Button(model.hasOpenedSignInPage ? "Open browser again" : CodexSignInApprovalAction.checkStatus.title) {
                        Task { if model.hasOpenedSignInPage { await model.openSignInPage() } else { await model.checkSignIn() } }
                    }
                    .disabled(model.isSigningIn || model.isCheckingSavedAccount)
                    Button(CodexSignInApprovalAction.startAgain.title) { Task { await model.restartSignIn() } }
                    Button(CodexSignInApprovalOutcome.cancelTitle, role: .destructive) { Task { await model.cancelSignIn() } }
                }
            } else if model.isSigningIn || model.isCheckingSavedAccount {
                Section { ProgressView("Connecting…") }
                    .transition(.opacity)
            } else if model.isSignedIn {
                Section {
                    Button("Refresh quota") { Task { await model.refresh() } }.disabled(model.isRefreshing || model.isRetryCoolingDown)
                    Button("Sign out", role: .destructive) { Task { await model.signOut() } }
                }
            } else {
                Section {
                    Button(model.liveAccountState == .unavailable ? "Try again" : "Sign in with ChatGPT") {
                        Task { if model.liveAccountState == .unavailable { await model.refresh() } else { await model.beginSignIn() } }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).buttonSizing(.flexible)
                    .tint(CodexiOSTheme.prominentTint)
                    .disabled(model.liveAccountState == .unavailable && (model.isRefreshing || model.isRetryCoolingDown))
                    .accessibilityIdentifier("ios.signIn.primaryAction")
                    if model.liveAccountState == .unavailable {
                        Button("Sign out", role: .destructive) { Task { await model.signOut() } }
                    }
                } footer: { Text(model.liveAccountState == .unavailable ? "Retry your saved connection." : "You get a code first, then your browser opens to approve the connection.") }
                    .transition(.opacity)
            }
            if let error = model.errorMessage {
                Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.primary).font(.callout).fixedSize(horizontal: false, vertical: true) }
            } else if !model.previewModeEnabled, let feedback = signInFeedback {
                Section { Text(feedback).font(.callout).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
        .tint(CodexiOSTheme.actionTint)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.hasPendingSignIn)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.isSigningIn)
    }

    private var signInFeedback: String? {
        if let outcome = model.signInApproval {
            switch outcome {
            case .waiting: return nil
            // The service says whether it asked, and how long to wait before it asks again.
            case .stillPending: return model.statusMessage
            case .codeCopied, .browserUnavailable, .timedOut, .expired, .cancelled:
                return outcome.message
            }
        }
        if model.statusMessage.hasPrefix("Try again ") { return model.statusMessage }
        return nil
    }
}

struct CodexiOSAPIConnectionView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let monitor: OpenAIMonitorModel
    var preview = false
    var onContinue: (() -> Void)?

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: preview ? "Preview" : monitor.connectionStatus.shortStatus)
                if !preview, monitor.hasKey { Text(monitor.connectionStatus.headline).font(.subheadline) }
                if !preview { ForEach(monitor.connectionStatus.capabilities, id: \.self) { Text($0.label).font(.footnote).foregroundStyle(.secondary) } }
                NavigationLink("API key") { CodexiOSAPIKeySetupView(monitor: monitor, preview: preview) }
                    .accessibilityIdentifier("ios.api.keySetup")
                NavigationLink {
                    CodexiOSPrepaidBalanceView(monitor: monitor, preview: preview)
                } label: {
                    let layout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Text("Prepaid balance")
                            .fixedSize(horizontal: false, vertical: true)
                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        Text(monitor.balance.map { OpenAIAPIFormatting.balance($0) } ?? (monitor.unofficialBalanceEnabled ? "Unavailable" : "Off"))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }.accessibilityIdentifier("ios.api.balanceSetup")
                NavigationLink("Usage and costs") { CodexiOSAPIReportView(monitor: monitor, preview: preview) }
                    .accessibilityIdentifier("ios.api.reports")
            } footer: { Text("API billing is separate from your ChatGPT subscription and its credits.\(onContinue == nil ? "" : " Continue stays unavailable until the latest check succeeds, so it never implies an unverified choice.")") }
            CodexiOSAPIErrorSections(monitor: monitor)
        }
        .navigationTitle("OpenAI API").navigationBarTitleDisplayMode(.inline)
        .tint(CodexiOSTheme.actionTint)
        .toolbar {
            if let onContinue {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue", action: onContinue).disabled(!monitor.canContinue)
                        .accessibilityIdentifier("ios.api.continue")
                }
            }
        }
        .onAppear { if !preview { monitor.refresh(automatic: true) } }
    }
}

/// A refused new key and a failed check of the saved one are separate facts, so neither hides the other.
private struct CodexiOSAPIErrorSections: View {
    let monitor: OpenAIMonitorModel
    /// Shown only when nothing else failed.
    var balanceError: String?
    /// Replaces the longer text about an entry that is not a key.
    var invalidKeyText: String?
    var onDismiss: () -> Void = {}

    var body: some View {
        if let refused = monitor.replacementError {
            Section {
                label(refused)
                Button("Dismiss") { monitor.dismissReplacementError(); onDismiss() }
                    .accessibilityLabel("Dismiss the failed replacement")
                    .accessibilityIdentifier("ios.api.dismissReplacement")
            }
            if let error = monitor.error { Section { label(error) } }
        } else if let error = monitor.error ?? balanceError {
            Section { label(error) }
        }
    }

    private func label(_ error: String) -> some View {
        let isInvalidKey = error == OpenAIAPIError.invalidKey.localizedDescription
        return Label(isInvalidKey ? invalidKeyText ?? error : error, systemImage: "exclamationmark.circle")
            .font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct CodexiOSAPIKeySetupView: View {
    let monitor: OpenAIMonitorModel
    let preview: Bool
    @State private var key = ""
    @State private var kind: OpenAIAPIKeyKind = .regular
    @FocusState private var keyFocused: Bool
    @State private var confirmingReplacement = false
    #if DEBUG
    init(monitor: OpenAIMonitorModel, preview: Bool, initialKey: String = "") {
        self.monitor = monitor
        self.preview = preview
        _key = State(initialValue: initialKey)
    }
    #endif
    var body: some View {
        Form {
            Section {
                Picker("Key type", selection: $kind) {
                    Text("Standard").tag(OpenAIAPIKeyKind.regular)
                    Text("Admin").tag(OpenAIAPIKeyKind.admin)
                    if monitor.unofficialBalanceEnabled { Text("Billing session").tag(OpenAIAPIKeyKind.billingSession) }
                }
                SecureField(kind == .billingSession ? "Billing session token" : "API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                    .focused($keyFocused).submitLabel(.done).onSubmit(saveKey)
                    .disabled(preview || monitor.isRefreshing)
                    .privacySensitive().accessibilityIdentifier("ios.api.key")
                if let impact = monitor.replacementImpact(for: kind) { Text(impact).font(.footnote).foregroundStyle(.secondary) }
                Button("Save and verify", action: saveKey)
                    .confirmationDialog("Replace the saved connection?", isPresented: $confirmingReplacement, titleVisibility: .visible) {
                        Button("Replace and verify") { commitSave() }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text(monitor.replacementImpact(for: kind) ?? "") }
                    .buttonStyle(.borderedProminent).controlSize(.large).buttonSizing(.flexible)
                    .tint(CodexiOSTheme.prominentTint)
                    .disabled(!canSaveKey)
                    .accessibilityIdentifier("ios.api.saveKey")
                if monitor.isRefreshing {
                    ProgressView(monitor.pendingReplacementKind.map { "Verifying \(OpenAIReplacementImpact.name($0)); the saved connection stays in use…" } ?? "Verifying…")
                }
                else if monitor.isValidated, monitor.error == nil { Label(monitor.connectionStatus.headline, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            } footer: { Text(kind == .admin ? "Use an Admin key for organization reports. It can manage the whole organization, so create a separate key that can only read usage and costs. Credentials stay in this device’s Keychain." : "Credentials stay in this device’s Keychain.") }
            CodexiOSAPIErrorSections(monitor: monitor, invalidKeyText: "Enter a valid OpenAI key.") { key = "" }
            if monitor.hasKey || monitor.deletionPending {
                Section {
                    Button(monitor.deletionPending ? "Retry key removal" : "Disconnect monitoring", role: .destructive) { monitor.disconnectAndClearSignIn() }.disabled(preview)
                } footer: { if monitor.hasKey, let note = monitor.disconnectNote { Text(note) } }
            }
        }
        .navigationTitle("API key").navigationBarTitleDisplayMode(.inline)
        .tint(CodexiOSTheme.actionTint)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { keyFocused = false }
            }
        }
        .onAppear { kind = monitor.keyKind == .billingSession && !monitor.unofficialBalanceEnabled ? .regular : monitor.keyKind }
    }

    private var canSaveKey: Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !monitor.isRefreshing && !preview
    }

    private func saveKey() {
        guard canSaveKey else { return }
        if monitor.hasKey { keyFocused = false; confirmingReplacement = true } else { commitSave() }
    }

    private func commitSave() {
        monitor.saveKey(key, kind: kind) { key = "" }
        if monitor.isRefreshing { keyFocused = false }
    }
}

private struct CodexiOSPrepaidBalanceView: View {
    let monitor: OpenAIMonitorModel
    let preview: Bool
    @State private var showingWarning = false
    @State private var showingLogin = false
    @State private var confirmingReplacement = false
    var body: some View {
        Form {
            Section {
                LabeledContent("Remaining") {
                    Text(monitor.balance.map { OpenAIAPIFormatting.balance($0) } ?? (monitor.unofficialBalanceEnabled ? "Unavailable" : "Off")).monospacedDigit()
                }
                if let balance = monitor.balance {
                    LabeledContent("Balance checked", value: balance.fetchedAt.formatted(date: .abbreviated, time: .shortened))
                    Text(monitor.organizationText).foregroundStyle(.secondary)
                } else if let date = monitor.validatedAt { LabeledContent(monitor.isValidated ? "Connection verified" : "Last verified", value: date.formatted(date: .abbreviated, time: .shortened)) }
                LabeledContent("Automatic balance", value: monitor.unofficialBalanceEnabled ? "On" : "Off")
            } footer: { Text(monitor.unofficialBalanceEnabled ? "The billing sign-in replaces a saved API key. A connection check time is not a balance check time." : "Balance monitoring is off by choice. This is not a failed check; API key access and reports work without it.") }
            Section {
                Button("Connect billing account") {
                    if !monitor.unofficialBalanceEnabled { showingWarning = true }
                    else if monitor.billingSignInImpact != nil { confirmingReplacement = true }
                    else { openSignIn() }
                }
                .confirmationDialog("Replace the saved connection?", isPresented: $confirmingReplacement, titleVisibility: .visible) {
                    Button("Continue to sign-in") { openSignIn() }
                    Button("Cancel", role: .cancel) {}
                } message: { Text(monitor.billingSignInImpact ?? "") }
                .buttonStyle(.borderedProminent).controlSize(.large).buttonSizing(.flexible).disabled(preview)
                .tint(CodexiOSTheme.prominentTint)
                .accessibilityIdentifier("ios.api.billingSignIn")
                if monitor.unofficialBalanceEnabled {
                    Button("Refresh balance") { monitor.refresh() }.disabled(monitor.isRefreshing || preview)
                    if monitor.isRefreshing { ProgressView("Refreshing…") }
                    if let notice = monitor.refreshNotice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                    Button("Disable automatic balance", role: .destructive) { showingLogin = false; monitor.setUnofficialBalanceEnabled(false) }.disabled(preview)
                }
                Button("Remove saved browser sign-in", role: .destructive) { Task { await OpenAIBillingWebsiteData.clear() } }.disabled(preview)
            }
            CodexiOSAPIErrorSections(monitor: monitor, balanceError: monitor.balanceError)
            Section { Link("Open API billing", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!) }
        }
        .navigationTitle("Prepaid balance").navigationBarTitleDisplayMode(.inline)
        .tint(CodexiOSTheme.actionTint)
        .alert("Enable unofficial balance access?", isPresented: $showingWarning) {
            Button("Cancel", role: .cancel) {}
            Button("Enable unofficial balance") { monitor.setUnofficialBalanceEnabled(true); if monitor.unofficialBalanceEnabled { openSignIn() } }
        } message: {
            Text(monitor.unofficialBalanceWarning)
        }
        .sheet(isPresented: $showingLogin) {
            if monitor.unofficialBalanceEnabled && !preview {
                OpenAIBillingLoginView(monitor: monitor, isAuthorized: { monitor.unofficialBalanceEnabled && !preview }) { session, organization in
                    guard monitor.unofficialBalanceEnabled else { return }
                    monitor.saveKey(session, kind: .billingSession, organizationID: organization)
                }
            }
        }
        .onChange(of: monitor.unofficialBalanceEnabled) { _, enabled in if !enabled { showingLogin = false } }
    }

    private func openSignIn() { monitor.beginBillingSignIn(); showingLogin = true }
}

private struct CodexiOSAPIReportView: View {
    let monitor: OpenAIMonitorModel
    let preview: Bool
    var body: some View {
        Form {
            if let report = monitor.report {
                let intervals = OpenAIReportIntervals(report: report)
                if monitor.connectionStatus.phase == .retained {
                    Section { Label("Previous result, checked \(report.fetchedAt.formatted(date: .abbreviated, time: .shortened)). The latest check failed.", systemImage: "clock.arrow.circlepath").font(.callout) }
                }
                Section {
                    LabeledContent("Requests", value: OpenAIAPIFormatting.count(report.usage.requests))
                    LabeledContent("Input tokens", value: OpenAIAPIFormatting.count(report.usage.inputTokens))
                    LabeledContent("Cached input tokens", value: OpenAIAPIFormatting.cachedInputText(report.usage))
                    LabeledContent("Output tokens", value: OpenAIAPIFormatting.count(report.usage.outputTokens))
                } header: { Text("Text-generation usage") } footer: {
                    Text("\(intervals.usage). Input includes cached tokens. Embeddings, images, speech and transcription are not counted here, but they are part of the costs.")
                }
                if !report.usage.byModel.isEmpty {
                    Section("Requests by model") {
                        ForEach(report.usage.byModel.keys.sorted(), id: \.self) { name in
                            LabeledContent {
                                Text(OpenAIAPIFormatting.count(report.usage.byModel[name, default: 0])).monospacedDigit()
                            } label: { Text(name).lineLimit(3).truncationMode(.middle) }
                        }
                    }
                }
                Section {
                    if report.costsByCurrency.isEmpty { Text("No cost entries reported for this period.").foregroundStyle(.secondary) }
                    ForEach(report.costsByCurrency.keys.sorted(), id: \.self) { currency in
                        LabeledContent("Cost (\(currency))", value: OpenAIAPIFormatting.currency(report.costsByCurrency[currency, default: 0], code: currency))
                    }
                    LabeledContent("Report checked", value: report.fetchedAt.formatted(date: .abbreviated, time: .shortened))
                } header: { Text("Costs") } footer: {
                    Text("\(intervals.costs). \(intervals.windowsDiffer ? "This window starts at a different time from usage. " : "")Reported spending may be delayed.")
                }
            } else {
                Section { Text("Connect an organization Admin key to view usage and cost reports. Standard keys verify access only.").foregroundStyle(.secondary) }
            }
            Section {
                Button("Refresh reports") { monitor.refresh() }.disabled(!monitor.hasKey || monitor.isRefreshing || preview)
                if monitor.isRefreshing { ProgressView("Refreshing…") }
                if let notice = monitor.refreshNotice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                Link("Open API usage", destination: URL(string: "https://platform.openai.com/usage")!)
            }
            if let error = monitor.error { Section { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true) } }
        }
        .navigationTitle("Usage and costs").navigationBarTitleDisplayMode(.inline)
        .tint(CodexiOSTheme.actionTint)
    }
}

#if DEBUG
/// Native render-test entry points; authentication and monitor behavior remain injected by the caller.
@MainActor enum CodexiOSConnectionDesignFixtures {
    static func key(monitor: OpenAIMonitorModel, initialKey: String = "") -> some View {
        CodexiOSAPIKeySetupView(monitor: monitor, preview: false, initialKey: initialKey)
    }

    static func balance(monitor: OpenAIMonitorModel) -> some View {
        CodexiOSPrepaidBalanceView(monitor: monitor, preview: false)
    }

    static func reports(monitor: OpenAIMonitorModel) -> some View {
        CodexiOSAPIReportView(monitor: monitor, preview: false)
    }
}
#endif
