import Foundation

enum CodexiOSAppResetter {
    /// Clears the preferences only. The model removes the sign-in, history, API key and notifications itself.
    static func resetLocalData(defaults: UserDefaults) {
        defaults.removeObject(forKey: "codexex.unofficialOpenAIBalanceConsent.v1")
        defaults.removeObject(forKey: "codexex.unofficialOpenAIBalanceConsent.v2")

        if let bundleIdentifier = Bundle.main.bundleIdentifier {
            defaults.removePersistentDomain(forName: bundleIdentifier)
        }

        for key in CodexiOSSettingsKeys.all {
            defaults.removeObject(forKey: key)
        }
        defaults.synchronize()
    }

    /// The former signature, until its last callers use `resetLocalData(defaults:)`.
    static func resetLocalData(
        defaults: UserDefaults,
        clearTokens: () throws -> Void,
        clearPendingAuth: () throws -> Void,
        clearHistory: () throws -> Void,
        clearAPIKey: () throws -> Void,
        clearNotifications: () -> Void
    ) throws {
        resetLocalData(defaults: defaults)
        clearNotifications()
        try clearTokens()
        try clearPendingAuth()
        try clearHistory()
        try clearAPIKey()
    }
}
