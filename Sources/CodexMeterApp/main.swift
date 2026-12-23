#if os(macOS)
import SwiftUI
import AppKit
import Observation

/// Hosts the unit tests, which build their own models, and nothing else.
private struct TestHostApp: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}

// `main()` does not return, so a test run never creates the real model, its windows or its services below.
if CodexexTelemetry.isHostingTests {
    TestHostApp.main()
}

private let sharedModel = CodexMenuBarModel()
private let sharedSettingsWindowController = SettingsWindowController(model: sharedModel)
private let sharedOnboardingWindowController = OnboardingWindowController(model: sharedModel)
private var sharedStatusItemController: CodexStatusItemController?
private var popupUseRecordedAt: Date?

DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
    Task { @MainActor in
        await sharedModel.start()
        recordCodexexMacSetup()
    }
}

/// The day's `active` and the setup (mode, refresh, macOS); never the account or usage numbers.
/// Sample data is not a setup.
@MainActor
private func recordCodexexMacSetup() {
    CodexexTelemetry.sceneBecameActive()
    guard sharedModel.previewModeEnabled == false else { return }
    CodexexTelemetry.recordSetup(
        signedIn: sharedModel.isSignedIn, apiKey: sharedModel.apiMonitor.hasKey,
        liveActivity: nil,
        refreshSeconds: sharedModel.autoRefreshEnabled ? sharedModel.refreshIntervalSeconds : nil)
}

/// Opening the popup does not activate the app. Once a day is enough, because each record also reads the remote switch.
@MainActor
private func recordCodexexMacPopupUse() {
    if let popupUseRecordedAt, Calendar.current.isDateInToday(popupUseRecordedAt) { return }
    popupUseRecordedAt = Date()
    recordCodexexMacSetup()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidBecomeActive(_ notification: Notification) {
        recordCodexexMacSetup()
        // Both can change in System Settings while Codexex runs.
        sharedModel.refreshNotificationAuthorization()
        sharedModel.refreshLaunchAtLoginStatus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        CodexexTelemetry.start()
        let appIcon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        appIcon.isTemplate = false
        NSApp.applicationIconImage = appIcon
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { _ in
            Task { await CodexexTelemetry.refreshSwitch() }
        }
        sharedModel.refreshLaunchAtLoginStatus()
        sharedStatusItemController = CodexStatusItemController(
            model: sharedModel,
            openSettings: {
                sharedSettingsWindowController.showSettingsWindow()
            },
            popupOpened: { recordCodexexMacPopupUse() }
        )

        if sharedModel.needsSetup {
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
        if sharedModel.needsSetup {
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
