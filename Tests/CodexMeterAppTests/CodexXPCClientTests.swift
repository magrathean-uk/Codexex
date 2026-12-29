import XCTest
import CodexMeterCore
@testable import CodexMeterApp

/// The client against a service that keeps its replies until the test sends them. No XPC connection is opened.
@MainActor
final class CodexXPCClientTests: XCTestCase {
    func testASilentServiceEndsTheCallAndTheNextOneOpensANewConnection() async throws {
        let transport = HeldTransport()
        let client = CodexXPCClient(answerLimit: 0.05, connect: transport.connect)

        // Neither the call nor the cancel gets an answer.
        let check = Task { try await client.fetchSnapshotResponse() }
        try await waitUntil { transport.replies.count == 1 }
        client.cancelPendingOperations()
        do {
            _ = try await check.value
            XCTFail("A call without an answer has to end")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The sign-in service did not answer. Try again.")
        }

        transport.answersAtOnce = true
        let response = try await client.fetchSnapshotResponse()
        XCTAssertEqual(response.authMode, .chatGPT)
        XCTAssertEqual(transport.connections.map(\.isInvalidated), [true, false])
    }

    func testLateAnswersAndErrorsCountOnceAndLeaveTheNewConnectionOpen() async throws {
        for answersFirst in [true, false] {
            let transport = HeldTransport()
            let client = CodexXPCClient(answerLimit: 0.05, connect: transport.connect)
            let isSilent = await fails { _ = try await client.fetchSnapshotResponse() }
            XCTAssertTrue(isSilent)
            transport.answersAtOnce = true
            _ = try await client.fetchSnapshotResponse()

            // A second resume of the same continuation would end the process.
            let late = transport.replies[0], first = transport.connections[0]
            let answer = { late(HeldTransport.reading, nil) }
            let error = { first.onError(CocoaError(.xpcConnectionInvalid)); first.onFailure() }
            for event in answersFirst ? [answer, error] : [error, answer] { event() }

            _ = try await client.fetchSnapshotResponse()
            XCTAssertEqual(transport.connections.count, 2)
            XCTAssertFalse(transport.connections[1].isInvalidated)
        }
    }

    func testAnAnswerInTimeKeepsTheConnection() async throws {
        let transport = HeldTransport()
        transport.answersAtOnce = true
        let client = CodexXPCClient(answerLimit: 0.05, connect: transport.connect)
        _ = try await client.fetchSnapshotResponse()
        try await Task.sleep(for: .milliseconds(120))
        _ = try await client.fetchSnapshotResponse()
        XCTAssertEqual(transport.connections.map(\.isInvalidated), [false])
    }

    func testTheModelRecoversFromASilentService() async throws {
        let transport = HeldTransport()
        let model = makeIsolatedModel(
            service: CodexXPCClient(answerLimit: 0.05, connect: transport.connect), provider: NoLocalUsage())
        await model.refreshNow(manual: true)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.lastError, "The sign-in service did not answer. Try again.")

        transport.answersAtOnce = true
        await model.refreshNow(manual: true)
        XCTAssertNil(model.lastError)
        XCTAssertNotNil(model.snapshot)
        XCTAssertEqual(transport.connections.count, 2)
    }

    /// The model asks the service to stop and does not wait for a call that ignores it.
    func testASilentCancelOfTheSignInEndsAtItsOwnLimit() async throws {
        let service = SilentCancelService()
        let model = makeIsolatedModel(
            service: service, provider: NoLocalUsage(),
            deviceAuthPollingConfiguration: .init(intervalSeconds: 60, timeoutSeconds: 120, requestTimeoutSeconds: 0.05))
        model.startChatGPTSignIn()
        try await waitUntil { model.authDeviceCode != nil }

        model.cancelPendingChatGPTSignIn()
        try await waitUntil { model.isCancellingPendingSignIn == false }
        XCTAssertNotNil(model.authDeviceCode, "nobody confirmed the cancel")
        XCTAssertEqual(model.lastError, "Could not cancel sign-in. The sign-in service did not answer. Try again.")

        // The late confirmation changes nothing, and the person can try again.
        await service.confirm()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNotNil(model.authDeviceCode)
        model.cancelPendingChatGPTSignIn()
        try await waitUntil { model.authDeviceCode == nil }
    }

    private func fails(_ call: () async throws -> Void) async -> Bool {
        do { try await call(); return false } catch { return true }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while condition() == false {
            guard Date() < deadline else { return XCTFail("Timed out waiting for condition") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// The client calls it on its own queue, so its records are behind a lock.
private final class HeldTransport: @unchecked Sendable {
    typealias Reply = @Sendable (Data?, String?) -> Void

    final class Connection: CodexXPCConnecting, @unchecked Sendable {
        private let transport: HeldTransport
        private let lock = NSLock()
        private var invalidated = false
        private var errorHandler: (@Sendable (any Error) -> Void)?
        let onFailure: @Sendable () -> Void

        init(transport: HeldTransport, onFailure: @escaping @Sendable () -> Void) {
            self.transport = transport
            self.onFailure = onFailure
        }

        var isInvalidated: Bool { lock.withLock { invalidated } }
        /// The error handler of the latest call.
        func onError(_ error: any Error) { lock.withLock { errorHandler }?(error) }

        func proxy(_ onError: @escaping @Sendable (any Error) -> Void) -> Any {
            lock.withLock { errorHandler = onError }
            return HeldService(transport: transport)
        }

        func invalidate() { lock.withLock { invalidated = true } }
    }

    static let reading = try! JSONEncoder().encode(CodexServiceSnapshotResponse(
        authMode: .chatGPT, snapshot: SyntheticSnapshots.snapshot(), errorMessage: nil))

    private let lock = NSLock()
    private var opened: [Connection] = []
    private var held: [Reply] = []
    private var isAnswering = false

    var connections: [Connection] { lock.withLock { opened } }
    var replies: [Reply] { lock.withLock { held } }
    var answersAtOnce: Bool {
        get { lock.withLock { isAnswering } }
        set { lock.withLock { isAnswering = newValue } }
    }

    func connect(_ onFailure: @escaping @Sendable () -> Void) -> any CodexXPCConnecting {
        let connection = Connection(transport: self, onFailure: onFailure)
        lock.withLock { opened.append(connection) }
        return connection
    }

    func receive(_ reply: @escaping Reply) {
        if answersAtOnce { return reply(Self.reading, nil) }
        lock.withLock { held.append(reply) }
    }
}

private final class HeldService: NSObject, CodexXPCServiceProtocol {
    private let transport: HeldTransport

    init(transport: HeldTransport) { self.transport = transport }

    func fetchSnapshot(reply: @escaping @Sendable (Data?, String?) -> Void) { transport.receive(reply) }
    func beginChatGPTSignIn(reply: @escaping @Sendable (Data?, String?) -> Void) { transport.receive(reply) }
    func completeChatGPTSignIn(flowID: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        transport.receive(reply)
    }
    func cancelChatGPTSignIn(flowID: String, reply: @escaping @Sendable (String?) -> Void) {}
    func signOut(reply: @escaping @Sendable (String?) -> Void) {}
    /// The acknowledgement never comes either.
    func cancelPendingOperations(reply: @escaping @Sendable () -> Void) {}
}

/// Does not confirm the first cancel until the test lets it, and ignores the cancel of its task.
private actor SilentCancelService: CodexServiceClient {
    private var held: CheckedContinuation<Void, Never>?
    private var cancels = 0

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(authMode: nil, snapshot: nil, errorMessage: nil)
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        CodexDeviceAuthStart(
            flowID: "flow", verificationURL: URL(string: "https://chatgpt.com/activate")!, userCode: "CODE-1")
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { .init(status: .pending) }

    func cancelChatGPTSignIn(flowID: String) async throws {
        cancels += 1
        if cancels == 1 { await withCheckedContinuation { held = $0 } }
    }

    func signOut() async throws {}

    func confirm() {
        held?.resume()
        held = nil
    }
}

private struct NoLocalUsage: CodexLocalUsageProviding {
    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult { .unavailable("No local activity in this test.") }
}
