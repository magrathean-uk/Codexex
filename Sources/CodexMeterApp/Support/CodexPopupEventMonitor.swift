#if os(macOS)
import AppKit

/// Watches for clicks outside the popup while it is open, and only then.
///
/// AppKit closes the popup by itself on Escape and on a click elsewhere, so the monitors are removed
/// when the popover reports that it closes. Code that closes the popup does not have to remember them.
@MainActor
final class CodexPopupEventMonitor: NSObject, NSPopoverDelegate {
    /// Where the monitors are installed; a test gives a stand-in.
    @MainActor
    struct EventSource {
        /// Installs the monitors for other apps and for this one, and returns their tokens.
        var install: (_ onGlobalClick: @escaping @MainActor () -> Void, _ onLocalClick: @escaping @MainActor (NSEvent) -> Void) -> [Any]
        var remove: (Any) -> Void
    }

    private let popover: NSPopover
    private let source: EventSource
    private let isOutsidePopup: (NSEvent) -> Bool
    private var tokens: [Any] = []

    init(popover: NSPopover, source: EventSource, isOutsidePopup: @escaping (NSEvent) -> Bool) {
        self.popover = popover
        self.source = source
        self.isOutsidePopup = isOutsidePopup
        super.init()
        popover.delegate = self
    }

    /// Called once the popup is shown. A popover that did not open gets no monitors, because it
    /// would never report that it closes.
    func start() {
        stop()
        guard popover.isShown else { return }
        tokens = source.install(
            { [weak self] in self?.popover.performClose(nil) },
            { [weak self] event in
                guard let self, self.popover.isShown, self.isOutsidePopup(event) else { return }
                self.popover.performClose(nil)
            }
        )
    }

    /// Sent for every way of closing. The did-close message comes after the animation, when the
    /// popup may already be open again with new monitors.
    func popoverWillClose(_ notification: Notification) {
        stop()
    }

    private func stop() {
        let installed = tokens
        tokens = []
        installed.forEach(source.remove)
    }
}

extension CodexPopupEventMonitor.EventSource {
    static var system: Self {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        return Self(
            install: { onGlobalClick, onLocalClick in
                let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in
                    Task { @MainActor in
                        onGlobalClick()
                    }
                }
                let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { event in
                    onLocalClick(event)
                    return event
                }
                return [global, local].compactMap { $0 }
            },
            remove: { NSEvent.removeMonitor($0) }
        )
    }
}
#endif
