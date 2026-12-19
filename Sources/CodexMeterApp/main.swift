#if os(macOS)
import SwiftUI
import AppKit
import Observation
private let sharedModel = CodexMenuBarModel()
private let sharedSettingsWindowController = SettingsWindowController(model: sharedModel)
private let sharedOnboardingWindowController = OnboardingWindowController(model: sharedModel)
private var sharedStatusItemController: CodexStatusItemController?

DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
    Task { @MainActor in
        await sharedModel.start()
        recordCodexexMacSetup()
    }
}

/// The day's `active` and the setup (mode, refresh, macOS); never the account or usage numbers.
@MainActor
private func recordCodexexMacSetup() {
    CodexexTelemetry.sceneBecameActive()
    CodexexTelemetry.recordSetup(
        signedIn: sharedModel.isSignedIn, apiKey: sharedModel.apiMonitor.hasKey,
        liveActivity: nil, refreshSeconds: sharedModel.refreshIntervalSeconds)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidBecomeActive(_ notification: Notification) {
        recordCodexexMacSetup()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {        NSApp.setActivationPolicy(.accessory)
        CodexexTelemetry.start()
        let appIcon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        appIcon.isTemplate = false
        NSApp.applicationIconImage = appIcon
        CodexLaunchAtLoginManager.syncStoredState()
        sharedStatusItemController = CodexStatusItemController(
            model: sharedModel,
            openSettings: {
                sharedSettingsWindowController.showSettingsWindow()
            }
        )

        if sharedModel.hasCompletedOnboarding == false {
            sharedOnboardingWindowController.showWelcomeWindow()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard CodexAppTermination.allowsKeepRunningPrompt else {
            return .terminateNow
        }
        guard sharedSettingsWindowController.isVisible else {
            return .terminateNow
        }

        let alert = NSAlert()
        alert.messageText = "Quit Codexex?"
        alert.informativeText = "You can keep Codexex running in the menu bar and close only Settings."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Keep in Menu Bar")
        alert.addButton(withTitle: "Quit")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            sharedSettingsWindowController.closeSettingsWindow()
            return .terminateCancel
        }

        return .terminateNow
    }

    /// Opening Codexex again (Finder, Spotlight) is the way back when the menu extra is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if sharedModel.hasCompletedOnboarding == false {
            sharedOnboardingWindowController.showWelcomeWindow()
        } else {
            sharedSettingsWindowController.showSettingsWindow()
        }
        return true
    }
}

struct CodexMeterMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The scene only anchors the standard commands; the window itself has one owner,
        // `SettingsWindowController`.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    sharedSettingsWindowController.showSettingsWindow()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

CodexMeterMenuBarApp.main()
#else
print("CodexMeterApp is macOS 26+ only.")
#endif
