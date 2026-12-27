import XCTest
import CodexMeterCore
@testable import CodexMeterApp

final class CodexAppSettingsTests: XCTestCase {
    func testPopupSettingsDefaults() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        let snapshot = store.snapshot()

        XCTAssertTrue(snapshot.autoRefreshEnabled)
        XCTAssertEqual(snapshot.defaultHistoryMode, .dailyPeaks)
        XCTAssertEqual(snapshot.menuBarDisplayMode, .remaining)
        XCTAssertNil(snapshot.codexSessionsPath)
        XCTAssertNil(snapshot.codexSessionsBookmark)
        XCTAssertFalse(snapshot.quotaNotificationsEnabled)
    }

    func testNewPopupSettingsPersist() {
        let defaults = makeDefaults()
        let store = CodexAppSettingsStore(defaults: defaults)

        store.setDefaultHistoryMode(.monthly)
        store.setMenuBarDisplayMode(.pace)

        let snapshot = store.snapshot()
        XCTAssertEqual(snapshot.defaultHistoryMode, .monthly)
        XCTAssertEqual(snapshot.menuBarDisplayMode, .pace)
    }

    func testInstallationSetUpBeforeTheLeftDefaultKeepsTheUsedDirection() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        store.setHasCompletedOnboarding(true)

        store.settleMenuBarDisplayMode()

        XCTAssertEqual(store.menuBarDisplayMode, .used)
    }

    func testNewInstallationStaysOnLeftAfterSetup() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())

        store.settleMenuBarDisplayMode()
        store.setHasCompletedOnboarding(true)
        store.settleMenuBarDisplayMode()

        XCTAssertEqual(store.menuBarDisplayMode, .remaining)
    }

    func testChosenMenuBarModeSurvivesTheUpdate() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        store.setHasCompletedOnboarding(true)
        store.setMenuBarDisplayMode(.pace)

        store.settleMenuBarDisplayMode()

        XCTAssertEqual(store.menuBarDisplayMode, .pace)
    }

    @MainActor
    func testModelReadsTheKeptMenuBarMode() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        store.setHasCompletedOnboarding(true)

        let model = makeIsolatedModel(provider: QueuedLocalUsageProvider(), settingsStore: store)

        XCTAssertEqual(model.menuBarDisplayMode, .used)
    }

    func testStoredMenuModesKeepTheirNamesAndDirections() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        let modes: [(CodexMenuBarDisplayMode, String, CodexQuotaDisplayDirection)] = [
            (.used, "used", .used),
            (.remaining, "remaining", .left),
            (.pace, "pace", .used)
        ]
        for (mode, name, direction) in modes {
            store.setMenuBarDisplayMode(mode)
            XCTAssertEqual(store.menuBarDisplayMode.rawValue, name)
            XCTAssertEqual(store.menuBarDisplayMode.displayDirection, direction)
        }
    }

    func testRefreshIntervalIsNeverShorterThanFiveMinutes() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        XCTAssertEqual(store.refreshIntervalSeconds, 300)

        store.setRefreshIntervalSeconds(30)
        XCTAssertEqual(store.refreshIntervalSeconds, 300)

        store.setRefreshIntervalSeconds(600)
        XCTAssertEqual(store.refreshIntervalSeconds, 600)
    }

    func testQuotaNotificationSettingsPersistAndClear() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())

        store.setQuotaNotificationsEnabled(true)
        store.setQuotaNotificationReceipts(CodexQuotaNotificationReceipts(deliveredFingerprints: [
            .fiveHourPressure: "fiveHourPressure|1800007200|92"
        ]))

        XCTAssertTrue(store.snapshot().quotaNotificationsEnabled)
        XCTAssertEqual(
            store.quotaNotificationReceipts.deliveredFingerprints[.fiveHourPressure],
            "fiveHourPressure|1800007200|92"
        )

        store.setQuotaNotificationsEnabled(false)
        store.setQuotaNotificationReceipts(.empty)

        XCTAssertFalse(store.snapshot().quotaNotificationsEnabled)
        XCTAssertTrue(store.quotaNotificationReceipts.deliveredFingerprints.isEmpty)
    }

    func testEmptyReceiptsForNextAccountReplaceThePreviousAccount() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        store.setQuotaNotificationReceipts(CodexQuotaNotificationReceipts(
            deliveredFingerprints: [.fiveHourPressure: "fiveHourPressure|1800007200"],
            accountScope: "synthetic-account-a"
        ))
        XCTAssertEqual(store.quotaNotificationReceipts.accountScope, "synthetic-account-a")
        XCTAssertTrue(store.quotaNotificationReceipts.belongsToOtherAccount(than: nil))

        // What a confirmed switch stores when the next account has nothing to deliver.
        store.setQuotaNotificationReceipts(CodexQuotaNotificationReceipts(
            deliveredFingerprints: [:],
            accountScope: "synthetic-account-b"
        ))

        XCTAssertTrue(store.quotaNotificationReceipts.deliveredFingerprints.isEmpty)
        // The account stays noted, so a later reading without an account still belongs to it.
        XCTAssertEqual(store.quotaNotificationReceipts.accountScope, "synthetic-account-b")

        store.setQuotaNotificationReceipts(.empty)
        XCTAssertEqual(store.quotaNotificationReceipts, .empty)
    }

    func testCodexSessionsPathPersistsAndClears() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())

        store.setCodexSessionsPath("/Users/me/.codex/sessions")
        store.setCodexSessionsBookmark(Data([1, 2, 3]))
        XCTAssertEqual(store.snapshot().codexSessionsPath, "/Users/me/.codex/sessions")
        XCTAssertEqual(store.snapshot().codexSessionsBookmark, Data([1, 2, 3]))

        store.setCodexSessionsPath(nil)
        store.setCodexSessionsBookmark(nil)
        XCTAssertNil(store.snapshot().codexSessionsPath)
        XCTAssertNil(store.snapshot().codexSessionsBookmark)
    }

    func testCodexSessionsFolderSelectionNormalizesCodexHome() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())

        store.setCodexSessionsFolder(url: URL(fileURLWithPath: "/Users/me/.codex", isDirectory: true))

        XCTAssertEqual(store.snapshot().codexSessionsPath, "/Users/me/.codex/sessions")
    }

    func testCodexSessionsFolderSelectionKeepsSessionsFolder() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())

        store.setCodexSessionsFolder(url: URL(fileURLWithPath: "/Users/me/.codex/sessions", isDirectory: true))

        XCTAssertEqual(store.snapshot().codexSessionsPath, "/Users/me/.codex/sessions")
    }

    func testStaleCodexSessionsBookmarkRequiresFolderSelectionAgain() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        store.setCodexSessionsBookmark(Data([1, 2, 3]))

        let resolved = store.codexSessionsSecurityScopedURL { _, isStale in
            isStale = true
            return URL(fileURLWithPath: "/tmp/stale-sessions", isDirectory: true)
        }

        XCTAssertNil(resolved)
    }

    func testSummarySnoozeSettingsPersistAndClear() {
        let store = CodexAppSettingsStore(defaults: makeDefaults())
        let expiresAt = Date(timeIntervalSince1970: 1_800_000_000)

        store.setSummarySnoozeFingerprint("watch|weekly|91")
        store.setSummarySnoozeExpiresAt(expiresAt)

        XCTAssertEqual(store.summarySnoozeFingerprint, "watch|weekly|91")
        XCTAssertEqual(store.summarySnoozeExpiresAt, expiresAt)

        store.setSummarySnoozeFingerprint(nil)
        store.setSummarySnoozeExpiresAt(nil)

        XCTAssertNil(store.summarySnoozeFingerprint)
        XCTAssertNil(store.summarySnoozeExpiresAt)
    }

    func testResetLocalDataClearsSettingsAndApplicationSupport() throws {
        let suiteName = "CodexAppSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: "codexex.previewModeEnabled")
        defaults.set("pace", forKey: "codexex.menuBarDisplayMode")
        let store = CodexAppSettingsStore(defaults: defaults)
        store.setQuotaNotification(.fiveHourPressure, enabled: false)
        store.setLocalUsageStopped(true)
        store.setLastAccountScope(CodexAccountScope(rawValue: "synthetic-account-a"))

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexexResetTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("history".utf8).write(to: directory.appendingPathComponent("usage-history.json"))
        var credentialDeletions = 0

        CodexAppResetter.resetLocalData(
            defaults: defaults,
            applicationSupportURL: directory,
            bundleIdentifier: nil,
            deleteCredential: { credentialDeletions += 1 }
        )

        XCTAssertEqual(credentialDeletions, 1)
        XCTAssertNil(defaults.object(forKey: "codexex.previewModeEnabled"))
        XCTAssertNil(defaults.object(forKey: "codexex.menuBarDisplayMode"))
        XCTAssertTrue(store.isQuotaNotificationEnabled(.fiveHourPressure))
        XCTAssertFalse(store.isLocalUsageStopped)
        XCTAssertNil(store.lastAccountScope)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    @MainActor
    func testResetDoesNotQuitWhenLaunchAtLoginCannotBeDisabled() {
        var didTerminate = false

        let result = CodexAppResetter.resetAndQuit(
            disableLaunchAtLogin: {
                CodexLaunchAtLoginChangeResult(isEnabled: true, errorMessage: "permission denied")
            },
            resetData: { .success },
            terminate: { didTerminate = true }
        )

        XCTAssertFalse(result.succeeded)
        XCTAssertFalse(didTerminate)
        XCTAssertTrue(result.message.contains("Launch at login is still enabled"))
        XCTAssertTrue(result.message.contains("permission denied"))
    }

    func testResetReportsApplicationSupportDeletionFailure() throws {
        let defaults = makeDefaults()
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "CodexexResetFailure-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = CodexAppResetter.resetLocalData(
            defaults: defaults,
            applicationSupportURL: directory,
            bundleIdentifier: nil,
            deleteCredential: {},
            removeItem: { _ in throw CocoaError(.fileWriteNoPermission) }
        )

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.message.contains("Application data could not be deleted"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "CodexAppSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
