import SwiftUI
import WebKit
import CodexMeterCore

@MainActor enum OpenAIBillingWebsiteData {
    private static let identifier = UUID(uuidString: "0844C977-8F32-48D0-B10E-9E677E93A834")!
    static var store: WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier: identifier) }
    static func clear() async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

/// What the sheet shows about its web page: whose page it is, whether it can go back and whether it failed to load.
@MainActor @Observable private final class OpenAIBillingPage {
    @ObservationIgnored weak var webView: WKWebView?
    var host: String?
    var canGoBack = false
    var loadFailed = false
    /// Counts committed pages, so that waiting for a session starts again on each one.
    var commits = 0

    func openBilling() {
        webView?.load(URLRequest(url: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!))
    }
}

/// Only instantiated after the user accepts the unofficial-monitoring disclosure.
/// The sheet stays open after the browser hands off a session so validation progress and the outcome are visible.
struct OpenAIBillingLoginView: View {
    let monitor: OpenAIMonitorModel
    let isAuthorized: @MainActor () -> Bool
    let onSession: @MainActor (String, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var received = false
    @State private var page = OpenAIBillingPage()
    @State private var waitedTooLong = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header stays outside any scrolling content so Close is always reachable.
            HStack {
                Text("Unofficial OpenAI balance sign-in").font(.headline)
                Spacer()
                Button(received ? "Done" : "Close") {
                    if !received { monitor.cancelBillingSignIn() }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            // The warning stays prominent but scrolls on short screens instead of pushing the browser away.
            ScrollView {
                Text("Not an official or provider-approved method. Account restrictions, suspension or a ban are possible. Your password is handled by OpenAI. Codexex copies the session token that the billing page uses. This token gives access to your OpenAI account and stays in this device’s Keychain until you replace it or disconnect. Sign-in cookies stay in the app’s own browser storage across retries and restarts. This sign-in is optional. Once verified, it replaces a saved API key, and usage reports stop.")
                    .font(.callout).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 110)
            if received {
                outcomePanel
            } else if isAuthorized() {
                HStack {
                    Button("Back", systemImage: "chevron.backward") { page.webView?.goBack() }.disabled(!page.canGoBack)
                    // The end of the name says whose site it is, so a long name loses its beginning.
                    if let host = page.host { Label(host, systemImage: "lock").lineLimit(1).truncationMode(.head) }
                }
                .font(.callout)
                if page.loadFailed || waitedTooLong {
                    HStack(alignment: .firstTextBaseline) {
                        Text(page.loadFailed ? "This page could not be loaded. Check your connection and try again." : "No billing session has arrived yet. Finish signing in, then try again. If that does not help, OpenAI may have changed the page.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { waitedTooLong = false; page.loadFailed = false; page.openBilling() }
                    }
                }
                OpenAIBillingBrowser(page: page, isAuthorized: isAuthorized) { token, organizationID in
                    guard isAuthorized(), !received else { return }
                    received = true
                    onSession(token, organizationID)
                }
                .frame(minHeight: 220)
                .task(id: page.commits) {
                    waitedTooLong = false
                    // Other hosts belong to the sign-in itself, which may take as long as the person needs.
                    guard page.host == "platform.openai.com" else { return }
                    try? await Task.sleep(for: .seconds(30))
                    if !Task.isCancelled { waitedTooLong = true }
                }
            } else {
                Text("Unofficial monitoring is disabled.")
            }
        }
        .padding()
        #if os(macOS)
        // Fits inside the 560 × 520 Welcome window.
        .frame(minWidth: 480, minHeight: 380)
        #endif
        .onChange(of: isAuthorized()) { _, allowed in
            if !allowed { dismiss() }
        }
    }

    private var outcomePanel: some View {
        let outcome = monitor.billingSignIn
        return VStack(alignment: .leading, spacing: 10) {
            switch outcome {
            case .validating, .idle, .waitingForSignIn:
                ProgressView(OpenAIBillingSignInOutcome.validating.title)
            case .succeeded:
                Label(outcome.title, systemImage: "checkmark.circle.fill").font(.headline)
            case .failed:
                Label(outcome.title, systemImage: "exclamationmark.triangle.fill").font(.headline)
            case .cancelled:
                Label(outcome.title, systemImage: "xmark.circle").font(.headline)
            }
            Text((outcome == .idle || outcome == .waitingForSignIn ? OpenAIBillingSignInOutcome.validating : outcome).detail ?? "")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

private struct OpenAIBillingBrowser {
    let page: OpenAIBillingPage
    let isAuthorized: @MainActor () -> Bool
    let onSession: @MainActor (String, String?) -> Void

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        let page: OpenAIBillingPage
        let isAuthorized: @MainActor () -> Bool
        let onSession: @MainActor (String, String?) -> Void
        private var delivered = false
        var backObservation: NSKeyValueObservation?
        init(page: OpenAIBillingPage, isAuthorized: @escaping @MainActor () -> Bool, onSession: @escaping @MainActor (String, String?) -> Void) {
            self.page = page; self.isAuthorized = isAuthorized; self.onSession = onSession
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard isAuthorized(), !delivered, message.name == "billingSession", message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.protocol == "https",
                  message.frameInfo.securityOrigin.host == "platform.openai.com",
                  let body = message.body as? [String: Any], let token = body["token"] as? String,
                  token.hasPrefix("sess-"), (10...4096).contains(token.utf8.count),
                  token.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else { return }
            let organizationID = body["organizationID"] as? String
            if let organizationID {
                guard organizationID.hasPrefix("org-"), (5...128).contains(organizationID.utf8.count),
                      organizationID.unicodeScalars.allSatisfy({ (48...57).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value) || $0 == "-" || $0 == "_" }) else { return }
            }
            delivered = true
            onSession(token, organizationID)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            isAuthorized() && action.request.url?.scheme == "https" ? .allow : .cancel
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            page.host = webView.url?.host()
            page.loadFailed = false
            page.commits += 1
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { loadFailed(error) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { loadFailed(error) }
        private func loadFailed(_ error: any Error) {
            let error = error as NSError
            // A redirect or this browser's own https rule ends a load on purpose: cancelled, or interrupted by policy (102).
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
            if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
            page.loadFailed = true
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if isAuthorized(), action.targetFrame == nil, action.request.url?.scheme == "https" {
                webView.load(action.request)
            }
            return nil
        }
    }

    @MainActor func makeBrowser(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        guard isAuthorized() else { return WKWebView(frame: .zero, configuration: configuration) }
        configuration.websiteDataStore = OpenAIBillingWebsiteData.store
        configuration.userContentController.add(context.coordinator, name: "billingSession")
        configuration.userContentController.addUserScript(WKUserScript(source: Self.observer,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let browser = WKWebView(frame: .zero, configuration: configuration)
        browser.navigationDelegate = context.coordinator
        browser.uiDelegate = context.coordinator
        page.webView = browser
        // The page can change its address without a new load, so the button follows the browser itself.
        context.coordinator.backObservation = browser.observe(\.canGoBack, options: [.new]) { [page] view, _ in
            MainActor.assumeIsolated { page.canGoBack = view.canGoBack }
        }
        page.openBilling()
        return browser
    }

    @MainActor static func deactivate(_ browser: WKWebView) {
        browser.configuration.userContentController.removeScriptMessageHandler(forName: "billingSession")
        browser.configuration.userContentController.removeAllUserScripts()
        browser.evaluateJavaScript("window.__codexexDisableBillingObserver?.()", completionHandler: nil)
        browser.stopLoading()
    }

    // Observes only the page's outgoing billing authorization, never password fields or responses.
    static let observer = #"""
    (() => {
      if (location.origin !== 'https://platform.openai.com') return;
      let delivered = false;
      let disabled = false;
      function billing(url) {
        try {
          const u = new URL(url, location.href);
          return u.origin === 'https://api.openai.com' &&
            /^\/(v1\/)?dashboard\/billing\//.test(u.pathname);
        } catch (_) { return false; }
      }
      function capture(value, organizationID) {
        if (disabled || delivered || typeof value !== 'string' || !value.startsWith('Bearer sess-')) return;
        const token = value.slice(7);
        if (token.length < 10 || token.length > 4096 || /[^\x21-\x7e]/.test(token)) return;
        if (organizationID != null && !/^org-[A-Za-z0-9_-]{1,124}$/.test(organizationID)) return;
        delivered = true;
        window.webkit.messageHandlers.billingSession.postMessage({token, organizationID: organizationID || null});
      }
      const originalFetch = window.fetch;
      window.fetch = function(input, options) {
        try {
          if (billing(typeof input === 'string' || input instanceof URL ? String(input) : input.url)) {
            const headers = new Headers(options && options.headers ? options.headers : input.headers);
            capture(headers.get('Authorization'), headers.get('OpenAI-Organization'));
          }
        } catch (_) {}
        return originalFetch.apply(this, arguments);
      };
      const originalOpen = XMLHttpRequest.prototype.open;
      const originalHeader = XMLHttpRequest.prototype.setRequestHeader;
      const originalSend = XMLHttpRequest.prototype.send;
      const requestHeaders = new WeakMap();
      const eligible = new WeakSet();
      XMLHttpRequest.prototype.open = function(method, url) {
        eligible.delete(this);
        requestHeaders.set(this, {});
        if (billing(url)) eligible.add(this);
        return originalOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
        if (eligible.has(this)) requestHeaders.get(this)[String(name).toLowerCase()] = String(value);
        return originalHeader.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        if (eligible.has(this)) {
          const headers = requestHeaders.get(this);
          capture(headers.authorization, headers['openai-organization']);
        }
        return originalSend.apply(this, arguments);
      };
      window.__codexexDisableBillingObserver = function() {
        disabled = true;
        window.fetch = originalFetch;
        XMLHttpRequest.prototype.open = originalOpen;
        XMLHttpRequest.prototype.setRequestHeader = originalHeader;
        XMLHttpRequest.prototype.send = originalSend;
      };
    })();
    """#
}

#if os(macOS)
extension OpenAIBillingBrowser: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator(page: page, isAuthorized: isAuthorized, onSession: onSession) }
    func makeNSView(context: Context) -> WKWebView { makeBrowser(context: context) }
    func updateNSView(_ view: WKWebView, context: Context) { if !isAuthorized() { Self.deactivate(view) } }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        Self.deactivate(view)
        view.navigationDelegate = nil; view.uiDelegate = nil
    }
}
#else
extension OpenAIBillingBrowser: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator(page: page, isAuthorized: isAuthorized, onSession: onSession) }
    func makeUIView(context: Context) -> WKWebView { makeBrowser(context: context) }
    func updateUIView(_ view: WKWebView, context: Context) { if !isAuthorized() { Self.deactivate(view) } }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        Self.deactivate(view)
        view.navigationDelegate = nil; view.uiDelegate = nil
    }
}
#endif
