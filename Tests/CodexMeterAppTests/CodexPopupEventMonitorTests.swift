import AppKit
import XCTest
@testable import CodexMeterApp

@MainActor
final class CodexPopupEventMonitorTests: XCTestCase {
    /// Counts monitors instead of installing them, and keeps the handlers so a test can send a click.
    @MainActor
    private final class Recorder {
        var installs = 0
        var removals = 0
        var installed: Set<Int> = []
        var globalClick: (@MainActor () -> Void)?
        var localClick: (@MainActor (NSEvent) -> Void)?

        var source: CodexPopupEventMonitor.EventSource {
            .init(
                install: { globalClick, localClick in
                    self.globalClick = globalClick
                    self.localClick = localClick
                    let tokens = [self.installs, self.installs + 1]
                    self.installs += 2
                    self.installed.formUnion(tokens)
                    return tokens
                },
                remove: { token in
                    self.removals += 1
                    XCTAssertNotNil((token as? Int).flatMap { self.installed.remove($0) }, "removed twice")
                }
            )
        }
    }

    /// Opens without a screen and reports closing to its delegate, as AppKit does.
    private final class StandInPopover: NSPopover {
        var simulatedVisibility = false
        var refusesToClose = false
        override var isShown: Bool { simulatedVisibility }

        override func performClose(_ sender: Any?) {
            guard simulatedVisibility, refusesToClose == false else { return }
            closeAsAppKitDoes()
        }

        /// Escape and a click elsewhere end here without any call from the app.
        func closeAsAppKitDoes() {
            simulatedVisibility = false
            (delegate as? CodexPopupEventMonitor)?
                .popoverWillClose(Notification(name: NSPopover.willCloseNotification, object: self))
        }
    }

    @MainActor
    private final class Bench {
        let popover = StandInPopover()
        let recorder = Recorder()
        let monitor: CodexPopupEventMonitor

        init(isOutsidePopup: Bool = true) {
            monitor = CodexPopupEventMonitor(popover: popover, source: recorder.source, isOutsidePopup: { _ in isOutsidePopup })
        }

        func open() {
            popover.simulatedVisibility = true
            monitor.start()
        }
    }

    private func makeClick() throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    func testNoMonitorIsLeftAfterAnyWayOfClosing() throws {
        let bench = Bench()
        let click = try makeClick()
        let dismissals: [(name: String, close: @MainActor () -> Void)] = [
            ("toggle, context menu and settings", { bench.popover.performClose(nil) }),
            ("Escape and transient", { bench.popover.closeAsAppKitDoes() }),
            ("click in another app", { bench.recorder.globalClick?() }),
            ("click elsewhere in this app", { bench.recorder.localClick?(click) })
        ]
        for (index, dismissal) in dismissals.enumerated() {
            bench.open()
            XCTAssertEqual(bench.recorder.installed.count, 2, dismissal.name)
            dismissal.close()
            XCTAssertFalse(bench.popover.isShown, dismissal.name)
            XCTAssertTrue(bench.recorder.installed.isEmpty, dismissal.name)
            XCTAssertEqual(bench.recorder.installs, 2 * (index + 1), dismissal.name)
            XCTAssertEqual(bench.recorder.removals, bench.recorder.installs, dismissal.name)
        }
    }

    func testClickInsideThePopupKeepsItAndItsMonitors() throws {
        let bench = Bench(isOutsidePopup: false)
        bench.open()
        bench.recorder.localClick?(try makeClick())
        XCTAssertTrue(bench.popover.isShown)
        XCTAssertEqual(bench.recorder.installed.count, 2)
    }

    func testPopupThatDoesNotOpenGetsNoMonitors() {
        let bench = Bench()
        bench.monitor.start()
        XCTAssertEqual(bench.recorder.installs, 0)
    }

    func testPopupThatRefusesToCloseKeepsItsMonitors() {
        let bench = Bench()
        bench.open()
        bench.popover.refusesToClose = true
        bench.popover.performClose(nil)
        XCTAssertEqual(bench.recorder.installed.count, 2)
    }

    func testStartingTwiceReplacesTheMonitors() {
        let bench = Bench()
        bench.open()
        bench.monitor.start()
        XCTAssertEqual(bench.recorder.installs, 4)
        XCTAssertEqual(bench.recorder.installed.count, 2)
    }

    /// The real popover, because the class relies on AppKit to report every close. It shows on the
    /// screen for a moment, so an ordinary test run leaves it out.
    func testRealPopoverReportsClosing() throws {
        guard ProcessInfo.processInfo.environment["CODEXEX_REAL_POPOVER_TEST"] == "1" else {
            throw XCTSkip("Opt in with CODEXEX_REAL_POPOVER_TEST=1; it shows a small popover.")
        }
        _ = NSApplication.shared
        let recorder = Recorder()
        let anchor = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 2, height: 2),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        anchor.orderFrontRegardless()
        defer { anchor.orderOut(nil) }
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        let popover = NSPopover()
        popover.animates = false
        popover.contentViewController = content
        let monitor = CodexPopupEventMonitor(popover: popover, source: recorder.source, isOutsidePopup: { _ in true })
        let view = try XCTUnwrap(anchor.contentView)

        let closings: [@MainActor () -> Void] = [{ popover.performClose(nil) }, { popover.close() }]
        for close in closings {
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            XCTAssertTrue(popover.isShown, "This session needs a screen to show a popover on.")
            monitor.start()
            XCTAssertEqual(recorder.installed.count, 2)
            close()
            XCTAssertFalse(popover.isShown)
            XCTAssertTrue(recorder.installed.isEmpty)
        }
        XCTAssertEqual(recorder.installs, 4)
        XCTAssertEqual(recorder.removals, 4)
    }
}
