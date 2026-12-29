import Foundation
import os
import XCTest
import CodexMeterCore
@testable import CodexMeterApp

/// Synthetic fixtures only. Names, paths and addresses here are invented.
enum LocalUsageFixtures {
    static let projectName = "Nebula-Ledger"
    static let modelName = "synthetic-model-9"
    static let folderA = "/synthetic/folder-a/sessions"
    static let folderB = "/synthetic/folder-b/sessions"

    static func summary(
        sessionCount: Int = 1,
        tokens totalTokens: Int = 42_000,
        coverage: CodexLocalUsageCoverage = CodexLocalUsageCoverage(
            indexedFileCount: 1, selectedFileCount: 1, discoveredFileCount: 1, bytesRead: 1)
    ) -> CodexLocalUsageSummary {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tokens = CodexLocalTokenUsage(
            inputTokens: totalTokens, cachedInputTokens: 0, outputTokens: 0,
            reasoningOutputTokens: 0, totalTokens: totalTokens)
        let period = CodexLocalUsagePeriodSummary(entryCount: sessionCount, tokens: tokens)
        let sessions = (0..<sessionCount).map { index in
            CodexLocalSessionSummary(
                id: "s\(index)", projectPath: "/synthetic/\(projectName)", latestModel: modelName,
                startedAt: now.addingTimeInterval(-300), lastActivityAt: now, entryCount: 1,
                commandCount: 1, tokens: tokens)
        }
        return CodexLocalUsageSummary(
            capturedAt: now, dataPath: "/synthetic/data", total: period,
            sessions: sessions,
            projects: sessionCount == 0 ? [] : [
                CodexLocalProjectSummary(
                    id: "/synthetic/\(projectName)", displayName: projectName,
                    path: "/synthetic/\(projectName)", latestModel: modelName, lastActivityAt: now,
                    sessionCount: sessionCount, commandCount: 1, tokens: tokens)
            ],
            modelSummaries: [CodexLocalModelSummary(model: modelName, entryCount: 1, tokens: tokens)],
            wasteSignals: [],
            configReport: CodexLocalConfigReport(severity: .ok, issues: []),
            latestProjectName: projectName, latestModel: modelName, contextWindowPercent: 10,
            sessionAutopsies: [],
            attributionConfidence: CodexLocalAttributionConfidence(level: .high, title: "High", detail: "d"),
            coverage: coverage)
    }
}

struct ScriptedService: CodexServiceClient {
    var snapshot: CodexSnapshot?
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(authMode: snapshot == nil ? nil : .chatGPT, snapshot: snapshot, errorMessage: nil)
    }
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw SyntheticFailure() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw SyntheticFailure() }
    func signOut() async throws {}
}

struct SyntheticFailure: LocalizedError {
    var errorDescription: String? { "synthetic failure" }
}

/// Finds no local activity and answers at once, for tests in which scans play no part.
struct IdleLocalUsageProvider: CodexLocalUsageProviding {
    static let result = CodexLocalUsageFetchResult.unavailable("No local activity in this test.")

    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult { Self.result }
}

/// Each scan waits until the test finishes it, so scans can complete out of order. A cancelled scan waits as well,
/// because a real one can still answer late. `XCTestCase.makeQueuedProvider()` creates it and ends what is left.
actor QueuedLocalUsageProvider: CodexLocalUsageProviding {
    private var held: [Int: CheckedContinuation<CodexLocalUsageFetchResult, Never>] = [:]
    private var isDrained = false
    private(set) var startedCount = 0
    private(set) var deletionCount = 0
    var heldCount: Int { held.count }

    func deleteLocalUsageIndex() async throws { deletionCount += 1 }

    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult {
        let index = startedCount
        startedCount += 1
        guard isDrained == false else { return IdleLocalUsageProvider.result }
        return await withCheckedContinuation { held[index] = $0 }
    }

    func finish(_ index: Int, with result: CodexLocalUsageFetchResult) {
        guard let scan = held.removeValue(forKey: index) else {
            return XCTFail("Scan \(index) is not waiting. \(startedCount) have started.")
        }
        scan.resume(returning: result)
    }

    /// Ends every scan that still waits, and any that starts later.
    func drain() {
        isDrained = true
        for scan in held.values { scan.resume(returning: IdleLocalUsageProvider.result) }
        held = [:]
    }
}

extension XCTestCase {
    /// The scans that a test holds end with the test, also when it fails or throws.
    func makeQueuedProvider() -> QueuedLocalUsageProvider {
        let provider = QueuedLocalUsageProvider()
        addTeardownBlock {
            await provider.drain()
            let left = await provider.heldCount
            XCTAssertEqual(left, 0)
        }
        return provider
    }
}

/// Accepts every notice without asking macOS or showing anything.
struct AcceptingNotificationDelivery: CodexQuotaNotificationDelivering {
    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        notifications.map { CodexQuotaNotificationDeliveryResult(notification: $0, delivered: true) }
    }
}

enum SyntheticSnapshots {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func snapshot(
        fiveHourUsed: Double? = 64, fiveHourReset: Date? = now.addingTimeInterval(3 * 3600),
        weeklyUsed: Double? = 40, weeklyReset: Date? = now.addingTimeInterval(2 * 86_400)
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: now, executablePath: "/synthetic/codex",
            account: CodexAccount(authType: "chatGPT", email: "person@synthetic.invalid", planType: "PLUS"),
            limits: [
                CodexLimit(
                    id: "codex", rawLimitName: "Synthetic Label", bucket: .codex,
                    primary: fiveHourUsed.map {
                        CodexQuotaWindow(usedPercent: $0, windowDurationMinutes: 300, resetsAt: fiveHourReset)
                    },
                    secondary: weeklyUsed.map {
                        CodexQuotaWindow(usedPercent: $0, windowDurationMinutes: 10_080, resetsAt: weeklyReset)
                    })
            ])
    }
}

/// Reads no Keychain item or preference and reaches no network. A saved key validates only when `isAccepted` is true.
@MainActor
func makeIsolatedAPIMonitor(savedKey: Bool = false, isAccepted: Bool = false) -> OpenAIMonitorModel {
    OpenAIMonitorModel(
        client: OpenAIAPIClient { request in
            guard isAccepted else { throw OpenAIAPIError.unavailable }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"data":[]}"#.utf8), response)
        },
        load: { savedKey ? OpenAIAPICredential(key: "sk-test-fixture", kind: .regular) : nil },
        persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
}

/// Something whose end is known, so that what its isolated models store can go with it.
protocol IsolatedStorageOwner {
    @MainActor func removeAfterTest(_ storage: IsolatedModelStorage)
}

extension XCTestCase: IsolatedStorageOwner {
    /// Runs after the test, also when it fails or throws.
    @MainActor
    func removeAfterTest(_ storage: IsolatedModelStorage) {
        addTeardownBlock { await storage.remove() }
    }
}

extension IsolatedStorageOwner {
    /// Settings, history, API connection and notices of its own; nothing here belongs to the person who runs the
    /// tests. Models with the same `suite` stand for launches of one installation, which share what is stored.
    @MainActor
    func makeIsolatedModel(
        service: any CodexServiceClient = ScriptedService(),
        provider: any CodexLocalUsageProviding,
        suite: String = UUID().uuidString,
        settingsStore: CodexAppSettingsStore? = nil,
        historyRepository: CodexHistoryRepository? = nil,
        notificationDelivery: any CodexQuotaNotificationDelivering = AcceptingNotificationDelivery(),
        deviceAuthPollingConfiguration: CodexDeviceAuthPollingConfiguration = .production,
        clock: CodexMenuBarClock = .live,
        apiMonitor: OpenAIMonitorModel? = nil,
        loginItemStatus: @escaping @MainActor () -> CodexLoginItemStatus = {
            CodexLoginItemStatus(isEnabled: false, requiresApproval: false)
        },
        openURL: @escaping @MainActor (URL) -> Bool = { _ in true }
    ) -> CodexMenuBarModel {
        let storage = IsolatedModelStorage(suite: suite)
        removeAfterTest(storage)
        return CodexMenuBarModel(
            service: service,
            localUsageProvider: provider,
            settingsStore: settingsStore ?? storage.makeSettingsStore(),
            historyRepository: historyRepository ?? storage.historyRepository,
            notificationDelivery: notificationDelivery,
            deviceAuthPollingConfiguration: deviceAuthPollingConfiguration,
            clock: clock,
            apiMonitor: apiMonitor ?? makeIsolatedAPIMonitor(),
            loginItemStatus: loginItemStatus,
            openURL: openURL)
    }
}

/// What the isolated models of one `suite` store: a folder for the history, and settings if a test asks for them.
@MainActor
final class IsolatedModelStorage {
    let historyRepository: CodexHistoryRepository
    private let suite: String
    private let history: CodexUsageHistoryStore
    private let files = IsolatedFileManager()
    private var defaults: UserDefaults?

    init(suite: String) {
        self.suite = suite
        history = CodexUsageHistoryStore(fileManager: files, fileURL: Self.historyURL(suite: suite))
        historyRepository = CodexHistoryRepository(store: history)
    }

    /// In a folder of its own, because the store keeps a lock and copies beside the file.
    nonisolated static func historyURL(suite: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MacSourceTests-\(suite)", isDirectory: true)
            .appendingPathComponent("history-\(suite).json")
    }

    nonisolated static func defaultsName(suite: String) -> String { "MacSourceTests.\(suite)" }

    /// `earlierSuite` gives the new settings a copy of what an earlier model saved in its own.
    func makeSettingsStore(copying earlierSuite: String? = nil) -> CodexAppSettingsStore {
        let name = Self.defaultsName(suite: suite)
        let defaults = UserDefaults(suiteName: name)!
        self.defaults = defaults
        if let earlierSuite,
           let saved = defaults.persistentDomain(forName: Self.defaultsName(suite: earlierSuite)) {
            defaults.setPersistentDomain(saved, forName: name)
        }
        return CodexAppSettingsStore(defaults: defaults)
    }

    func remove() async {
        files.refuseNewFolders()
        // The store works through one call at a time, so its answer means that no write is under way.
        _ = await history.persistenceFailure()
        try? FileManager.default.removeItem(at: Self.historyURL(suite: suite).deletingLastPathComponent())
        defaults?.removePersistentDomain(forName: Self.defaultsName(suite: suite))
    }
}

/// The history store makes sure of its folder before it opens any file. Refusing that keeps a check which ends after
/// its test from storing something again.
private final class IsolatedFileManager: FileManager, @unchecked Sendable {
    private let refuses = OSAllocatedUnfairLock(initialState: false)

    func refuseNewFolders() { refuses.withLock { $0 = true } }

    override func createDirectory(
        at url: URL, withIntermediateDirectories createIntermediates: Bool,
        attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        if refuses.withLock({ $0 }) { throw CocoaError(.fileWriteNoPermission) }
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }
}

@MainActor
final class IsolatedModelStorageTests: XCTestCase {
    func testALaterLaunchReadsWhatTheFirstOneStoredAndNothingIsLeftAfterwards() async {
        let suite = UUID().uuidString
        expectNothingLeftAfterTheTest(of: suite)
        let reading = currentReading()
        let first = makeIsolatedModel(
            service: ScriptedService(snapshot: reading), provider: IsolatedLocalUsageProvider(), suite: suite)
        first.setRefreshIntervalSeconds(900)
        await first.refreshNow(manual: true)
        XCTAssertEqual(first.usageHistory.count, 1)

        let second = makeIsolatedModel(provider: IsolatedLocalUsageProvider(), suite: suite)
        XCTAssertEqual(second.refreshIntervalSeconds, 900)
        let storage = IsolatedModelStorage(suite: suite)
        removeAfterTest(storage)
        let stored = await storage.historyRepository.load(snapshot: reading)
        XCTAssertEqual(stored.samples.map(\.id), first.usageHistory.map(\.id))
    }

    func testATestThatThrowsLeavesNothing() async throws {
        let suite = UUID().uuidString
        expectNothingLeftAfterTheTest(of: suite)
        let model = makeIsolatedModel(
            service: ScriptedService(snapshot: currentReading()), provider: IsolatedLocalUsageProvider(), suite: suite)
        await model.refreshNow(manual: true)
        XCTAssertTrue(isStored(suite))

        // Only the error below is expected. What the teardown finds still counts as a failure.
        XCTExpectFailure("The test ends early.", issueMatcher: { $0.type == .thrownError })
        throw SyntheticFailure()
    }

    func testAReadingThatArrivesAfterTheTestIsNotStored() async {
        let suite = UUID().uuidString
        let storage = IsolatedModelStorage(suite: suite)
        storage.makeSettingsStore().setRefreshIntervalSeconds(900)
        _ = await storage.historyRepository.append(snapshot: currentReading())
        XCTAssertTrue(isStored(suite))
        XCTAssertTrue(hasSavedSettings(suite))

        await storage.remove()
        let late = await storage.historyRepository.append(snapshot: currentReading())
        XCTAssertNotNil(late.failure)
        XCTAssertFalse(isStored(suite))
        XCTAssertFalse(hasSavedSettings(suite))
    }

    /// Teardown blocks run in reverse order, so this comes before the models of the test are made.
    private func expectNothingLeftAfterTheTest(of suite: String) {
        addTeardownBlock { @MainActor in
            XCTAssertFalse(self.isStored(suite))
            XCTAssertFalse(self.hasSavedSettings(suite))
        }
    }

    private func isStored(_ suite: String) -> Bool {
        FileManager.default.fileExists(
            atPath: IsolatedModelStorage.historyURL(suite: suite).deletingLastPathComponent().path)
    }

    private func hasSavedSettings(_ suite: String) -> Bool {
        let name = IsolatedModelStorage.defaultsName(suite: suite)
        return UserDefaults.standard.persistentDomain(forName: name)?.isEmpty == false
    }

    /// Of today, because the history drops readings that are far from the real date.
    private func currentReading() -> CodexSnapshot {
        let base = SyntheticSnapshots.snapshot()
        return CodexSnapshot(
            capturedAt: Date(), executablePath: base.executablePath, account: base.account, limits: base.limits)
    }
}

@MainActor
final class LocalIndexDeletionAtResetTests: XCTestCase {
    func testAResetThatDeletesTheIndexDropsTheEarlierFailure() async throws {
        let model = makeIsolatedModel(provider: DeletableOnSecondTryProvider())
        func saysNotDeleted() -> Bool { model.localUsageSettingsDetail.contains("could not be deleted") }
        model.stopReadingLocalSessions()
        for _ in 0..<200 where saysNotDeleted() == false { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(saysNotDeleted(), model.localUsageSettingsDetail)

        // The reset deletes the index and then does not finish, so the app keeps running.
        model.beginAppReset()
        let failure = await model.clearHelperStateForAppReset(clearWebsiteData: {})
        XCTAssertNil(failure)
        model.cancelAppReset()

        XCTAssertTrue(model.isLocalUsageStopped)
        XCTAssertFalse(saysNotDeleted(), model.localUsageSettingsDetail)
    }
}

private actor DeletableOnSecondTryProvider: CodexLocalUsageProviding {
    private var deletions = 0

    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult { .unavailable("Synthetic.") }

    func deleteLocalUsageIndex() async throws {
        deletions += 1
        if deletions == 1 { throw CocoaError(.fileWriteNoPermission) }
    }
}

private struct IsolatedLocalUsageProvider: CodexLocalUsageProviding {
    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult { .unavailable("Synthetic.") }
}
