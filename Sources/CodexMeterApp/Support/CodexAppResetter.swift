#if os(macOS)
import AppKit
import Carbon
import Foundation
import CodexMeterCore

struct CodexAppResetResult: Equatable {
    let errors: [String]

    var succeeded: Bool { errors.isEmpty }
    var message: String { errors.joined(separator: " ") }

    static let success = CodexAppResetResult(errors: [])
}

/// A confirmed reset that finished has its own way out, so the ordinary Quit prompt
/// ("Keep in Menu Bar") never runs on top of it.
@MainActor
enum CodexAppTermination {
    private(set) static var isResetCompleting = false

    /// Ends the app after a successful reset without the keep-running choice.
    static func terminateAfterReset() {
        isResetCompleting = true
        NSApp.terminate(nil)
    }

    /// Whether the ordinary Quit handler may offer the keep-running choice.
    static var allowsKeepRunningPrompt: Bool {
        isResetCompleting == false
            && endsSession(NSAppleEventManager.shared().currentAppleEvent) == false
    }

    /// macOS gives a reason for quitting only when it logs out, restarts or shuts down.
    static func endsSession(_ quitEvent: NSAppleEventDescriptor?) -> Bool {
        quitEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }
}

enum CodexAppResetter {
    /// Resets, then on full success clears the active presentation and terminates. After a failure
    /// some data can be gone already; `resume` restores display updates and the errors are returned.
    @discardableResult
    @MainActor
    static func resetAndQuit(
        disableLaunchAtLogin: () -> CodexLaunchAtLoginChangeResult = {
            CodexLaunchAtLoginManager.isRegistered
                ? CodexLaunchAtLoginManager.setEnabled(false)
                : CodexLaunchAtLoginChangeResult(isEnabled: false, errorMessage: nil)
        },
        resetData: () -> CodexAppResetResult = { resetLocalData() },
        finish: () -> Void = {},
        resume: () -> Void = {},
        terminate: () -> Void = { CodexAppTermination.terminateAfterReset() }
    ) -> CodexAppResetResult {
        let launchResult = disableLaunchAtLogin()
        var errors: [String] = []
        if launchResult.isEnabled {
            errors.append("Launch at login is still enabled.")
        }
        if let errorMessage = launchResult.errorMessage {
            errors.append("Could not disable launch at login: \(errorMessage)")
        }
        errors.append(contentsOf: resetData().errors)

        let result = CodexAppResetResult(errors: errors)
        if result.succeeded {
            finish()
            terminate()
        } else {
            resume()
        }
        return result
    }

    @discardableResult
    static func resetLocalData(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        applicationSupportURL: URL? = nil,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        deleteCredential: () throws -> Void = { try OpenAIAPICredentialStore().delete() },
        removeItem: ((URL) throws -> Void)? = nil
    ) -> CodexAppResetResult {
        // A key removal that an earlier Disconnect could not finish stays noted until the key is gone.
        let removalPendingKey = "codexex.openAIAPIKeyRemovalPending"
        let removalPending = defaults.bool(forKey: removalPendingKey)
        var errors: [String] = []
        defaults.removeObject(forKey: "codexex.unofficialOpenAIBalanceConsent.v1")
        defaults.removeObject(forKey: "codexex.unofficialOpenAIBalanceConsent.v2")
        do { try deleteCredential() } catch { errors.append("API key could not be removed from Keychain.") }
        if let bundleIdentifier {
            defaults.removePersistentDomain(forName: bundleIdentifier)
        }

        CodexAppSettingsStore(defaults: defaults).removeAll()
        // Up to here only the key can have failed.
        if removalPending, errors.isEmpty == false { defaults.set(true, forKey: removalPendingKey) }
        if defaults.synchronize() == false {
            errors.append("Settings could not be flushed.")
        }

        let supportURL = applicationSupportURL ?? defaultApplicationSupportURL(fileManager: fileManager)
        if fileManager.fileExists(atPath: supportURL.path) {
            do {
                if let removeItem {
                    try removeItem(supportURL)
                } else {
                    try fileManager.removeItem(at: supportURL)
                }
            } catch {
                errors.append("Application data could not be deleted: \(error.localizedDescription)")
            }
        }
        return CodexAppResetResult(errors: errors)
    }

    private static func defaultApplicationSupportURL(fileManager: FileManager) -> URL {
        let root = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return root.appendingPathComponent("Codexex", isDirectory: true)
    }
}
#endif
