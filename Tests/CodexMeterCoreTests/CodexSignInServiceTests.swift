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

    func testFormBodyRoundTripsReservedCharactersInOrder() throws {
        let fields = [
            URLQueryItem(name: "plus", value: "a+b++"),
            URLQueryItem(name: "space", value: "a b"),
            URLQueryItem(name: "percent", value: "100% %2B %20"),
            URLQueryItem(name: "ampersand", value: "a&b=c"),
            URLQueryItem(name: "equals", value: "abc=="),
            URLQueryItem(name: "empty", value: ""),
            URLQueryItem(name: "a+name", value: "last")
        ]

        let body = try XCTUnwrap(CodexSignInService.formBody(fields))

        XCTAssertEqual(try Self.formFields(in: body), fields)
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(CodexSignInService.formBody([
                URLQueryItem(name: "code", value: "a+b%2B"), URLQueryItem(name: "empty", value: "")
            ])), as: UTF8.self),
            "code=a%2Bb%252B&empty="
        )
    }

    func testExchangeAndRenewalSendReservedCharactersUnchanged() async throws {
        let code = "code+1 2%2B&x=y=="
        let verifier = "verifier+/~=="
        let refreshToken = "refresh+1 2%2B&x=y=="
        let forms = MacLockedValues<[URLQueryItem]>()
        MacAccountURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/token":
                let approved = ["authorization_code": code, "code_verifier": verifier]
                return .init(status: 200, body: String(decoding: try JSONEncoder().encode(approved), as: UTF8.self))
            case "/oauth/token":
                forms.append(try Self.formFields(in: try XCTUnwrap(Self.bodyData(of: request))))
                return .init(status: 200, body: MacSignInHarness.tokenReply(.a))
            default:
                return .init(status: 200, body: MacSignInHarness.usage)
            }
        }

        let record = try harness.savePending()
        _ = try await service().pollSignIn(flowID: record.flowID)
        try harness.tokenStore.save(CodexSignInTokens(
            idToken: MacSignInHarness.idToken(.a),
            accessToken: "access-a",
            refreshToken: refreshToken,
            createdAt: Date().addingTimeInterval(-3_600),
            expiresAt: Date().addingTimeInterval(-60),
            email: "a@example.invalid",
            accountID: "workspace-a",
            planType: "plus"
        ))
        _ = await service().checkQuota()

        XCTAssertEqual(forms.values.count, 2)
        let exchange = try XCTUnwrap(forms.values.first)
        XCTAssertEqual(exchange.map(\.name), ["grant_type", "code", "redirect_uri", "client_id", "code_verifier"])
        XCTAssertEqual(exchange.first { $0.name == "code" }?.value, code)
        XCTAssertEqual(exchange.first { $0.name == "code_verifier" }?.value, verifier)
        let renewal = try XCTUnwrap(forms.values.last)
        XCTAssertEqual(renewal.map(\.name), ["grant_type", "refresh_token", "client_id"])
        XCTAssertEqual(renewal.first { $0.name == "refresh_token" }?.value, refreshToken)
    }

    /// Reads a body as a server reads form data, where a plus sign stands for a space.
    private static func formFields(in body: Data) throws -> [URLQueryItem] {
        try String(decoding: body, as: UTF8.self)
            .split(separator: "&", omittingEmptySubsequences: false)
            .map { pair in
                let parts = try pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
                    try XCTUnwrap($0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding)
                }
                return URLQueryItem(name: try XCTUnwrap(parts.first), value: parts.count == 2 ? parts[1] : nil)
            }
    }

    /// A URL protocol gets the body of a request as a stream.
    private static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            result.append(buffer, count: count)
        }
        return result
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
