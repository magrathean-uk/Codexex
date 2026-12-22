import SwiftUI
import CodexMeterCore

struct OpenAIMonitorView: View {
    let monitor: OpenAIMonitorModel
    var configuration = true
    var preview = false
    @State private var key = ""
    @State private var kind: OpenAIAPIKeyKind = .regular
    @State private var showingUnofficialWarning = false
    @State private var showingBillingLogin = false
    @State private var openLoginAfterConsent = false
    @State private var confirmingReplacement = false
    @State private var confirmingBillingSignIn = false

    var body: some View {
        Group {
            if configuration { expandedContent }
            else { compactContent }
        }
        .buttonStyle(.bordered)
        .onAppear { if !preview { kind = monitor.keyKind == .billingSession && !monitor.unofficialBalanceEnabled ? .regular : monitor.keyKind; monitor.refresh(automatic: true) } }
        .onChange(of: monitor.unofficialBalanceEnabled) { _, enabled in
            if !enabled { showingBillingLogin = false; if kind == .billingSession { kind = .regular } }
        }
        .alert("Enable unofficial balance access?", isPresented: $showingUnofficialWarning) {
            Button("Cancel", role: .cancel) { openLoginAfterConsent = false }
            Button("Enable unofficial balance") {
                monitor.setUnofficialBalanceEnabled(true)
                guard monitor.unofficialBalanceEnabled else { return }
                if openLoginAfterConsent { openBillingSignIn() }
                else { monitor.refresh() }
                openLoginAfterConsent = false
            }
        } message: {
            Text("This is not an official or provider-approved method. It uses an undocumented billing endpoint and may breach account terms, resulting in account restrictions, suspension or a ban. Codexex copies the session token that the billing page uses. This token gives access to your OpenAI account and stays in this device’s Keychain until you replace it or disconnect. Sign-in cookies persist in the app’s own browser storage across retries and restarts. Disable stops monitoring; Disconnect, Remove saved browser sign-in or Reset App also clears the browser login. Private endpoints may change or stop working. Enable only if you accept these risks." + (monitor.billingSignInImpact.map { "\n\n" + $0 } ?? ""))
        }
        .sheet(isPresented: $showingBillingLogin) {
            if monitor.unofficialBalanceEnabled && !preview {
                OpenAIBillingLoginView(monitor: monitor, isAuthorized: { monitor.unofficialBalanceEnabled && !preview }) { session, organizationID in
                    guard monitor.unofficialBalanceEnabled else { return }
                    kind = .billingSession
                    monitor.saveKey(session, kind: .billingSession, organizationID: organizationID)
                }
            }
        }
    }

    private func openBillingSignIn() { monitor.beginBillingSignIn(); showingBillingLogin = true }

    /// A saved key shows its own progress; the first one has no other sign that it is being checked.
    private var isVerifyingFirstKey: Bool { monitor.isRefreshing && !monitor.hasKey }

    /// The field keeps a refused key, and anything typed since, so that it can be corrected or tried again.
    private func saveKey() {
        let entered = key
        monitor.saveKey(entered, kind: kind) { if key == entered { key = "" } }
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("OpenAI API", systemImage: "chart.bar.xaxis").font(.headline)
            Text("API billing is separate from your ChatGPT / Codex subscription. Monitoring sends read-only requests and never generates content.")
                .font(.caption).foregroundStyle(.secondary)
            if preview {
                Text("Preview — no API requests or credential changes.").font(.caption)
            } else {
                if monitor.hasKey {
                    VStack(alignment: .leading, spacing: 4) {
                        if let balance = monitor.balance {
                            Text(OpenAIAPIFormatting.currency(balance.remainingUSD, code: "USD"))
                                .font(.system(.largeTitle, design: .rounded, weight: .semibold)).monospacedDigit()
                            Text("remaining · unofficial balance source").font(.subheadline).foregroundStyle(.secondary)
                            Text("Checked \(balance.fetchedAt.formatted(date: .abbreviated, time: .shortened))\(monitor.connectionStatus.phase == .retained ? ". The latest check failed." : "")").font(.caption).foregroundStyle(.secondary)
                            Text(monitor.organizationID.map { "Organization: \($0)" } ?? "Default billing organization").font(.caption).foregroundStyle(.secondary)
                        } else {
                            let status = monitor.connectionStatus
                            Text(status.headline).font(.title3.weight(.semibold))
                            ForEach(status.capabilities, id: \.self) { capability in
                                Text(capability.label).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let error = monitor.balanceError { Text(error).font(.caption).foregroundStyle(.secondary) }
                    if configuration {
                    Label(monitor.isValidated ? (monitor.keyKind == .billingSession ? "Unofficial billing connection verified" : "Read-only API connection verified") : "Credential saved; connection not verified", systemImage: monitor.isValidated ? "checkmark.shield" : "key")
                    if let date = monitor.validatedAt { Text("\(monitor.isValidated ? "Connection verified" : "Last verified") \(date.formatted(date: .abbreviated, time: .shortened)). This is not a balance check time.").font(.caption).foregroundStyle(.secondary) }
                    }
                    if let report = monitor.report {
                        Text("Organization text-generation usage").font(.subheadline.bold())
                        Text("Last successful report: \(report.fetchedAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        if monitor.connectionStatus.phase == .retained {
                            Label("Previous result, checked \(report.fetchedAt.formatted(date: .abbreviated, time: .shortened)). The latest check failed.", systemImage: "clock.arrow.circlepath").font(.caption)
                        }
                        let intervals = OpenAIReportIntervals(report: report)
                        Text("Usage window: \(intervals.usage)").font(.caption)
                        LabeledContent("Requests", value: OpenAIAPIFormatting.count(report.usage.requests))
                        LabeledContent("Input tokens (includes cached)", value: OpenAIAPIFormatting.count(report.usage.inputTokens))
                        LabeledContent("Cached input tokens", value: OpenAIAPIFormatting.cachedInputText(report.usage))
                        LabeledContent("Output tokens", value: OpenAIAPIFormatting.count(report.usage.outputTokens))
                        ForEach(report.usage.byModel.keys.sorted(), id: \.self) { model in
                            LabeledContent {
                                Text(OpenAIAPIFormatting.count(report.usage.byModel[model, default: 0])).monospacedDigit()
                            } label: { Text("\(model) requests").lineLimit(2).truncationMode(.middle) }
                        }
                        Text("Cost window: \(intervals.costs)").font(.caption)
                        if intervals.windowsDiffer { Text("The usage and cost windows start at different times; compare them with care.").font(.caption).foregroundStyle(.secondary) }
                        if report.costsByCurrency.isEmpty { Text("No cost entries reported for this period.").font(.caption) }
                        ForEach(report.costsByCurrency.keys.sorted(), id: \.self) { currency in
                            LabeledContent("Reported cost (\(currency))", value: OpenAIAPIFormatting.currency(report.costsByCurrency[currency, default: 0], code: currency))
                        }
                        Text("Reports may be delayed. Reported costs are spending, not dollars remaining.").font(.caption).foregroundStyle(.secondary)
                    } else if configuration {
                        Text("Organization usage and cost reports need an Admin API key. Public API access does not establish a credit balance.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button(monitor.isRefreshing ? "Checking…" : "Refresh") { monitor.refresh() }.disabled(monitor.isRefreshing)
                    if let notice = monitor.refreshNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                }
                if let error = monitor.error { Text(error).font(.caption).foregroundStyle(.red) }
                Divider()
                if monitor.unofficialBalanceEnabled {
                    Label("Unofficial balance access enabled", systemImage: "exclamationmark.triangle").font(.subheadline)
                    Text("Not an official or provider-approved method. Account restrictions, suspension or a ban are possible. Private billing endpoints can change.").font(.caption).foregroundStyle(.secondary)
                    Button("Sign in for $ remaining") {
                        if monitor.billingSignInImpact == nil { openBillingSignIn() } else { confirmingBillingSignIn = true }
                    }
                    .confirmationDialog("Replace the saved connection?", isPresented: $confirmingBillingSignIn, titleVisibility: .visible) {
                        Button("Continue to sign-in") { openBillingSignIn() }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text(monitor.billingSignInImpact ?? "") }
                    Button("Disable unofficial balance", role: .destructive) {
                        showingBillingLogin = false
                        monitor.setUnofficialBalanceEnabled(false)
                        if kind == .billingSession { kind = .regular }
                    }
                } else {
                    Text("Balance monitoring off").font(.title3.weight(.semibold))
                    Text("This is a choice, not a failed check. Usage reports and API access work without it.").font(.caption).foregroundStyle(.secondary)
                    Button("Review unofficial balance option") { openLoginAfterConsent = true; showingUnofficialWarning = true }
                    Text("Off by default. Review the account-risk warning before enabling this option.").font(.caption).foregroundStyle(.secondary)
                }
                if configuration {
                    Divider()
                    Picker("Key type", selection: $kind) {
                        Text("Standard API key").tag(OpenAIAPIKeyKind.regular)
                        Text("Organization Admin key").tag(OpenAIAPIKeyKind.admin)
                        if monitor.unofficialBalanceEnabled { Text("Billing session token").tag(OpenAIAPIKeyKind.billingSession) }
                    }
                    Text(kind == .billingSession ? "Use your OpenAI billing session token (sess-). It grants account access, stays in this device’s Keychain, and may expire. This balance route is unofficial." : "Standard keys verify Models access. Select Admin only for an organization Admin API key with reporting permission.\(kind == .admin ? " An Admin key can manage the whole organization, so create a separate key that can only read usage and costs." : "") API keys are never sent to the private billing endpoint.").font(.caption).foregroundStyle(.secondary)
                    let keyFieldTitle = kind == .billingSession ? "Billing session token" : "API key"
                    // A hidden label lets the field span its row inside a grouped settings form.
                    SecureField(keyFieldTitle, text: $key, prompt: Text(keyFieldTitle))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    if let impact = monitor.replacementImpact(for: kind) { Text(impact).font(.caption).foregroundStyle(.secondary) }
                    if let kind = monitor.pendingReplacementKind { ProgressView("Verifying \(OpenAIReplacementImpact.name(kind)); the saved connection stays in use…").controlSize(.small) }
                    else if isVerifyingFirstKey { ProgressView("Verifying…").controlSize(.small) }
                    if let error = monitor.replacementError { Text(error).font(.caption).foregroundStyle(.red) }
                    HStack {
                        Button("Save and verify") {
                            if monitor.hasKey { confirmingReplacement = true } else { saveKey() }
                        }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isVerifyingFirstKey)
                        .confirmationDialog("Replace the saved connection?", isPresented: $confirmingReplacement, titleVisibility: .visible) {
                            Button("Replace and verify") { saveKey() }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text(monitor.replacementImpact(for: kind) ?? "") }
                        if monitor.hasKey || monitor.deletionPending { Button(monitor.deletionPending ? "Retry key removal" : "Disconnect", role: .destructive) {
                            showingBillingLogin = false
                            monitor.setUnofficialBalanceEnabled(false)
                            monitor.disconnect()
                            Task { await OpenAIBillingWebsiteData.clear() }
                        } }
                    }
                    Text("API credentials stay in this device’s Keychain. Billing sign-in cookies stay in the app’s own browser storage. Neither is synced or sent to Magrathean.").font(.caption).foregroundStyle(.secondary)
                    Button("Remove saved browser sign-in", role: .destructive) { Task { await OpenAIBillingWebsiteData.clear() } }
                }
            }
            Link("Open API usage dashboard", destination: URL(string: "https://platform.openai.com/usage")!)
                .font(.caption).buttonStyle(.borderless)
            Link("Open API billing", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!)
                .font(.caption).buttonStyle(.borderless)
        }
    }

    private var compactContent: some View {
        let status = monitor.connectionStatus
        return VStack(alignment: .leading, spacing: 8) {
            Label("OpenAI API", systemImage: "chart.bar.xaxis")
                .font(.headline)
            Text(monitor.balance.map { OpenAIAPIFormatting.currency($0.remainingUSD, code: "USD") + " remaining" } ?? status.headline)
                .font(.title3.weight(.semibold)).monospacedDigit()
                .lineLimit(2).minimumScaleFactor(0.8)
            Text(compactStatus).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if let notice = monitor.refreshNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var compactStatus: String {
        let status = monitor.connectionStatus
        let source = monitor.unofficialBalanceEnabled ? " · Unofficial" : ""
        if monitor.isRefreshing { return "Checking…" + source }
        if status.phase == .retained, let date = status.retainedCheckedAt ?? monitor.report?.fetchedAt {
            return "Update failed · previous result from " + date.formatted(date: .abbreviated, time: .shortened) + source
        }
        if monitor.error != nil { return "Update failed · see Settings" + source }
        if let balance = monitor.balance { return "Balance checked " + balance.fetchedAt.formatted(date: .omitted, time: .shortened) + source }
        if let report = monitor.report { return "Report checked " + report.fetchedAt.formatted(date: .omitted, time: .shortened) + " · balance " + (monitor.unofficialBalanceEnabled ? "unavailable" : "off") }
        if let date = monitor.validatedAt { return "Connection verified " + date.formatted(date: .omitted, time: .shortened) + " · balance " + (monitor.unofficialBalanceEnabled ? "unavailable" : "off") + source }
        return "Connection details in Settings" + source
    }
}
