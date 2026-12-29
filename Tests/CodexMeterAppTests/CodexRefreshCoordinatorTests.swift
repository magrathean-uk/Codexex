import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

@MainActor
final class CodexRefreshCoordinatorTests: XCTestCase {
    func testInvalidationCancelsOldTokens() {
        let coordinator = CodexRefreshCoordinator()
        let token = coordinator.token()

        XCTAssertTrue(coordinator.isCurrent(token))

        coordinator.invalidate()

        XCTAssertFalse(coordinator.isCurrent(token))
        XCTAssertTrue(coordinator.isCurrent(coordinator.token()))
    }

    func testInvalidateCanCancelHelperWork() {
        let coordinator = CodexRefreshCoordinator()
        var cancelCount = 0

        coordinator.invalidate {
            cancelCount += 1
        }

        XCTAssertEqual(cancelCount, 1)
    }

    func testRefreshScheduleReactsImmediatelyAndHasNoDisabledWake() async throws {
        let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))
        let service = CountingSnapshotService(snapshot: schedulerSnapshot(at: driver.currentDate))
        let (model, defaults) = schedulerModel(
            service: service,
            driver: driver,
            autoRefreshEnabled: true,
            interval: 3_600
        )
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }

        await model.start()
        try await waitUntil { driver.recordedDurations.contains(3_600) }

        let callsBeforeChange = driver.recordedDurations.count
        model.setRefreshIntervalSeconds(300)
        try await waitUntil { driver.recordedDurations.dropFirst(callsBeforeChange).contains(300) }
        XCTAssertEqual(model.refreshIntervalSeconds, 300)

        model.setAutoRefreshEnabled(false)
        try await waitUntil { driver.activeWaiterDurations.contains(300) == false }
        let callsWhileDisabled = driver.recordedDurations.count
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(driver.recordedDurations.count, callsWhileDisabled)

        model.setAutoRefreshEnabled(true)
        try await waitUntil { driver.activeWaiterDurations.contains(300) }
        driver.advance(by: 300)
        try await waitUntil { await service.fetchCount == 2 }
    }

    func testStaleDeadlineUpdatesWithoutRefreshLoop() async throws {
        let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))
        let service = CountingSnapshotService(snapshot: schedulerSnapshot(at: driver.currentDate))
        let (model, defaults) = schedulerModel(
            service: service,
            driver: driver,
            autoRefreshEnabled: false,
            interval: 300
        )
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }

        await model.start()
        XCTAssertFalse(model.isDataStale)
        try await waitUntil { driver.recordedDurations.contains(900) }

        driver.advance(by: 900)
        try await waitUntil { model.staleDeadlineReached }
        XCTAssertTrue(model.isDataStale)
    }

    func testPassedResetMarksTheReadingOutOfDate() async throws {
        for windowMinutes in [300, 10_080, 43_200] {
            let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))
            let window = CodexQuotaWindow(
                usedPercent: 40, windowDurationMinutes: windowMinutes,
                resetsAt: driver.currentDate.addingTimeInterval(120))
            let service = CountingSnapshotService(snapshot: schedulerSnapshot(at: driver.currentDate, window: window))
            let (model, defaults) = schedulerModel(
                service: service, driver: driver, autoRefreshEnabled: false, interval: 300)
            defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }

            await model.start()
            XCTAssertFalse(model.isDataStale)
            try await waitUntil { driver.recordedDurations.contains(120) }

            driver.advance(by: 120)
            try await waitUntil { model.staleDeadlineReached }
            XCTAssertTrue(model.isDataStale)
            // Later deadlines are still watched, because each reset changes what the forecast can say.
            try await waitUntil { driver.recordedDurations.contains(780) }
        }
    }

    func testOutOfDateReadingStaysMarkedDuringARefresh() async throws {
        let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))
        let service = CountingSnapshotService(
            snapshot: schedulerSnapshot(at: driver.currentDate), holdsSecondFetch: true)
        let (model, defaults) = schedulerModel(
            service: service, driver: driver, autoRefreshEnabled: false, interval: 300)
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }
        await model.start()
        driver.advance(by: 900)

        let refresh = Task { await model.refreshNow(manual: true) }
        try await waitUntil { await service.fetchCount == 2 }
        XCTAssertTrue(model.isRefreshing)
        XCTAssertTrue(model.isDataStale)

        await service.releaseHeldFetch()
        await refresh.value
    }

    func testUnreachableServiceIsTriedAgainBeforeTheNextInterval() async throws {
        let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))
        let service = CountingSnapshotService(snapshot: nil)
        let (model, defaults) = schedulerModel(
            service: service, driver: driver, autoRefreshEnabled: true, interval: 3_600)
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }

        await model.start()
        try await waitUntil { driver.activeWaiterDurations.contains(52) }
        driver.advance(by: 52)
        try await waitUntil { await service.fetchCount == 2 }
    }

    func testRateLimitedServiceIsNotAskedAtTheNextTurn() async throws {
        let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))
        let service = CountingSnapshotService(snapshot: nil, failureCode: .rateLimited)
        let (model, defaults) = schedulerModel(
            service: service, driver: driver, autoRefreshEnabled: true, interval: 300)
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }

        await model.start()
        try await waitUntil { driver.activeWaiterDurations == [300] }
        driver.advance(by: 300)
        try await waitUntil { driver.recordedDurations == [300, 300] }
        let callsAtTheNextTurn = await service.fetchCount
        XCTAssertEqual(callsAtTheNextTurn, 1)

        driver.advance(by: 300)
        try await waitUntil { await service.fetchCount == 2 }
    }

    func testARequestedWaitHoldsTheLoopBackButNotThePerson() async throws {
        let start = Date(timeIntervalSince1970: 1_900_000_000)
        let driver = TestMenuBarClockDriver(now: start)
        let service = CountingSnapshotService(
            snapshot: nil, failureCode: .serverUnavailable, retryAfter: start.addingTimeInterval(750))
        let (model, defaults) = schedulerModel(
            service: service, driver: driver, autoRefreshEnabled: true, interval: 300)
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }

        await model.start()
        for turn in 1...2 {
            try await waitUntil { driver.recordedDurations == Array(repeating: 300, count: turn) }
            driver.advance(by: 300)
        }
        try await waitUntil { driver.activeWaiterDurations == [150] }
        let automaticChecks = await service.fetchCount
        XCTAssertEqual(automaticChecks, 1)

        await model.refreshNow(manual: true)
        let withTheManualOne = await service.fetchCount
        XCTAssertEqual(withTheManualOne, 2)
        try await waitUntil { driver.activeWaiterDurations == [150] }
        driver.advance(by: 150)
        try await waitUntil { await service.fetchCount == 3 }
    }

    func testLeavingSampleDataDuringASlowCheckStartsANewOne() async throws {
        let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))
        let service = CountingSnapshotService(
            snapshot: schedulerSnapshot(at: driver.currentDate), holdsSecondFetch: true)
        let (model, defaults) = schedulerModel(
            service: service, driver: driver, autoRefreshEnabled: false, interval: 300)
        defer { defaults.removePersistentDomain(forName: defaultsSuiteName(defaults)) }
        await model.start()
        let slow = Task { await model.refreshNow(manual: true) }
        try await waitUntil { await service.fetchCount == 2 }

        model.enablePreviewMode()
        model.disablePreviewMode()
        try await waitUntil { model.isSignedIn && model.isRefreshing == false }
        let fetchCount = await service.fetchCount
        XCTAssertEqual(fetchCount, 3)
        XCTAssertNotNil(model.snapshot)

        await service.releaseHeldFetch()
        await slow.value
        XCTAssertFalse(model.isRefreshing)
    }

    private func schedulerModel(
        service: CountingSnapshotService,
        driver: TestMenuBarClockDriver,
        autoRefreshEnabled: Bool,
        interval: Int
    ) -> (CodexMenuBarModel, UserDefaults) {
        let suite = "CodexRefreshScheduler.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(suite, forKey: "test-suite-name")
        let settings = CodexAppSettingsStore(defaults: defaults)
        settings.setAutoRefreshEnabled(autoRefreshEnabled)
        settings.setRefreshIntervalSeconds(interval)
        let model = makeIsolatedModel(
            service: service, provider: SchedulerLocalUsageProvider(), settingsStore: settings, clock: driver.clock)
        return (model, defaults)
    }

    private func defaultsSuiteName(_ defaults: UserDefaults) -> String {
        defaults.string(forKey: "test-suite-name")!
    }

    private func schedulerSnapshot(at date: Date, window: CodexQuotaWindow? = nil) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: date,
            executablePath: "/tmp/helper",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: "PRO"),
            limits: window.map {
                [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex, primary: $0, secondary: nil)]
            } ?? []
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 1,
        condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for scheduler state")
    }
}

/// The clock of the tests above: it may only wake what a real clock would wake.
final class TestMenuBarClockDriverTests: XCTestCase {
    private let driver = TestMenuBarClockDriver(now: Date(timeIntervalSince1970: 1_900_000_000))

    func testAnAdvanceWakesOnlyTheWaitsThatAreDue() async throws {
        let short = sleeper(300)
        let long = sleeper(900)
        try await waitForWaiters([300, 900])

        driver.advance(by: 299)
        XCTAssertEqual(driver.activeWaiterDurations.sorted(), [300, 900])
        driver.advance(by: 1)
        XCTAssertEqual(driver.activeWaiterDurations, [900])
        try await short.value

        // A wait counts from its own start, not from that of the clock.
        let later = sleeper(300)
        try await waitForWaiters([300, 900])
        driver.advance(by: 299)
        XCTAssertEqual(driver.activeWaiterDurations.sorted(), [300, 900])
        driver.advance(by: 301)
        XCTAssertEqual(driver.activeWaiterDurations, [])
        try await later.value
        try await long.value
    }

    func testACancelledWaitEndsAloneAndIsNotWokenAgain() async throws {
        let cancelled = sleeper(300)
        let kept = sleeper(900)
        try await waitForWaiters([300, 900])

        cancelled.cancel()
        await assertCancelled(cancelled)
        XCTAssertEqual(driver.activeWaiterDurations, [900])

        driver.advance(by: 900)
        XCTAssertEqual(driver.activeWaiterDurations, [])
        try await kept.value
    }

    func testAWaitWithoutLengthEndsAtOnceUnlessItIsCancelled() async throws {
        let clock = driver.clock
        try await clock.sleep(0)
        try await clock.sleep(-1)
        XCTAssertEqual(driver.recordedDurations, [0, -1])
        XCTAssertEqual(driver.activeWaiterDurations, [])

        for seconds in [0, 300] as [TimeInterval] {
            await assertCancelled(Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await clock.sleep(seconds)
            })
        }
        XCTAssertEqual(driver.activeWaiterDurations, [])
    }

    private func sleeper(_ seconds: TimeInterval) -> Task<Void, Error> {
        let clock = driver.clock
        return Task { try await clock.sleep(seconds) }
    }

    private func waitForWaiters(_ durations: [TimeInterval]) async throws {
        let deadline = Date().addingTimeInterval(5)
        while driver.activeWaiterDurations.sorted() != durations {
            guard Date() < deadline else { return XCTFail("Waiting: \(driver.activeWaiterDurations)") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func assertCancelled(_ task: Task<Void, Error>) async {
        do {
            try await task.value
            XCTFail("The wait ended as if its time had come.")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }
}

private struct SchedulerLocalUsageProvider: CodexLocalUsageProviding {
    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult {
        .unavailable("Unavailable in scheduler test.")
    }
}

private actor CountingSnapshotService: CodexServiceClient {
    /// Without a snapshot the service answers that it is unavailable.
    let snapshot: CodexSnapshot?
    private let failureCode: CodexServiceErrorCode?
    private let retryAfter: Date?
    private let holdsSecondFetch: Bool
    private var heldFetch: CheckedContinuation<Void, Never>?
    private(set) var fetchCount = 0

    init(
        snapshot: CodexSnapshot?, failureCode: CodexServiceErrorCode? = nil, retryAfter: Date? = nil,
        holdsSecondFetch: Bool = false
    ) {
        self.snapshot = snapshot
        self.retryAfter = retryAfter
        self.failureCode = failureCode
        self.holdsSecondFetch = holdsSecondFetch
    }

    func releaseHeldFetch() {
        heldFetch?.resume()
        heldFetch = nil
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        fetchCount += 1
        if holdsSecondFetch, fetchCount == 2 {
            await withCheckedContinuation { heldFetch = $0 }
        }
        return CodexServiceSnapshotResponse(
            authMode: .chatGPT, snapshot: snapshot,
            errorMessage: snapshot == nil ? "server unavailable 503" : nil, errorCode: failureCode,
            retryAfter: retryAfter)
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw SchedulerUnusedError() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw SchedulerUnusedError() }
    func signOut() async throws { throw SchedulerUnusedError() }
}

private struct SchedulerUnusedError: Error {}

/// A clock that moves only by `advance(by:)`, which wakes the waits that are due then and no others.
private final class TestMenuBarClockDriver: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let seconds: TimeInterval
        let dueAt: Date
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var date: Date
    private var waiters: [Waiter] = []
    private var durations: [TimeInterval] = []

    init(now: Date) {
        date = now
    }

    var clock: CodexMenuBarClock {
        CodexMenuBarClock(
            now: { [weak self] in self?.currentDate ?? .distantPast },
            sleep: { [weak self] seconds in
                guard let self else { throw CancellationError() }
                try await self.sleep(seconds: seconds)
            }
        )
    }

    var currentDate: Date {
        lock.withLock { date }
    }

    var recordedDurations: [TimeInterval] {
        lock.withLock { durations }
    }

    var activeWaiterDurations: [TimeInterval] {
        lock.withLock { waiters.map(\.seconds) }
    }

    func advance(by seconds: TimeInterval) {
        let continuations: [CheckedContinuation<Void, Error>] = lock.withLock {
            date = date.addingTimeInterval(seconds)
            let due = waiters.filter { $0.dueAt <= date }.sorted { $0.dueAt < $1.dueAt }
            waiters.removeAll { $0.dueAt <= date }
            return due.map(\.continuation)
        }
        continuations.forEach { $0.resume(returning: ()) }
    }

    private func sleep(seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ended = lock.withLock { () -> Result<Void, Error>? in
                    durations.append(seconds)
                    guard Task.isCancelled == false else { return .failure(CancellationError()) }
                    guard seconds > 0 else { return .success(()) }
                    waiters.append(Waiter(
                        id: id, seconds: seconds, dueAt: date.addingTimeInterval(seconds), continuation: continuation))
                    return nil
                }
                if let ended {
                    continuation.resume(with: ended)
                }
            }
        } onCancel: {
            self.cancel(id: id)
        }
    }

    private func cancel(id: UUID) {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
            return waiters.remove(at: index).continuation
        }
        continuation?.resume(throwing: CancellationError())
    }
}
