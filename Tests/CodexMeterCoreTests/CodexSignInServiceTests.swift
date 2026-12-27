#if os(macOS)
import Foundation
import XCTest
@testable import CodexMeterCore

/// The rules of the shared sign-in that both apps use. The harness gives it stubs for everything.
final class CodexSignInServiceTests: XCTestCase {
    private var harness = MacSignInHarness()

    override func setUp() {
        super.setUp()
        harness = MacSignInHarness()
    }

    override func tearDown() {
        harness.cleanUp()
        super.tearDown()
    }

    func testAuthorizationPendingWaitsWithAnyStatus() async throws {
        for body in [#"{"error":"authorization_pending"}"#, #"{"error":{"code":"authorization_pending"}}"#] {
            let record = try harness.savePending()
            MacAccountURLProtocolStub.handler = { _ in .init(status: 400, body: body) }

            let result = try await service().pollSignIn(flowID: record.flowID)

            XCTAssertEqual(result, .pending("Still waiting. Finish in Safari, then check again."))
            XCTAssertEqual(try harness.pendingStore.load()?.interval, 1)
        }
    }

    func testSlowDownRaisesTheIntervalForLaterPollsUpToAMinute() async throws {
        let record = try harness.savePending(interval: 50)
        MacAccountURLProtocolStub.handler = { _ in .init(status: 400, body: #"{"error":"slow_down"}"#) }

        for expected in [55, 60, 60] {
            let before = Date()
            let result = try await service().pollSignIn(flowID: record.flowID)

            XCTAssertEqual(result, .pending("Still waiting. Finish in Safari, then check again."))
            let saved = try XCTUnwrap(try harness.pendingStore.load())
            XCTAssertEqual(saved.interval, expected)
            XCTAssertGreaterThanOrEqual(
                try XCTUnwrap(saved.nextPollAt), before.addingTimeInterval(TimeInterval(expected) - 1)
            )
            try harness.allowNextPoll()
        }
    }

    func testACheckNamesTheStageAndKindOfItsFailure() async throws {
        try harness.saveSignIn(.a)
        MacAccountURLProtocolStub.handler = { _ in .init(status: 503) }
        let quota = await service().checkQuota()
        XCTAssertEqual(quota.failure, CodexQuotaFailure(stage: .quota, kind: .http(status: 503)))
        let outcome = try await service().fetchSnapshot()
        XCTAssertEqual(outcome, quota.outcome)

        try harness.saveSignIn(.a, expiresAt: Date().addingTimeInterval(-60))
        MacAccountURLProtocolStub.handler = { _ in throw URLError(.timedOut) }
        let renewal = await service().checkQuota()
        XCTAssertEqual(renewal.failure, CodexQuotaFailure(stage: .renewal, kind: .timedOut))

        harness.backend.failLoad(after: 0)
        let storage = await service().checkQuota()
        XCTAssertEqual(storage.failure, CodexQuotaFailure(stage: .storage, kind: .storage))
        harness.backend.recover()

        try harness.saveSignIn(.a)
        MacAccountURLProtocolStub.handler = { _ in
            .init(status: 200, body: #"{"spend_control":{"reached":true}}"#)
        }
        let empty = await service().checkQuota()
        XCTAssertEqual(empty.failure, CodexQuotaFailure(stage: .quota, kind: .noQuota(.spendLimit)))
    }

    func testSignOutCanWaitForTheRevocation() async throws {
        try harness.saveSignIn(.a)
        let answered = MacLockedValues<Bool>()
        MacAccountURLProtocolStub.handler = { _ in
            answered.append(true)
            return .init(status: 500)
        }

        try await service().signOut(waitingForRevocation: .seconds(2))

        XCTAssertEqual(answered.values, [true])
        XCTAssertNil(try harness.tokenStore.load())

        try harness.saveSignIn(.a)
        MacAccountURLProtocolStub.handler = { _ in nil }
        let started = ContinuousClock.now
        try await service().signOut(waitingForRevocation: .milliseconds(200))
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3))
        XCTAssertNil(try harness.tokenStore.load())
    }

    func testACancelThatNamesAFlowLeavesEveryOtherFlow() async throws {
        let record = try harness.savePending()
        let subject = service()

        try await subject.cancelSignIn(flowID: String(repeating: "z", count: 43))
        XCTAssertNotNil(try harness.pendingStore.load())

        try await subject.cancelSignIn(flowID: record.flowID)
        XCTAssertNil(try harness.pendingStore.load())

        try await subject.cancelSignIn(flowID: record.flowID)
    }

    private func service() -> CodexSignInService {
        CodexSignInService(
            client: CodexSignInService.Client(
                userAgent: "codexex-test", executablePath: "test", quotaRequestTimeout: 5
            ),
            session: harness.urlSession,
            keychain: harness.tokenStore,
            pendingStore: harness.pendingStore,
            credentialCoordinator: CodexCredentialCoordinator(),
            expiryMarker: CodexSignInExpiryMarker(key: "test.signInExpired", suiteName: harness.suiteName)
        )
    }
}
#endif
