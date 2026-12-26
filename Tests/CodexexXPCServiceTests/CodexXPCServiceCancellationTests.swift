import Foundation
import XCTest
import CodexMeterCore

@MainActor
final class CodexXPCServiceCancellationTests: XCTestCase {
    private let flowID = "abcdefghijklmnopqrstuvwxyzABCDEFGH123456789"

    func testCancelPassesTheFlowToTheSession() async {
        let session = FakeAccountSession()
        let service = CodexXPCService(session: session)
        let cancelled = expectation(description: "flow cancelled")

        service.cancelChatGPTSignIn(flowID: flowID) { error in
            XCTAssertNil(error)
            cancelled.fulfill()
        }

        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertEqual(session.calls, ["cancel \(flowID)"])
    }

    func testAnInvalidFlowIDNeverReachesTheSession() async {
        let session = FakeAccountSession()
        let service = CodexXPCService(session: session)
        for invalid in ["", "short", " \(flowID)", "\(flowID)/.."] {
            let pollError = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                service.completeChatGPTSignIn(flowID: invalid) { _, error in continuation.resume(returning: error) }
            }
            let cancelError = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                service.cancelChatGPTSignIn(flowID: invalid) { error in continuation.resume(returning: error) }
            }
            XCTAssertEqual(pollError, "Sign-in code expired. Start again.", invalid)
            XCTAssertEqual(cancelError, "Sign-in code expired. Start again.", invalid)
        }
        XCTAssertEqual(session.calls, [])
    }

    func testErrorsAreRedacted() async {
        let session = FakeAccountSession(signOut: {
            throw NSError(
                domain: "test", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed for person@example.invalid"]
            )
        })
        let service = CodexXPCService(session: session)

        let message = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            service.signOut { error in continuation.resume(returning: error) }
        }

        XCTAssertEqual(message, "Failed for <email>")
    }

    func testCancelInterruptsTheRunningCallDrainsBeforeTheNextAndKeepsTheServiceUsable() async {
        let events = LockedEvents()
        let started = expectation(description: "first check started")
        let session = FakeAccountSession(fetch: { number in
            if number == 1 {
                started.fulfill()
                try await Task.sleep(for: .seconds(10))
            }
            return FakeAccountSession.response
        })
        let service = CodexXPCService(session: session)
        let firstReply = expectation(description: "blocked check interrupted")
        let cancelDrained = expectation(description: "cancel drain barrier")
        let secondReply = expectation(description: "next check succeeds")

        service.fetchSnapshot { data, error in
            XCTAssertNil(data)
            XCTAssertNotNil(error)
            events.append("first reply")
            firstReply.fulfill()
        }
        await fulfillment(of: [started], timeout: 2)
        service.cancelPendingOperations {
            events.append("cancel drained")
            cancelDrained.fulfill()
        }
        service.fetchSnapshot { data, error in
            XCTAssertNil(error)
            let response = data.flatMap { try? JSONDecoder().decode(CodexServiceSnapshotResponse.self, from: $0) }
            XCTAssertEqual(response, FakeAccountSession.response)
            events.append("second reply")
            secondReply.fulfill()
        }

        await fulfillment(of: [firstReply, cancelDrained, secondReply], timeout: 3)

        XCTAssertEqual(events.values, ["first reply", "cancel drained", "second reply"])
        XCTAssertEqual(session.calls, ["fetch", "fetch"])
    }

    func testRapidSecondCancelInterruptsTheNewCallAndKeepsTheFollowingOneUsable() async {
        let events = LockedEvents()
        let firstStarted = expectation(description: "first check started")
        let secondStarted = expectation(description: "second check started")
        let session = FakeAccountSession(fetch: { number in
            if number < 3 {
                (number == 1 ? firstStarted : secondStarted).fulfill()
                try await Task.sleep(for: .seconds(10))
            }
            return FakeAccountSession.response
        })
        let service = CodexXPCService(session: session)
        let firstReply = expectation(description: "first check interrupted")
        let firstDrain = expectation(description: "first cancel drained")

        service.fetchSnapshot { _, error in
            XCTAssertNotNil(error)
            events.append("first reply")
            firstReply.fulfill()
        }
        await fulfillment(of: [firstStarted], timeout: 2)
        service.cancelPendingOperations {
            events.append("first drain")
            firstDrain.fulfill()
        }
        await fulfillment(of: [firstReply, firstDrain], timeout: 3)

        let secondReply = expectation(description: "second check interrupted")
        let secondDrain = expectation(description: "second cancel drained")
        let thirdReply = expectation(description: "third check succeeds")
        service.fetchSnapshot { _, error in
            XCTAssertNotNil(error)
            events.append("second reply")
            secondReply.fulfill()
        }
        await fulfillment(of: [secondStarted], timeout: 2)
        service.cancelPendingOperations {
            events.append("second drain")
            secondDrain.fulfill()
        }
        service.fetchSnapshot { data, error in
            XCTAssertNil(error)
            XCTAssertNotNil(data)
            events.append("third reply")
            thirdReply.fulfill()
        }

        await fulfillment(of: [secondReply, secondDrain, thirdReply], timeout: 3)

        XCTAssertEqual(
            events.values,
            ["first reply", "first drain", "second reply", "second drain", "third reply"]
        )
    }

    func testCancelWaitsForWorkThatMustFinishAndLeavesQueuedCallsToRun() async {
        let events = LockedEvents()
        let started = expectation(description: "check started")
        let session = FakeAccountSession(fetch: { _ in
            started.fulfill()
            // Stands for a token renewal, which a cancel does not stop.
            await Task.detached {
                try? await Task.sleep(for: .milliseconds(300))
                events.append("saved")
            }.value
            try Task.checkCancellation()
            return FakeAccountSession.response
        })
        let service = CodexXPCService(session: session)
        let fetched = expectation(description: "check answered")
        let signedOut = expectation(description: "queued sign-out ran")
        let drained = expectation(description: "cancel drained")

        service.fetchSnapshot { _, error in
            XCTAssertNotNil(error)
            events.append("check reply")
            fetched.fulfill()
        }
        service.signOut { error in
            XCTAssertNil(error)
            events.append("sign-out reply")
            signedOut.fulfill()
        }
        await fulfillment(of: [started], timeout: 2)
        service.cancelPendingOperations {
            events.append("drained")
            drained.fulfill()
        }

        await fulfillment(of: [fetched, signedOut, drained], timeout: 3)

        XCTAssertEqual(events.values, ["saved", "check reply", "sign-out reply", "drained"])
    }

    func testCancelSignsOutWhenTheSameFlowHadAlreadySignedIn() async throws {
        let suiteName = "CodexXPCServiceTests.\(UUID().uuidString)"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignInURLProtocolStub.self]
        let urlSession = URLSession(configuration: configuration)
        defer {
            urlSession.invalidateAndCancel()
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        let backend = MemoryKeychain()
        let service = CodexXPCService(session: CodexMacAccountSession(
            session: urlSession, backend: backend, earlierSignIn: nil,
            coordinator: CodexCredentialCoordinator(), suiteName: suiteName
        ))

        let startData = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            service.beginChatGPTSignIn { data, _ in continuation.resume(returning: data) }
        }
        let start = try JSONDecoder().decode(CodexDeviceAuthStart.self, from: XCTUnwrap(startData))
        let polled = expectation(description: "poll answered")
        let cancelled = expectation(description: "flow cancelled")
        service.completeChatGPTSignIn(flowID: start.flowID) { data, error in
            XCTAssertNil(error)
            let result = data.flatMap { try? JSONDecoder().decode(CodexDeviceAuthPollResult.self, from: $0) }
            XCTAssertEqual(result?.status, .signedIn)
            polled.fulfill()
        }
        service.cancelChatGPTSignIn(flowID: start.flowID) { error in
            XCTAssertNil(error)
            cancelled.fulfill()
        }

        await fulfillment(of: [polled, cancelled], timeout: 3)
        XCTAssertEqual(backend.count, 0)
    }
}

private final class FakeAccountSession: CodexAccountSession, @unchecked Sendable {
    static let response = CodexServiceSnapshotResponse(
        authMode: .chatGPT,
        snapshot: nil,
        errorMessage: "test response"
    )

    private let lock = NSLock()
    private var recorded: [String] = []
    private var fetchCount = 0
    private let fetch: @Sendable (Int) async throws -> CodexServiceSnapshotResponse
    private let signOutHandler: @Sendable () async throws -> Void

    init(
        fetch: @escaping @Sendable (Int) async throws -> CodexServiceSnapshotResponse = { _ in FakeAccountSession.response },
        signOut: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.fetch = fetch
        signOutHandler = signOut
    }

    var calls: [String] {
        lock.withLock { recorded }
    }

    func fetchSnapshot() async throws -> CodexServiceSnapshotResponse {
        let number = lock.withLock {
            recorded.append("fetch")
            fetchCount += 1
            return fetchCount
        }
        return try await fetch(number)
    }

    func beginSignIn() async throws -> CodexDeviceAuthStart {
        record("begin")
        throw CancellationError()
    }

    func pollSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        record("poll \(flowID)")
        return CodexDeviceAuthPollResult(status: .pending)
    }

    func cancelSignIn(flowID: String) async throws {
        record("cancel \(flowID)")
    }

    func signOut() async throws {
        record("sign out")
        try await signOutHandler()
    }

    private func record(_ call: String) {
        lock.withLock { recorded.append(call) }
    }
}

private final class MemoryKeychain: CodexSecureDataStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    var count: Int {
        lock.withLock { values.count }
    }

    func load(service: String, account: String) throws -> Data? {
        lock.withLock { values["\(service)|\(account)"] }
    }

    func save(_ data: Data, service: String, account: String, accessibility: CodexSecureAccessibility) throws {
        lock.withLock { values["\(service)|\(account)"] = data }
    }

    func remove(service: String, account: String) throws {
        lock.withLock { _ = values.removeValue(forKey: "\(service)|\(account)") }
    }
}

/// Answers a sign-in of an invented account.
private final class SignInURLProtocolStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body: String
        switch request.url?.path {
        case "/api/accounts/deviceauth/usercode":
            body = #"{"device_auth_id":"device-auth","user_code":"ABCD-1234","interval":"5"}"#
        case "/api/accounts/deviceauth/token":
            body = #"{"authorization_code":"approved-code","code_verifier":"approved-verifier"}"#
        default:
            body = #"{"id_token":"header.payload.signature","access_token":"access","refresh_token":"refresh"}"#
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ value: String) {
        lock.withLock { storage.append(value) }
    }

    var values: [String] {
        lock.withLock { storage }
    }
}
