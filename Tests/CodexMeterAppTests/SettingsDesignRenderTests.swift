import AppKit
import SwiftUI
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

@MainActor
final class SettingsDesignRenderTests: XCTestCase {
    func testSettingsAndWelcomeRenderAtSupportedWindowSize() throws {
        let suite = "SettingsDesignRenderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = makeIsolatedModel(
            provider: makeQueuedProvider(), settingsStore: CodexAppSettingsStore(defaults: defaults))
        model.apiMonitor.setPreview(true)
        for appearance in [CodexAppearanceMode.light, .dark] {
            model.setAppearanceMode(appearance)
            for section in SettingsSection.allCases {
                try capture(SettingsRootView(model: model, initialSection: section).defaultAppStorage(defaults), name: "codexex-settings-\(section.rawValue)-\(appearance.rawValue)", appearance: appearance, width: 820, height: 540)
            }
            for destination in [SettingsAccountDestination.subscription, .api] {
                try capture(SettingsRootView(model: model, initialAccount: destination).defaultAppStorage(defaults), name: "codexex-account-\(destination)-\(appearance.rawValue)", appearance: appearance, width: 820, height: 540)
            }
            for step in [OnboardingStep.welcome, .subscription, .api, .finished] {
                try captureWelcome(step, model: model, appearance: appearance)
            }
        }
    }

    private func capture<V: View>(_ view: V, name: String, appearance: CodexAppearanceMode, width: CGFloat, height: CGFloat) throws {
        let host = NSHostingView(rootView: view.frame(width: width, height: height).transaction { $0.disablesAnimations = true })
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let panel = ActiveDesignRenderPanel(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        try capture(host, in: panel, name: name, appearance: appearance, size: host.frame.size)
    }

    /// Lays a step out as `OnboardingWindowController` does: at its size, below the bridged title bar.
    private func captureWelcome(_ step: OnboardingStep, model: CodexMenuBarModel, appearance: CodexAppearanceMode) throws {
        let hosting = NSHostingController(
            rootView: OnboardingRootView(model: model, onDismiss: {}, initialStep: step)
                .transaction { $0.disablesAnimations = true })
        hosting.sceneBridgingOptions = [.title, .toolbars]
        let size = OnboardingWindowController.contentSize
        let panel = ActiveDesignRenderPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.contentViewController = hosting
        panel.setContentSize(size)
        let name = "codexex-onboarding-\(step)-\(appearance.rawValue)"
        try capture(hosting.view, in: panel, name: name, appearance: appearance, size: size) {
            assertReachable(step, in: panel, name: name)
        }
    }

    /// The form scrolls up and down but not sideways, so an action has to lie within the window's width.
    private func assertReachable(_ step: OnboardingStep, in panel: NSPanel, name: String) {
        let title: String
        let actions: [String]
        switch step {
        case .welcome: (title, actions) = ("Welcome to Codexex", ["ChatGPT subscription", "API monitoring", "Try with sample data"])
        case .subscription: (title, actions) = ("Subscription", ["Sign in with ChatGPT"])
        case .api: (title, actions) = ("API monitoring", ["Continue"])
        case .finished: (title, actions) = ("Setup complete", ["Done"])
        }
        XCTAssertEqual(panel.title, title, name)
        if step == .subscription || step == .api {
            let items = (panel.toolbar?.visibleItems ?? []).filter { ![.space, .flexibleSpace].contains($0.itemIdentifier) }
            XCTAssertFalse(items.isEmpty, "\(name) has no back button")
        }
        let elements = accessibilityElements(in: panel)
        for action in actions {
            let matches = elements.filter { element in
                [element.accessibilityLabel(), element.accessibilityTitle()].contains { $0?.hasPrefix(action) == true }
            }
            XCTAssertFalse(matches.isEmpty, "\(name) has no “\(action)” among \(elements.count) accessibility elements")
            for match in matches {
                let frame = match.accessibilityFrame()
                XCTAssertGreaterThan(frame.width, 0, "\(name): “\(action)” has no size")
                XCTAssertGreaterThanOrEqual(frame.minX, panel.frame.minX - 0.5, "\(name): “\(action)” starts outside the window")
                XCTAssertLessThanOrEqual(frame.maxX, panel.frame.maxX + 0.5, "\(name): “\(action)” ends outside the window")
            }
        }
    }

    private func capture(
        _ host: NSView, in panel: NSPanel, name: String, appearance: CodexAppearanceMode, size: NSSize,
        check: () throws -> Void = {}
    ) throws {
        panel.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        panel.isReleasedWhenClosed = false
        let application = NSApplication.shared
        let outputDirectory = ProcessInfo.processInfo.environment["SETTINGS_DESIGN_RENDER_OUTPUT"]
        // Only the pictures need an active window; an ordinary test run leaves the keyboard focus alone.
        if outputDirectory != nil {
            application.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderBack(nil)
        }
        defer { panel.orderOut(nil); panel.contentViewController = nil; panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        let settleDeadline = Date().addingTimeInterval(0.25)
        while Date() < settleDeadline {
            let nextDeadline = min(settleDeadline, Date().addingTimeInterval(0.01))
            if outputDirectory != nil,
               let event = application.nextEvent(matching: .any, until: nextDeadline, inMode: .default, dequeue: true) {
                application.sendEvent(event)
            }
            RunLoop.main.run(until: nextDeadline)
        }
        if outputDirectory != nil { panel.makeKey() }
        host.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try check()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertEqual(bitmap.size.width, size.width, accuracy: 0.5)
        XCTAssertEqual(bitmap.size.height, size.height, accuracy: 0.5)
        XCTAssertTrue(hasContent(bitmap), "\(name) is empty")
        if let directory = outputDirectory {
            let destination = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("\(name).png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: destination, options: .atomic)
            let state = "{\"keyWindow\":\(panel.isKeyWindow),\"appActive\":\(application.isActive),\"appearance\":\"\(appearance.rawValue)\"}\n"
            try state.write(to: destination.deletingPathExtension().appendingPathExtension("json"), atomically: true, encoding: .utf8)
        }
    }
}

/// An empty page is one colour throughout.
private func hasContent(_ bitmap: NSBitmapImageRep) -> Bool {
    let first = bitmap.colorAt(x: 0, y: 0)
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) where bitmap.colorAt(x: x, y: y) != first {
            return true
        }
    }
    return false
}

@MainActor
private func accessibilityElements(in root: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
    var visited = Set<ObjectIdentifier>()
    var result: [any NSAccessibilityProtocol] = []
    func visit(_ element: any NSAccessibilityProtocol) {
        guard visited.insert(ObjectIdentifier(element as AnyObject)).inserted else { return }
        result.append(element)
        for child in element.accessibilityChildren() ?? [] {
            if let child = child as? any NSAccessibilityProtocol { visit(child) }
        }
        // AppKit can omit the hosting wrapper from the accessibility tree.
        if let window = element as? NSWindow, let content = window.contentView { visit(content) }
        if let view = element as? NSView {
            for subview in view.subviews { visit(subview) }
        }
    }
    visit(root)
    return result
}

private final class ActiveDesignRenderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
