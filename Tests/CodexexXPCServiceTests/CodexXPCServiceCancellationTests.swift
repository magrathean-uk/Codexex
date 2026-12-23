import Foundation
import XCTest
import CodexMeterCore

@MainActor
final class CodexXPCServiceCancellationTests: XCTestCase {
    func testDefaultHelperLookupLaunchesFromAPathWithSpacesAndReservedCharacters() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(
            "Codex helper #50% \(UUID().uuidString)", isDirectory: true
        )
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }

        let helperURL = directory.appendingPathComponent("codexex-helper")
        // Keep the system-signed binary at its original location.
        try Data("#!/bin/sh\nexec /bin/cat\n".utf8).write(to: helperURL)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
        let missingURL = directory.appendingPathComponent("missing-helper")
        let process = CodexHelperProcess(helperCandidateURLsProvider: { [missingURL, helperURL] })
        defer { process.reset() }

        XCTAssertEqual(try process.send("helper lookup succeeded"), "helper lookup succeeded")
    }

    func testHelperDoesNotInheritVariablesOfTheCodexLibrary() throws {
        let name = "CODEX_REFRESH_TOKEN_URL_OVERRIDE"
        setenv(name, "https://example.invalid/token", 1)
        defer { unsetenv(name) }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let helperURL = directory.appending(path: "codexex-helper")
        try Data("#!/bin/sh\nread line\necho \"${\(name):-absent} ${HOME:+home}\"\n".utf8).write(to: helperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)

        let process = CodexHelperProcess(helperURLProvider: { helperURL })

        XCTAssertEqual(try process.send("{}"), "absent home")
    }

    func testPersistedDeviceAuthCancellationUsesTypedHelperRequest() async {
        let helper = CancelRecordingHelperSession()
        let service = CodexXPCService(helper: helper)
        let cancelled = expectation(description: "persisted flow cancelled")
        let flowID = "abcdefghijklmnopqrstuvwxyzABCDEFGH123456789"

        service.cancelChatGPTSignIn(flowID: flowID) { error in
            XCTAssertNil(error)
            cancelled.fulfill()
        }

        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertEqual(helper.request?.method, .cancelDeviceAuth)
        XCTAssertEqual(helper.request?.flowID, flowID)
    }

    func testHelperKeepsProxySettingsButNoAddedCertificateAuthority() {
        let kept = CodexHelperProcess.helperEnvironment(from: [
            "HTTPS_PROXY": "http://proxy.example.invalid:8080", "no_proxy": "localhost",
            "SSL_CERT_FILE": "/example/ca.pem", "CODEX_CA_CERTIFICATE": "/example/ca.pem"
        ])

        XCTAssertEqual(Set(kept.keys), ["HTTPS_PROXY", "no_proxy"])
    }

    func testCancelSignsOutWhenTheSameFlowHadAlreadySignedIn() async {
        let helper = SignedInHelperSession()
        let service = CodexXPCService(helper: helper)
        let flowID = "abcdefghijklmnopqrstuvwxyzABCDEFGH123456789"
        let polled = expectation(description: "poll answered")
        let cancelled = expectation(description: "flow cancelled")

        service.completeChatGPTSignIn(flowID: flowID) { _, error in
            XCTAssertNil(error)
            polled.fulfill()
        }
        service.cancelChatGPTSignIn(flowID: flowID) { error in
            XCTAssertNil(error)
            cancelled.fulfill()
        }

        await fulfillment(of: [polled, cancelled], timeout: 2)
        XCTAssertEqual(helper.methods, [.pollDeviceAuth, .signOut])
    }

    func testCancelSignsOutWhenAnUnansweredPollHadFinishedTheSignIn() async {
        let helper = UnansweredPollHelperSession(laterPoll: .init(type: .signedIn))

        let cancelError = await cancelAfterAnUnansweredPoll(helper)

        XCTAssertNil(cancelError)
        XCTAssertEqual(helper.methods, [.pollDeviceAuth, .pollDeviceAuth, .signOut])
    }

    func testCancelKeepsAnEarlierSignInWhenTheCodeExpiredAfterAnUnansweredPoll() async {
        let helper = UnansweredPollHelperSession(
            laterPoll: .init(type: .error, message: "Sign-in code expired. Start again.")
        )

        let cancelError = await cancelAfterAnUnansweredPoll(helper)

        XCTAssertNil(cancelError)
        XCTAssertEqual(helper.methods, [.pollDeviceAuth, .pollDeviceAuth, .cancelDeviceAuth])
    }

    func testCancelKeepsAnEarlierSignInWhenAnUnansweredPollLeftTheFlowPending() async {
        let helper = UnansweredPollHelperSession(laterPoll: .init(type: .deviceAuthPending))

        let cancelError = await cancelAfterAnUnansweredPoll(helper)

        XCTAssertNil(cancelError)
        XCTAssertEqual(helper.methods, [.pollDeviceAuth, .pollDeviceAuth, .cancelDeviceAuth])
    }

    func testCancelFailsWhileTheOutcomeOfAPollStaysUnknown() async {
        let helper = UnansweredPollHelperSession(laterPoll: nil)

        let cancelError = await cancelAfterAnUnansweredPoll(helper)

        XCTAssertNotNil(cancelError)
        XCTAssertEqual(helper.methods, [.pollDeviceAuth, .pollDeviceAuth])
    }

    /// Returns the error of a cancel that follows a poll without an answer.
    private func cancelAfterAnUnansweredPoll(_ helper: UnansweredPollHelperSession) async -> String? {
        let service = CodexXPCService(helper: helper)
        let flowID = "abcdefghijklmnopqrstuvwxyzABCDEFGH123456789"
        let pollError = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            service.completeChatGPTSignIn(flowID: flowID) { _, error in continuation.resume(returning: error) }
        }
        XCTAssertNotNil(pollError)
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            service.cancelChatGPTSignIn(flowID: flowID) { error in continuation.resume(returning: error) }
        }
    }

    func testCancelInterruptsBlockedSendDrainsBeforeNextSendAndKeepsSessionReusable() async throws {
        let helper = BlockingHelperSession()
        let service = CodexXPCService(helper: helper)
        let events = LockedEvents()
        let firstReply = expectation(description: "blocked send interrupted")
        let cancelDrained = expectation(description: "cancel drain barrier")
        let secondReply = expectation(description: "next send succeeds")

        service.fetchSnapshot { data, error in
            XCTAssertNil(data)
            XCTAssertNotNil(error)
            events.append("first reply")
            firstReply.fulfill()
        }
        XCTAssertTrue(helper.waitUntilFirstSendStarts(timeout: 1))

        service.cancelPendingOperations {
            events.append("cancel drained")
            cancelDrained.fulfill()
        }
        service.fetchSnapshot { data, error in
            XCTAssertNil(error)
            do {
                let data = try XCTUnwrap(data)
                let response = try JSONDecoder().decode(CodexServiceSnapshotResponse.self, from: data)
                XCTAssertEqual(response, BlockingHelperSession.successfulResponse)
            } catch {
                XCTFail("Could not decode next response: \(error)")
            }
            events.append("second reply")
            secondReply.fulfill()
        }

        await fulfillment(of: [firstReply, cancelDrained, secondReply], timeout: 3)

        XCTAssertEqual(events.values, ["first reply", "cancel drained", "second reply"])
        XCTAssertEqual(helper.counts.send, 2)
        XCTAssertEqual(helper.counts.reset, 1)
    }

    func testRapidSecondCancelInterruptsNewSendAndKeepsFollowingSendReusable() async throws {
        let helper = BlockingHelperSession(blockedSendCount: 2)
        let service = CodexXPCService(helper: helper)
        let events = LockedEvents()
        let firstReply = expectation(description: "first send interrupted")
        let firstDrain = expectation(description: "first cancel drained")

        service.fetchSnapshot { _, error in
            XCTAssertNotNil(error)
            events.append("first reply")
            firstReply.fulfill()
        }
        XCTAssertTrue(helper.waitUntilSendStarts(1, timeout: 1))
        service.cancelPendingOperations {
            events.append("first drain")
            firstDrain.fulfill()
        }
        await fulfillment(of: [firstReply, firstDrain], timeout: 3)

        let secondReply = expectation(description: "second send interrupted")
        let secondDrain = expectation(description: "second cancel drained")
        let thirdReply = expectation(description: "third send succeeds")
        service.fetchSnapshot { _, error in
            XCTAssertNotNil(error)
            events.append("second reply")
            secondReply.fulfill()
        }
        XCTAssertTrue(helper.waitUntilSendStarts(2, timeout: 1))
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
        XCTAssertEqual(helper.counts.send, 3)
        XCTAssertEqual(helper.counts.reset, 2)
    }

    func testResetDuringLaunchCancelsUnpublishedProcessAndNextSendSucceeds() async throws {
        let launchGate = FirstLaunchGate()
        let process = CodexHelperProcess(
            helperURLProvider: { URL(fileURLWithPath: "/bin/cat") },
            beforePublishingLaunch: { launchGate.pauseFirstLaunch() }
        )
        let outcome = LockedSendOutcome()
        let firstSendFinished = expectation(description: "launch-raced send finishes")

        DispatchQueue.global().async {
            do {
                outcome.record(value: try process.send("first"))
            } catch {
                outcome.record(error: error)
            }
            firstSendFinished.fulfill()
        }
        XCTAssertEqual(launchGate.waitUntilPaused(timeout: 1), .success)

        process.reset()
        launchGate.resume()
        await fulfillment(of: [firstSendFinished], timeout: 3)

        XCTAssertNil(outcome.value)
        XCTAssertNotNil(outcome.error)
        XCTAssertEqual(try process.send("second"), "second")
        process.reset()
    }

    func testCancelLetsTheHelperFinishItsRequestBeforeTheNextOneStarts() async throws {
        let helperURL = try makeHelper(#"sleep 0.5; : > "$0.saved"; echo "$request""#)
        defer { try? FileManager.default.removeItem(at: helperURL.deletingLastPathComponent()) }
        let process = CodexHelperProcess(helperURLProvider: { helperURL })
        let (outcome, sendFinished) = try await startSend(to: process, helperURL: helperURL)

        process.reset()

        XCTAssertTrue(FileManager.default.fileExists(atPath: helperURL.path + ".saved"))
        await fulfillment(of: [sendFinished], timeout: 3)
        XCTAssertEqual(outcome.value, "request")
        XCTAssertEqual(try process.send("next"), "next")
    }

    func testCancelStopsAHelperThatDoesNotEndAndInterruptsTheBlockedRead() async throws {
        let helperURL = try makeHelper("exec sleep 60")
        defer { try? FileManager.default.removeItem(at: helperURL.deletingLastPathComponent()) }
        let process = CodexHelperProcess(helperURLProvider: { helperURL }, terminationGrace: 0.2)
        let (outcome, sendFinished) = try await startSend(to: process, helperURL: helperURL)

        process.reset()

        await fulfillment(of: [sendFinished], timeout: 3)
        XCTAssertNotNil(outcome.error)
    }

    /// A helper that marks a request as received before it runs `script`.
    private func makeHelper(_ script: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let helperURL = directory.appendingPathComponent("codexex-helper")
        let contents = "#!/bin/sh\nread -r request\n: > \"$0.received\"\n\(script)\n"
        try Data(contents.utf8).write(to: helperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
        return helperURL
    }

    /// Returns when the helper has the request and the send waits for its answer.
    private func startSend(
        to process: CodexHelperProcess,
        helperURL: URL
    ) async throws -> (LockedSendOutcome, XCTestExpectation) {
        let outcome = LockedSendOutcome()
        let finished = expectation(description: "interrupted send finishes")
        DispatchQueue.global().async {
            do {
                outcome.record(value: try process.send("request"))
            } catch {
                outcome.record(error: error)
            }
            finished.fulfill()
        }
        let deadline = Date().addingTimeInterval(5)
        while FileManager.default.fileExists(atPath: helperURL.path + ".received") == false, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return (outcome, finished)
    }
}

private final class CancelRecordingHelperSession: CodexHelperSession {
    private let lock = NSLock()
    private var storedRequest: CodexHelperRequest?

    func send(_ request: CodexHelperRequest) throws -> CodexHelperResponseEnvelope {
        lock.lock()
        storedRequest = request
        lock.unlock()
        return CodexHelperResponseEnvelope(
            requestID: request.requestID,
            type: .deviceAuthCancelled
        )
    }

    func reset() {}

    var request: CodexHelperRequest? {
        lock.lock()
        defer { lock.unlock() }
        return storedRequest
    }
}

/// Answers a poll with a finished sign-in, as a helper does that was asked just before a cancel.
private final class SignedInHelperSession: CodexHelperSession, @unchecked Sendable {
    private let lock = NSLock()
    private var storedMethods: [CodexHelperRequestMethod] = []

    func send(_ request: CodexHelperRequest) throws -> CodexHelperResponseEnvelope {
        lock.lock()
        storedMethods.append(request.method)
        lock.unlock()
        return CodexHelperResponseEnvelope(
            requestID: request.requestID,
            type: request.method == .pollDeviceAuth ? .signedIn : .signedOut
        )
    }

    func reset() {}

    var methods: [CodexHelperRequestMethod] {
        lock.lock()
        defer { lock.unlock() }
        return storedMethods
    }
}

/// Leaves the first poll without an answer, as a helper does that ends after its time limit.
private final class UnansweredPollHelperSession: CodexHelperSession, @unchecked Sendable {
    struct Answer {
        let type: CodexHelperResponseType
        var message: String?
    }

    private let lock = NSLock()
    private let laterPoll: Answer?
    private var storedMethods: [CodexHelperRequestMethod] = []

    /// Without an answer for them, the later polls time out too.
    init(laterPoll: Answer?) {
        self.laterPoll = laterPoll
    }

    func send(_ request: CodexHelperRequest) throws -> CodexHelperResponseEnvelope {
        lock.lock()
        let isFirst = storedMethods.isEmpty
        storedMethods.append(request.method)
        lock.unlock()

        let answer: Answer
        switch request.method {
        case .pollDeviceAuth:
            guard isFirst == false, let laterPoll else { throw FakeHelperError.timedOut }
            answer = laterPoll
        case .signOut:
            answer = Answer(type: .signedOut)
        default:
            answer = Answer(type: .deviceAuthCancelled)
        }
        return CodexHelperResponseEnvelope(
            requestID: request.requestID,
            type: answer.type,
            message: answer.message
        )
    }

    func reset() {}

    var methods: [CodexHelperRequestMethod] {
        lock.lock()
        defer { lock.unlock() }
        return storedMethods
    }
}

private final class BlockingHelperSession: CodexHelperSession {
    static let successfulResponse = CodexServiceSnapshotResponse(
        authMode: .chatGPT,
        snapshot: nil,
        errorMessage: "test response"
    )

    private let condition = NSCondition()
    private var sendCount = 0
    private var resetCount = 0
    private var firstSendStarted = false
    private let blockedSendCount: Int

    init(blockedSendCount: Int = 1) {
        self.blockedSendCount = blockedSendCount
    }

    func send(_ request: CodexHelperRequest) throws -> CodexHelperResponseEnvelope {
        condition.lock()
        sendCount += 1
        let currentSend = sendCount
        if currentSend <= blockedSendCount {
            if currentSend == 1 { firstSendStarted = true }
            condition.broadcast()
            let deadline = Date().addingTimeInterval(2)
            while resetCount < currentSend, condition.wait(until: deadline) {}
            let wasReset = resetCount >= currentSend
            condition.unlock()
            guard wasReset else { throw FakeHelperError.timedOut }
            throw FakeHelperError.cancelled
        }
        condition.unlock()

        let payload = try JSONEncoder().encode(Self.successfulResponse)
        return CodexHelperResponseEnvelope(
            requestID: request.requestID,
            type: .snapshot,
            payloadJSON: String(decoding: payload, as: UTF8.self)
        )
    }

    func reset() {
        condition.lock()
        resetCount += 1
        condition.broadcast()
        condition.unlock()
    }

    func waitUntilFirstSendStarts(timeout: TimeInterval) -> Bool {
        waitUntilSendStarts(1, timeout: timeout)
    }

    func waitUntilSendStarts(_ expectedCount: Int, timeout: TimeInterval) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while sendCount < expectedCount {
            guard condition.wait(until: deadline) else { return false }
        }
        return true
    }

    var counts: (send: Int, reset: Int) {
        condition.lock()
        defer { condition.unlock() }
        return (sendCount, resetCount)
    }
}

private final class FirstLaunchGate: @unchecked Sendable {
    private let lock = NSLock()
    private let paused = DispatchSemaphore(value: 0)
    private let resumed = DispatchSemaphore(value: 0)
    private var launchCount = 0

    func pauseFirstLaunch() {
        lock.lock()
        launchCount += 1
        let shouldPause = launchCount == 1
        lock.unlock()
        guard shouldPause else { return }
        paused.signal()
        resumed.wait()
    }

    func waitUntilPaused(timeout: TimeInterval) -> DispatchTimeoutResult {
        paused.wait(timeout: .now() + timeout)
    }

    func resume() {
        resumed.signal()
    }
}

private final class LockedSendOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: String?
    private var storedError: Error?

    func record(value: String) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }

    func record(error: Error) {
        lock.lock()
        storedError = error
        lock.unlock()
    }

    var value: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }
}

private enum FakeHelperError: Error {
    case cancelled
    case timedOut
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ value: String) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
