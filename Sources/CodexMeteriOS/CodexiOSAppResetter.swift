import Foundation

enum CodexiOSAppResetter {
    /// Clears the preferences only. The model removes the sign-in, history, API key and notifications itself.
    static func resetLocalData(defaults: UserDefaults) {
        defaults.removeObject(forKey: "codexex.unofficialOpenAIBalanceConsent.v1")
        defaults.removeObject(forKey: "codexex.unofficialOpenAIBalanceConsent.v2")

        // Other defaults, as in a test, must not empty the app's own.
        if defaults === UserDefaults.standard, let bundleIdentifier = Bundle.main.bundleIdentifier {
            defaults.removePersistentDomain(forName: bundleIdentifier)
        }

        for key in CodexiOSSettingsKeys.all {
            defaults.removeObject(forKey: key)
        }
        defaults.synchronize()
    }
}
