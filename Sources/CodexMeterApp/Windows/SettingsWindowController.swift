#if os(macOS)
import AppKit
import SwiftUI

/// Codexex has a Dock icon and a place in the app switcher while Settings or Welcome is open.
@MainActor
enum CodexDockPresence {
    private static var openWindows: Set<ObjectIdentifier> = []

    static func opened(_ controller: NSWindowController) {
        openWindows.insert(ObjectIdentifier(controller))
        NSApp.setActivationPolicy(.regular)
    }

    static func closed(_ controller: NSWindowController) {
        openWindows.remove(ObjectIdentifier(controller))
        if openWindows.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: CodexMenuBarModel
    /// Shown on screen or minimised to the Dock: either way Settings is open.
    var isVisible: Bool {
        window?.isVisible == true || window?.isMiniaturized == true
    }

    init(model: CodexMenuBarModel) {
        self.model = model
        super.init(window: nil)
        shouldCascadeWindows = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func makeWindowIfNeeded() -> NSWindow {
        if let window {
            return window
        }

        let hostingController = NSHostingController(rootView: SettingsRootView(model: model))
        // SwiftUI's navigation title and toolbar drive the window's own title bar.
        hostingController.sceneBridgingOptions = [.title, .toolbars]
        let window = NSWindow(contentViewController: hostingController)

        window.title = "Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: GlassTokens.settingsWidth, height: GlassTokens.settingsHeight))
        window.contentMinSize = NSSize(width: 760, height: 540)
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self

        self.window = window
        return window
    }

    /// The one route to Settings: Command-comma, the app menu, the popup, the status menu and
    /// a reopen all land here and reuse the same window, selection and focus.
    func showSettingsWindow() {
        let window = makeWindowIfNeeded()
        CodexDockPresence.opened(self)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        CodexDockPresence.closed(self)
    }

    func closeSettingsWindow() {
        window?.close()
    }
}
#endif
