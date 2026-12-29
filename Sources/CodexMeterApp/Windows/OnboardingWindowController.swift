#if os(macOS)
import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let contentSize = NSSize(width: 560, height: 520)

    private let model: CodexMenuBarModel

    init(model: CodexMenuBarModel) {
        self.model = model
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func makeWindowIfNeeded() -> NSWindow {
        if let window {
            return window
        }

        let hosting = NSHostingController(
            rootView: OnboardingRootView(
                model: model,
                onDismiss: { [weak self] in
                    self?.close()
                }
            )
        )

        // SwiftUI's navigation title, back button and toolbar drive the window's own title bar.
        hosting.sceneBridgingOptions = [.title, .toolbars]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.title = "Welcome"
        window.setContentSize(Self.contentSize)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self

        self.window = window
        return window
    }

    func showWelcomeWindow() {
        let window = makeWindowIfNeeded()
        CodexDockPresence.opened(self)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        CodexDockPresence.closed(self)
    }
}
#endif
