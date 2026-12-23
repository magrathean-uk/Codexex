#if os(macOS)
import Foundation
import SwiftUI
import CodexMeterCore

enum PopupHistoryMode: String, CaseIterable {
    case dailyPeaks
    case thisCycle
    case monthly

    var title: String {
        switch self {
        case .dailyPeaks:
            return "Daily peaks"
        case .thisCycle:
            return "This cycle"
        case .monthly:
            return "Monthly"
        }
    }
}

enum CodexMenuBarDisplayMode: String, CaseIterable {
    case used
    case remaining
    case pace

    var title: String {
        switch self {
        case .used:
            return "Used"
        case .remaining:
            return "Left"
        case .pace:
            return "Pace"
        }
    }

    /// Direction of the plain latest-reading figure. Pace adds a separately labelled projection.
    var displayDirection: CodexQuotaDisplayDirection {
        switch self {
        case .used, .pace: .used
        case .remaining: .left
        }
    }
}

enum CodexAppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system:
            return "System"
        case .light:
            return "Light"
        case .dark:
            return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

struct CodexAppSettingsSnapshot: Equatable {
    let hasCompletedOnboarding: Bool
    let previewModeEnabled: Bool
    let autoRefreshEnabled: Bool
    let refreshIntervalSeconds: Int
    let launchAtLoginEnabled: Bool
    let showWeeklyInMenubar: Bool
    let menuBarDisplayMode: CodexMenuBarDisplayMode
    let appearanceMode: CodexAppearanceMode
    let defaultHistoryMode: PopupHistoryMode
    let codexSessionsPath: String?
    let codexSessionsBookmark: Data?
    let isLocalUsageStopped: Bool
    let summarySnoozeFingerprint: String?
    let summarySnoozeExpiresAt: Date?
    let quotaNotificationsEnabled: Bool
    let quotaNotificationReceipts: CodexQuotaNotificationReceipts
}

/// The one place for the key, the default and the limits of every setting.
struct CodexAppSettingsStore {
    private enum Key {
        static let hasCompletedOnboarding = "codexex.hasCompletedOnboarding"
        static let previewModeEnabled = "codexex.previewModeEnabled"
        static let autoRefreshEnabled = "codexex.autoRefreshEnabled"
        static let refreshIntervalSeconds = "codexex.refreshIntervalSeconds"
        static let launchAtLoginEnabled = "codexex.launchAtLoginEnabled"
        static let showWeeklyInMenubar = "codexex.showWeeklyInMenubar"
        static let menuBarDisplayMode = "codexex.menuBarDisplayMode"
        static let menuBarDisplayModeSettled = "codexex.menuBarDisplayModeSettled"
        static let appearanceMode = "codexex.appearanceMode"
        static let defaultHistoryMode = "codexex.defaultHistoryMode"
        static let codexSessionsPath = "codexex.codexSessionsPath"
        static let codexSessionsBookmark = "codexex.codexSessionsBookmark"
        static let isLocalUsageStopped = "codexex.localUsageStopped"
        static let lastAccountScope = "codexex.lastAccountScope"
        static let summarySnoozeFingerprint = "codexex.summarySnoozeFingerprint"
        static let summarySnoozeExpiresAt = "codexex.summarySnoozeExpiresAt"
        static let quotaNotificationsEnabled = "codexex.quotaNotificationsEnabled"
        static let quotaNotificationFingerprints = "codexex.quotaNotificationFingerprints"

        static let all = [
            hasCompletedOnboarding,
            previewModeEnabled,
            autoRefreshEnabled,
            refreshIntervalSeconds,
            launchAtLoginEnabled,
            showWeeklyInMenubar,
            menuBarDisplayMode,
            menuBarDisplayModeSettled,
            appearanceMode,
            defaultHistoryMode,
            codexSessionsPath,
            codexSessionsBookmark,
            isLocalUsageStopped,
            lastAccountScope,
            summarySnoozeFingerprint,
            summarySnoozeExpiresAt,
            quotaNotificationsEnabled,
            quotaNotificationFingerprints,
            CodexDiscreetPreference.defaultsKey
        ] + CodexQuotaNotificationKind.allCases.map(\.enabledKey)
    }

    private static let minimumRefreshIntervalSeconds = 300

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func snapshot() -> CodexAppSettingsSnapshot {
        CodexAppSettingsSnapshot(
            hasCompletedOnboarding: hasCompletedOnboarding,
            previewModeEnabled: previewModeEnabled,
            autoRefreshEnabled: autoRefreshEnabled,
            refreshIntervalSeconds: refreshIntervalSeconds,
            launchAtLoginEnabled: launchAtLoginEnabled,
            showWeeklyInMenubar: showWeeklyInMenubar,
            menuBarDisplayMode: menuBarDisplayMode,
            appearanceMode: appearanceMode,
            defaultHistoryMode: defaultHistoryMode,
            codexSessionsPath: codexSessionsPath,
            codexSessionsBookmark: codexSessionsBookmark,
            isLocalUsageStopped: isLocalUsageStopped,
            summarySnoozeFingerprint: summarySnoozeFingerprint,
            summarySnoozeExpiresAt: summarySnoozeExpiresAt,
            quotaNotificationsEnabled: quotaNotificationsEnabled,
            quotaNotificationReceipts: quotaNotificationReceipts
        )
    }

    var hasCompletedOnboarding: Bool {
        defaults.bool(forKey: Key.hasCompletedOnboarding)
    }

    var discreetSummariesEnabled: Bool {
        CodexDiscreetPreference.isEnabled(defaults)
    }

    var previewModeEnabled: Bool {
        bool(forKey: Key.previewModeEnabled, defaultValue: false)
    }

    var autoRefreshEnabled: Bool {
        bool(forKey: Key.autoRefreshEnabled, defaultValue: true)
    }

    var refreshIntervalSeconds: Int {
        max(
            defaults.object(forKey: Key.refreshIntervalSeconds) as? Int ?? Self.minimumRefreshIntervalSeconds,
            Self.minimumRefreshIntervalSeconds
        )
    }

    var launchAtLoginEnabled: Bool {
        bool(forKey: Key.launchAtLoginEnabled, defaultValue: false)
    }

    var showWeeklyInMenubar: Bool {
        bool(forKey: Key.showWeeklyInMenubar, defaultValue: true)
    }

    var codexSessionsPath: String? {
        defaults.string(forKey: Key.codexSessionsPath)
    }

    var codexSessionsBookmark: Data? {
        defaults.data(forKey: Key.codexSessionsBookmark)
    }

    /// The person ended local activity. Without this mark the default folder would be read again.
    var isLocalUsageStopped: Bool {
        bool(forKey: Key.isLocalUsageStopped, defaultValue: false)
    }

    /// The opaque mark of the account that was signed in at the last successful check.
    var lastAccountScope: CodexAccountScope? {
        defaults.string(forKey: Key.lastAccountScope).map(CodexAccountScope.init(rawValue:))
    }

    var codexSessionsURL: URL {
        if let codexSessionsPath {
            return URL(fileURLWithPath: codexSessionsPath)
        }
        return CodexLocalUsageDirectoryReader.defaultSessionsURL()
    }

    static func normalizedCodexSessionsURL(_ url: URL) -> URL {
        if url.lastPathComponent == ".codex" {
            return url.appending(path: "sessions", directoryHint: .isDirectory)
        }
        return url
    }

    func codexSessionsSecurityScopedURL(
        resolver: (Data, inout Bool) throws -> URL = { bookmark, isStale in
            try URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        }
    ) -> URL? {
        guard let bookmark = codexSessionsBookmark else { return nil }
        var isStale = false
        guard let url = try? resolver(bookmark, &isStale), isStale == false else { return nil }
        return url
    }

    var menuBarDisplayMode: CodexMenuBarDisplayMode {
        enumValue(
            forKey: Key.menuBarDisplayMode,
            defaultValue: CodexMenuBarDisplayMode.remaining
        )
    }

    var appearanceMode: CodexAppearanceMode {
        enumValue(
            forKey: Key.appearanceMode,
            defaultValue: CodexAppearanceMode.system
        )
    }

    var defaultHistoryMode: PopupHistoryMode {
        enumValue(
            forKey: Key.defaultHistoryMode,
            defaultValue: PopupHistoryMode.dailyPeaks
        )
    }

    var quotaNotificationsEnabled: Bool {
        bool(forKey: Key.quotaNotificationsEnabled, defaultValue: false)
    }

    func isQuotaNotificationEnabled(_ kind: CodexQuotaNotificationKind) -> Bool {
        bool(forKey: kind.enabledKey, defaultValue: true)
    }

    /// Notifications are on; the preferences hold which of them the person kept.
    func quotaNotificationPreferences(discreet: Bool) -> CodexQuotaNotificationPreferences {
        CodexQuotaNotificationPreferences(choicesIn: defaults, discreet: discreet)
    }

    var quotaNotificationReceipts: CodexQuotaNotificationReceipts {
        CodexQuotaNotificationReceipts(
            rawFingerprints: defaults.dictionary(forKey: Key.quotaNotificationFingerprints)?.compactMapValues {
                $0 as? String
            } ?? [:]
        )
    }

    var summarySnoozeFingerprint: String? {
        defaults.string(forKey: Key.summarySnoozeFingerprint)
    }

    var summarySnoozeExpiresAt: Date? {
        defaults.object(forKey: Key.summarySnoozeExpiresAt) as? Date
    }

    func setHasCompletedOnboarding(_ value: Bool) {
        defaults.set(value, forKey: Key.hasCompletedOnboarding)
    }

    func setPreviewModeEnabled(_ value: Bool) {
        defaults.set(value, forKey: Key.previewModeEnabled)
    }

    func setAutoRefreshEnabled(_ value: Bool) {
        defaults.set(value, forKey: Key.autoRefreshEnabled)
    }

    func setRefreshIntervalSeconds(_ value: Int) {
        defaults.set(max(value, Self.minimumRefreshIntervalSeconds), forKey: Key.refreshIntervalSeconds)
    }

    func setLaunchAtLoginEnabled(_ value: Bool) {
        defaults.set(value, forKey: Key.launchAtLoginEnabled)
    }

    func setShowWeeklyInMenubar(_ value: Bool) {
        defaults.set(value, forKey: Key.showWeeklyInMenubar)
    }

    /// Up to 2026.12.0 the menu bar showed what was used until a mode was chosen. An installation that was
    /// set up then keeps that direction; the first launch of a new one only notes that nothing has to be kept.
    func settleMenuBarDisplayMode() {
        guard defaults.bool(forKey: Key.menuBarDisplayModeSettled) == false else { return }
        defaults.set(true, forKey: Key.menuBarDisplayModeSettled)
        if hasCompletedOnboarding, defaults.object(forKey: Key.menuBarDisplayMode) == nil {
            setMenuBarDisplayMode(.used)
        }
    }

    func setMenuBarDisplayMode(_ value: CodexMenuBarDisplayMode) {
        defaults.set(value.rawValue, forKey: Key.menuBarDisplayMode)
    }

    func setAppearanceMode(_ value: CodexAppearanceMode) {
        defaults.set(value.rawValue, forKey: Key.appearanceMode)
    }

    func setDefaultHistoryMode(_ value: PopupHistoryMode) {
        defaults.set(value.rawValue, forKey: Key.defaultHistoryMode)
    }

    func setCodexSessionsPath(_ value: String?) {
        setOptional(value, forKey: Key.codexSessionsPath)
    }

    func setCodexSessionsBookmark(_ value: Data?) {
        setOptional(value, forKey: Key.codexSessionsBookmark)
    }

    func setLocalUsageStopped(_ value: Bool) {
        defaults.set(value, forKey: Key.isLocalUsageStopped)
    }

    func setLastAccountScope(_ value: CodexAccountScope?) {
        setOptional(value?.rawValue, forKey: Key.lastAccountScope)
    }

    func setCodexSessionsFolder(url: URL?) {
        guard let url else {
            setCodexSessionsPath(nil)
            setCodexSessionsBookmark(nil)
            return
        }

        let sessionsURL = Self.normalizedCodexSessionsURL(url)
        setCodexSessionsPath(sessionsURL.path)
        let bookmark = try? sessionsURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        setCodexSessionsBookmark(bookmark)
    }

    func setQuotaNotificationsEnabled(_ value: Bool) {
        defaults.set(value, forKey: Key.quotaNotificationsEnabled)
    }

    func setQuotaNotification(_ kind: CodexQuotaNotificationKind, enabled: Bool) {
        defaults.set(enabled, forKey: kind.enabledKey)
    }

    func setQuotaNotificationReceipts(_ receipts: CodexQuotaNotificationReceipts) {
        let fingerprints = receipts.rawFingerprints
        setOptional(fingerprints.isEmpty ? nil : fingerprints, forKey: Key.quotaNotificationFingerprints)
    }

    func setSummarySnoozeFingerprint(_ value: String?) {
        setOptional(value, forKey: Key.summarySnoozeFingerprint)
    }

    func setSummarySnoozeExpiresAt(_ value: Date?) {
        setOptional(value, forKey: Key.summarySnoozeExpiresAt)
    }

    func removeAll() {
        for key in Key.all {
            defaults.removeObject(forKey: key)
        }
    }

    private func bool(forKey key: String, defaultValue: Bool) -> Bool {
        if defaults.object(forKey: key) == nil {
            return defaultValue
        }
        return defaults.bool(forKey: key)
    }

    private func enumValue<Value: RawRepresentable>(
        forKey key: String,
        defaultValue: Value
    ) -> Value where Value.RawValue == String {
        guard let rawValue = defaults.string(forKey: key),
              let value = Value(rawValue: rawValue) else {
            return defaultValue
        }
        return value
    }

    private func setOptional(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
#endif
