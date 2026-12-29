import Foundation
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

/// Settings, history, API connection and notices of its own; nothing here belongs to the person who runs the tests.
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
    let defaults = UserDefaults(suiteName: "MacSourceTests.\(suite)")!
    defaults.removePersistentDomain(forName: "MacSourceTests.\(suite)")
    let history = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(suite).json")
    return CodexMenuBarModel(
        service: service,
        localUsageProvider: provider,
        settingsStore: settingsStore ?? CodexAppSettingsStore(defaults: defaults),
        historyRepository: historyRepository ?? CodexHistoryRepository(store: CodexUsageHistoryStore(fileURL: history)),
        notificationDelivery: notificationDelivery,
        deviceAuthPollingConfiguration: deviceAuthPollingConfiguration,
        clock: clock,
        apiMonitor: apiMonitor ?? makeIsolatedAPIMonitor(),
        loginItemStatus: loginItemStatus,
        openURL: openURL)
}
