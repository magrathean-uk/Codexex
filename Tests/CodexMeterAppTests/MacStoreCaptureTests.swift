import AppKit
import SwiftUI
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

/// Opt-in App Store captures of real, frontmost Mac windows with sample data.
///
/// The test shows each scene on the built-in display, then writes `<scene>.request` with the window
/// number into `CODEXEX_MAC_STORE_OUTPUT` and waits for `<scene>.png`. A helper outside the test
/// process (AppStore/Screenshots/2027-01-ios27/capture.zsh) takes the window capture with
/// `screencapture -l`, because only it holds the screen-capture permission.
/// The quota numbers match the iPhone and iPad store set.
@MainActor
final class MacStoreCaptureTests: XCTestCase {
    func testPresentStoreWindowsForCapture() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["CODEXEX_MAC_STORE_CAPTURE"] == "1",
              let outputPath = environment["CODEXEX_MAC_STORE_OUTPUT"] else {
            throw XCTSkip("Opt in with CODEXEX_MAC_STORE_CAPTURE=1 and CODEXEX_MAC_STORE_OUTPUT.")
        }
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // Store captures use the default blue accent and window controls, whatever this Mac's own choice.
        UserDefaults.standard.setVolatileDomain(
            ["AppleAquaColorVariant": 1, "AppleAccentColor": 4], forName: UserDefaults.argumentDomain)
        defer { try? "done\n".write(to: output.appendingPathComponent("finished"), atomically: true, encoding: .utf8) }

        let suite = "MacStoreCaptureTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = makeIsolatedModel(
            provider: QueuedLocalUsageProvider(), settingsStore: CodexAppSettingsStore(defaults: defaults))
        model.setAppearanceMode(.dark)
        model.setMenuBarDisplayMode(.remaining)
        model.enablePreviewMode()

        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        defer { application.setActivationPolicy(.accessory) }
        let screen = Self.builtInScreen()

        for (name, plan) in [("01-quota", "PLUS"), ("02-weekly", "PRO")] {
            let popupModel = try loadedModel(plan: plan)
            try capturePopover(PopupRootView(model: popupModel), name: name, screen: screen, output: output)
        }
        try captureWindow(SettingsRootView(model: model, initialSection: .general).defaultAppStorage(defaults), title: "General",
                          size: NSSize(width: 820, height: 540), name: "03-settings", screen: screen, output: output)
        try captureWindow(SettingsRootView(model: model, initialSection: .appearance).defaultAppStorage(defaults), title: "Appearance",
                          size: NSSize(width: 820, height: 540), name: "04-appearance", screen: screen, output: output)
        try captureWindow(OnboardingRootView(model: model, onDismiss: {}, initialStep: .welcome), title: "Welcome",
                          size: NSSize(width: 640, height: 340), name: "05-onboarding", screen: screen, output: output)
    }

    /// A model that has read one synthetic answer, so the popup shows every section as it does in use.
    private func loadedModel(plan: String) throws -> CodexMenuBarModel {
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: Self.snapshot(now: Date(), plan: plan)),
            provider: StoreLocalUsageProvider())
        model.setAppearanceMode(.dark)
        model.setMenuBarDisplayMode(.remaining)
        Task { await model.refreshNow(manual: true) }
        let deadline = Date().addingTimeInterval(10)
        while model.snapshot == nil || model.isRefreshing || model.localUsageSummary == nil, Date() < deadline {
            settle(seconds: 0.05)
        }
        _ = try XCTUnwrap(model.snapshot, "The \(plan) reading did not load")
        return model
    }

    /// The same synthetic observation as the iPhone and iPad store set:
    /// 24% of 5-hour and 68% of weekly used on Plus, the same 68% on Pro, 12.50 credits.
    private static func snapshot(now: Date, plan: String) -> CodexSnapshot {
        let fiveHourReset = now.addingTimeInterval(118 * 60)
        let weeklyReset = now.addingTimeInterval(3 * 86_400)
        let pro = plan == "PRO"
        return CodexSnapshot(
            capturedAt: now,
            executablePath: "/Applications/Codexex.app/Contents/Helpers/codexex-helper",
            account: CodexAccount(authType: "preview", email: "reviewer@sample.invalid", planType: plan),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: pro
                        ? CodexQuotaWindow(usedPercent: 68, windowDurationMinutes: 10_080, resetsAt: weeklyReset)
                        : CodexQuotaWindow(usedPercent: 24, windowDurationMinutes: 300, resetsAt: fiveHourReset),
                    secondary: pro
                        ? nil
                        : CodexQuotaWindow(usedPercent: 68, windowDurationMinutes: 10_080, resetsAt: weeklyReset),
                    credits: CodexCredits(hasCredits: true, unlimited: false, balance: "12.50")
                )
            ]
        )
    }

    private static func builtInScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
        } ?? NSScreen.main
    }

    /// The popover uses the fitting height, as the app does.
    private func capturePopover<V: View>(_ view: V, name: String, screen: NSScreen?, output: URL) throws {
        let hosting = NSHostingController(rootView: view.frame(width: GlassTokens.popupWidth))
        let fitting = hosting.sizeThatFits(in: NSSize(width: GlassTokens.popupWidth, height: GlassTokens.popupMaxHeight))
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1512, height: 944)
        // A plain backdrop behind the popover, so its material blurs sample colour instead of other windows.
        let backdrop = NSWindow(contentRect: screen?.frame ?? visible, styleMask: [.borderless], backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.backgroundColor = NSColor(red: 0.09, green: 0.13, blue: 0.11, alpha: 1)
        backdrop.orderFrontRegardless()
        defer { backdrop.orderOut(nil) }
        // A one-point anchor under the menu bar, where the status item opens the popover.
        let anchor = NSWindow(
            contentRect: NSRect(x: visible.midX, y: visible.maxY - 2, width: 2, height: 2),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        anchor.isReleasedWhenClosed = false
        anchor.isOpaque = false
        anchor.backgroundColor = .clear
        anchor.level = .statusBar
        anchor.orderFrontRegardless()
        defer { anchor.orderOut(nil) }

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = hosting
        popover.contentSize = NSSize(width: GlassTokens.popupWidth,
                                     height: min(fitting.height, GlassTokens.popupMaxHeight))
        let anchorView = try XCTUnwrap(anchor.contentView)
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        defer { popover.close() }
        let window = try XCTUnwrap(hosting.view.window)
        // Popover windows refuse window capture, so the helper captures the popover body's screen region.
        let body = window.convertToScreen(hosting.view.convert(hosting.view.bounds, to: nil))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? body.maxY
        let region = "\(Int(body.minX)),\(Int(primaryHeight - body.maxY)),\(Int(body.width)),\(Int(body.height))"
        try awaitCapture(name: name, window: window, output: output, region: region)
    }

    private func captureWindow<V: View>(_ view: V, title: String, size: NSSize, name: String,
                                        screen: NSScreen?, output: URL) throws {
        let hosting = NSHostingController(rootView: view)
        hosting.sceneBridgingOptions = [.title, .toolbars]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = title
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        if let visible = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        }
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try awaitCapture(name: name, window: window, output: output)
    }

    private func awaitCapture(name: String, window: NSWindow, output: URL, region: String? = nil) throws {
        let application = NSApplication.shared
        let png = output.appendingPathComponent("\(name).png")
        try? FileManager.default.removeItem(at: png)
        application.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        window.makeKey()
        if window.canBecomeMain { window.makeMain() }
        settle(seconds: 1.5)
        application.activate(ignoringOtherApps: true)
        settle(seconds: 0.3)
        let target = region.map { "region \($0)" } ?? "window"
        let state = "\(window.windowNumber)\n\(target)\nactive=\(application.isActive) key=\(window.isKeyWindow) visible=\(window.isVisible)\n"
        try state.write(to: output.appendingPathComponent("\(name).request"), atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(90)
        while !FileManager.default.fileExists(atPath: png.path), Date() < deadline {
            // Keep the window active until the capture lands.
            if !application.isActive { application.activate(ignoringOtherApps: true) }
            settle(seconds: 0.1)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: png.path), "No window capture arrived for \(name)")
    }

    private func settle(seconds: TimeInterval) {
        let application = NSApplication.shared
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let next = min(deadline, Date().addingTimeInterval(0.02))
            if let event = application.nextEvent(matching: .any, until: next, inMode: .default, dequeue: true) {
                application.sendEvent(event)
            }
            RunLoop.main.run(until: next)
        }
    }
}

private struct StoreLocalUsageProvider: CodexLocalUsageProviding {
    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult {
        .available(LocalUsageFixtures.summary())
    }
}
