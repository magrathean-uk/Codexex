#if os(macOS)
import Foundation
import Security
import XCTest
@testable import CodexMeterCore

final class CodexMacAccountSessionTests: XCTestCase {
    private var harness: MacSignInHarness!

    override func setUp() {
        super.setUp()
        harness = MacSignInHarness()
    }

    override func tearDown() {
        harness.cleanUp()
        super.tearDown()
    }

    func testEveryFailedCheckHasTheCodeAndSentenceOfTheHelper() throws {
        typealias Stage = CodexQuotaFailure.Stage
        typealias Kind = CodexQuotaFailure.Kind
        let refreshFailed = "Could not refresh ChatGPT sign-in. Check your connection and try again."
        let quotaUnavailable = "Quota is temporarily unavailable. Refresh again shortly."
        let unreadable = "Your saved sign-in could not be read. Refresh to try again, or sign in again."
        let cases: [(Stage, Kind, CodexServiceErrorCode, String)] = [
            (.quota, .offline, .offline, "No internet connection. Try again when you are online."),
            (.renewal, .offline, .offline, "No internet connection. Try again when you are online."),
            (.quota, .unreachable, .offline, "Could not reach OpenAI. Try again."),
            (.renewal, .unreachable, .offline, "Could not reach OpenAI. Try again."),
            (.quota, .timedOut, .timedOut, "OpenAI took too long to respond. Try again."),
            (.renewal, .timedOut, .timedOut, "OpenAI took too long to respond. Try again."),
            (.renewal, .http(status: 429), .rateLimited, "ChatGPT sign-in refresh is rate-limited. Try again shortly."),
            (.renewal, .http(status: 503), .serverUnavailable,
             "OpenAI sign-in service is temporarily unavailable. Try again shortly."),
            (.renewal, .http(status: 400), .other, refreshFailed),
            (.renewal, .invalidReply, .other, refreshFailed),
            (.renewal, .other, .other, refreshFailed),
            (.quota, .http(status: 403), .refused,
             "Quota access is unavailable for this account. Your ChatGPT sign-in is still active."),
            (.quota, .http(status: 429), .rateLimited, "Quota refresh is rate-limited. Try again shortly."),
            (.quota, .http(status: 500), .serverUnavailable,
             "OpenAI quota service is temporarily unavailable. Try again shortly."),
            (.quota, .http(status: 401), .other,
             "Quota access is temporarily unavailable. Your ChatGPT sign-in is still active."),
            (.quota, .invalidReply, .invalidReply, "OpenAI sent an unexpected reply. Try again."),
            (.quota, .noQuota(nil), .noQuota, "Signed in, but no quota windows were returned for this account."),
            (.quota, .noQuota(.spendLimit), .noQuota, "The spending limit for this account has been reached."),
            (.quota, .http(status: 418), .other, quotaUnavailable),
            (.quota, .other, .other, quotaUnavailable),
            (.storage, .storage, .signInUnreadable, unreadable),
            (.renewal, .storage, .signInUnreadable, unreadable)
        ]
        for (stage, kind, code, message) in cases {
            let response = try CodexMacAccountSession.response(for: CodexQuotaCheck(
                outcome: .unavailable(message: "", hasStoredCredentials: true, retry: .immediate),
                failure: CodexQuotaFailure(stage: stage, kind: kind)
            ))
            XCTAssertEqual(response.errorCode, code, "\(stage) \(kind)")
            XCTAssertEqual(response.errorMessage, message, "\(stage) \(kind)")
            XCTAssertEqual(response.authMode, code == .signInUnreadable ? nil : .chatGPT, "\(stage) \(kind)")
            XCTAssertNil(response.snapshot)
        }
        XCTAssertThrowsError(try CodexMacAccountSession.response(for: CodexQuotaCheck(outcome: .superseded))) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testQuotaRepliesReachTheMatchingCode() async throws {
        try harness.saveSignIn(.a)
        let replies: [(Int, String, CodexServiceErrorCode)] = [
            (403, "", .refused),
            (429, "", .rateLimited),
            (502, "", .serverUnavailable),
            (200, "not json", .invalidReply),
            (200, "{}", .noQuota)
        ]
        for (status, body, code) in replies {
            MacAccountURLProtocolStub.handler = { _ in .init(status: status, body: body) }
            let response = try await harness.session().fetchSnapshot()
            XCTAssertEqual(response.errorCode, code, "\(status) \(body)")
            XCTAssertEqual(response.authMode, .chatGPT)
        }
        let failures: [(URLError.Code, CodexServiceErrorCode, String)] = [
            (.notConnectedToInternet, .offline, "No internet connection. Try again when you are online."),
            (.networkConnectionLost, .offline, "Could not reach OpenAI. Try again."),
            (.cannotConnectToHost, .offline, "Could not reach OpenAI. Try again."),
            (.timedOut, .timedOut, "OpenAI took too long to respond. Try again.")
        ]
        for (urlCode, code, message) in failures {
            MacAccountURLProtocolStub.handler = { _ in throw URLError(urlCode) }
            let response = try await harness.session().fetchSnapshot()
            XCTAssertEqual(response.errorCode, code, "\(urlCode)")
            XCTAssertEqual(response.errorMessage, message, "\(urlCode)")
        }
    }

    func testTheWaitThatOpenAIAsksForReachesTheApp() async throws {
        try harness.saveSignIn(.a)
        let distant = Date(timeIntervalSince1970: 4_102_444_800)
        for status in [429, 503] {
            for (header, expected) in [
                ("1800", Date().addingTimeInterval(1_800)),
                ("Fri, 01 Jan 2100 00:00:00 GMT", distant),
                ("Thu, 01 Jan 1970 00:00:00 GMT", Date(timeIntervalSince1970: 0)),
                ("soon", nil),
                (nil, nil),
            ] as [(String?, Date?)] {
                MacAccountURLProtocolStub.handler = { _ in
                    .init(status: status, headers: header.map { ["Retry-After": $0] })
                }
                let response = try await harness.session().fetchSnapshot()
                XCTAssertEqual(response.errorCode, status == 429 ? .rateLimited : .serverUnavailable)
                XCTAssertEqual(response.retryAfter == nil, expected == nil, "\(status) \(header ?? "none")")
                if let expected, let retryAfter = response.retryAfter {
                    XCTAssertEqual(retryAfter.timeIntervalSince(expected), 0, accuracy: 30, "\(status) \(header ?? "none")")
                }
            }
        }
    }

    func testSignedOutAndDamagedSignInsHaveNoAuthMode() async throws {
        let signedOut = try await harness.session().fetchSnapshot()
        XCTAssertEqual(signedOut.errorCode, .signedOut)
        XCTAssertEqual(signedOut.errorMessage, "Not signed in. Use the button below.")
        XCTAssertNil(signedOut.authMode)

        try harness.backend.save(
            Data("damaged".utf8), service: CodexMacAccountSession.keychainService,
            account: "chatgpt-tokens", accessibility: .afterFirstUnlockThisDeviceOnly
        )
        let damaged = try await harness.session().fetchSnapshot()
        XCTAssertEqual(damaged.errorCode, .signInUnreadable)
        XCTAssertNil(damaged.authMode)
    }

    func testAReadingKeepsItsTimeAndItsResetBoundaries() async throws {
        try harness.saveSignIn(.a)
        MacAccountURLProtocolStub.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "codexex-mac")
            return .init(status: 200, body: MacSignInHarness.usage)
        }
        let before = Date()

        let response = try await harness.session().fetchSnapshot()

        let after = Date()
        let snapshot = try XCTUnwrap(response.snapshot)
        XCTAssertGreaterThanOrEqual(snapshot.capturedAt, before)
        XCTAssertLessThanOrEqual(snapshot.capturedAt, after)
        XCTAssertEqual(snapshot.executablePath, "Codexex")
        XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.usedPercent, 100)
        XCTAssertEqual(
            snapshot.codexLimit?.fiveHourWindow?.resetsAt, Date(timeIntervalSince1970: 1_800_003_600)
        )
        // A boundary that has passed stays as reported, so that the app can tell that the reading is old.
        XCTAssertEqual(snapshot.codexLimit?.weeklyWindow?.resetsAt, Date(timeIntervalSince1970: 1_000))

        MacAccountURLProtocolStub.handler = { _ in throw URLError(.notConnectedToInternet) }
        let failed = try await harness.session().fetchSnapshot()
        XCTAssertNil(failed.snapshot, "An unavailable reading is not an old one or a zero.")
    }

    func testAReadingKeepsAPendingSignIn() async throws {
        try harness.saveSignIn(.a)
        try harness.savePending()
        MacAccountURLProtocolStub.handler = { _ in .init(status: 200, body: MacSignInHarness.usage) }

        _ = try await harness.session().fetchSnapshot()

        XCTAssertNotNil(try harness.pendingStore.load())
    }

    func testTwoAccountsNeverMix() async throws {
        let session = harness.session()
        let requested = MacLockedValues<String>()
        MacAccountURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth/revoke" { return .init(status: 200) }
            requested.append(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") ?? "")
            return .init(status: 200, body: MacSignInHarness.usage)
        }
        try harness.saveSignIn(.a)
        let first = try await session.fetchSnapshot()
        try await session.signOut()
        try harness.saveSignIn(.b)
        let second = try await session.fetchSnapshot()

        XCTAssertEqual(first.snapshot?.account.email, "a@example.invalid")
        XCTAssertEqual(second.snapshot?.account.email, "b@example.invalid")
        XCTAssertNotEqual(first.snapshot?.accountScope, second.snapshot?.accountScope)
        XCTAssertEqual(requested.values, ["workspace-a", "workspace-b"])
    }

    func testASwitchDuringARunningCheckDiscardsItsReading() async throws {
        try harness.saveSignIn(.a)
        let session = harness.session(revocationLimit: .milliseconds(100))
        let started = expectation(description: "check started")
        let gate = DispatchSemaphore(value: 0)
        MacAccountURLProtocolStub.handler = { request in
            guard request.url?.path == "/backend-api/wham/usage" else { return .init(status: 200) }
            started.fulfill()
            _ = gate.wait(timeout: .now() + 5)
            return .init(status: 200, body: MacSignInHarness.usage)
        }

        let check = Task { try await session.fetchSnapshot() }
        await fulfillment(of: [started], timeout: 2)
        try await session.signOut()
        try harness.saveSignIn(.b)
        gate.signal()

        do {
            let response = try await check.value
            XCTFail("The reading of the first account came through: \(response)")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testARefusedReadingRenewsTheSignInAndRetriesOnce() async throws {
        try harness.saveSignIn(.a)
        let paths = MacLockedValues<String>()
        MacAccountURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            if path == "/oauth/token" { return .init(status: 200, body: MacSignInHarness.tokenReply(.a)) }
            return paths.values.count == 1 ? .init(status: 401) : .init(status: 200, body: MacSignInHarness.usage)
        }

        let response = try await harness.session().fetchSnapshot()

        XCTAssertNotNil(response.snapshot)
        XCTAssertEqual(paths.values, ["/backend-api/wham/usage", "/oauth/token", "/backend-api/wham/usage"])
    }

    func testARefusedRenewalEndsTheSignInUntilSignOut() async throws {
        try harness.saveSignIn(.a, expiresAt: Date().addingTimeInterval(-60))
        MacAccountURLProtocolStub.handler = { _ in .init(status: 400, body: #"{"error":"invalid_grant"}"#) }

        for _ in 0 ..< 2 {
            let response = try await harness.session().fetchSnapshot()
            XCTAssertEqual(response.errorCode, .signInExpired)
            XCTAssertEqual(response.errorMessage, "Your ChatGPT sign-in expired or was revoked. Sign in again.")
            XCTAssertNil(response.authMode)
        }
        try await harness.session().signOut()
        let afterwards = try await harness.session().fetchSnapshot()
        XCTAssertEqual(afterwards.errorCode, .signedOut)
    }

    func testARefusedRenewalLeavesTheSavedAndThePendingSignIn() async throws {
        try harness.saveSignIn(.a, expiresAt: Date().addingTimeInterval(-60))
        try harness.savePending()
        MacAccountURLProtocolStub.handler = { _ in .init(status: 400, body: #"{"error":"invalid_grant"}"#) }

        let response = try await harness.session().fetchSnapshot()

        XCTAssertEqual(response.errorCode, .signInExpired)
        XCTAssertEqual(try harness.tokenStore.load()?.refreshToken, "refresh-a")
        XCTAssertNotNil(try harness.pendingStore.load())
    }

    func testAKeychainThatRefusesToSaveStopsARenewalBeforeItsRequest() async throws {
        try harness.saveSignIn(.a, expiresAt: Date().addingTimeInterval(-60))
        let requests = MacLockedValues<String>()
        MacAccountURLProtocolStub.handler = { request in
            requests.append(request.url?.path ?? "")
            return .init(status: 200, body: MacSignInHarness.tokenReply(.a))
        }
        harness.backend.failsSave = true

        let response = try await harness.session().fetchSnapshot()

        XCTAssertEqual(response.errorCode, .signInUnreadable)
        XCTAssertEqual(requests.values, [])
        XCTAssertEqual(try harness.tokenStore.load()?.refreshToken, "refresh-a")
    }

    func testARefusingKeychainKeepsThePersonSignedIn() async throws {
        try harness.saveSignIn(.a)
        MacAccountURLProtocolStub.handler = { _ in .init(status: 200, body: MacSignInHarness.usage) }
        let session = harness.session()
        harness.backend.refusal = CodexKeychainRefusal(message: "Injected refusal.")

        let refused = try await session.fetchSnapshot()
        XCTAssertEqual(refused.errorCode, .signInUnreadable)
        XCTAssertEqual(refused.authMode, .chatGPT, "Without it the app clears the reading and its reminder.")
        XCTAssertNil(refused.snapshot)

        harness.backend.refusal = nil
        let response = try await session.fetchSnapshot()
        XCTAssertNotNil(response.snapshot)
    }

    func testARefusalIsToldFromADamagedKeychain() {
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled] {
            XCTAssertTrue(CodexKeychainRefusal.error(for: status, message: "") is CodexKeychainRefusal)
        }
        XCTAssertFalse(CodexKeychainRefusal.error(for: errSecDecode, message: "") is CodexKeychainRefusal)
    }

    func testOnlyASignInMayAskAboutTheKeychain() async throws {
        MacAccountURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/usercode": return .init(status: 200, body: MacSignInHarness.userCode)
            case "/api/accounts/deviceauth/token": return .init(status: 200, body: MacSignInHarness.approved)
            case "/oauth/token": return .init(status: 200, body: MacSignInHarness.tokenReply(.a))
            default: return .init(status: 200, body: MacSignInHarness.usage)
            }
        }
        let session = harness.session()
        let start = try await session.beginSignIn()
        _ = try await session.pollSignIn(flowID: start.flowID)
        XCTAssertEqual(Set(harness.backend.questions.values), [true])

        let before = harness.backend.questions.values.count
        _ = try await session.fetchSnapshot()
        try await session.signOut()
        XCTAssertEqual(Set(harness.backend.questions.values.dropFirst(before)), [false])
    }

    func testTheSettingIsMadeBeforeEachCallAndTakenBack() {
        var settings: [Bool] = []
        let call = { () -> OSStatus in
            _ = CodexKeychainQuestions.perform(setAllowed: { settings.append($0) }, { errSecSuccess })
            return errSecSuccess
        }
        _ = call()
        CodexKeychainQuestions.$areAllowed.withValue(true) { _ = call() }
        XCTAssertEqual(settings, [false, false, true, false])
    }

    /// Without this key macOS starts the service in a session of its own, where the login Keychain is locked.
    func testTheServiceJoinsTheSessionOfTheApp() throws {
        let plist = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/CodexexXPCService/Info.plist")
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
        let service = try XCTUnwrap((object as? [String: Any])?["XPCService"] as? [String: Any])
        XCTAssertEqual(service["JoinExistingSession"] as? Bool, true)
    }

    func testARefusedTokenDoesNotRemoveTheOneThatReplacedIt() throws {
        try harness.saveSignIn(.a)
        let refused = try XCTUnwrap(try harness.tokenStore.load())
        try harness.saveSignIn(.b)
        let coordinator = CodexCredentialCoordinator()

        XCTAssertFalse(try coordinator.clearExpiredCredentials(
            refused, expectedGeneration: 0, tokenStore: harness.tokenStore, pendingStore: harness.pendingStore
        ))
        XCTAssertEqual(try harness.tokenStore.load()?.refreshToken, "refresh-b")
    }

    func testTokensOfACodeThatExpiresDuringTheExchangeAreSaved() async throws {
        let flow = try harness.savePending()
        let pendingStore = harness.pendingStore
        MacAccountURLProtocolStub.handler = { request in
            guard request.url?.path == "/oauth/token" else {
                return .init(status: 200, body: MacSignInHarness.approved)
            }
            var record = try XCTUnwrap(try pendingStore.load())
            record = CodexPendingAuthRecord(
                flowID: record.flowID, userCode: record.userCode, deviceAuthID: record.deviceAuthID,
                interval: record.interval, createdAt: Date().addingTimeInterval(-60),
                expiresAt: Date().addingTimeInterval(0.05), lastPolledAt: nil, approved: record.approved
            )
            try pendingStore.save(record)
            Thread.sleep(forTimeInterval: 0.1)
            return .init(status: 200, body: MacSignInHarness.tokenReply(.a))
        }

        let result = try await harness.session().pollSignIn(flowID: flow.flowID)

        XCTAssertEqual(result.status, .signedIn)
        XCTAssertEqual(try harness.tokenStore.load()?.refreshToken, "new-refresh")
    }

    func testAClockThatIsSetBackDoesNotStopTheCheck() throws {
        let flow = try harness.savePending()
        let action = try CodexCredentialCoordinator().claimPendingSignIn(
            flowID: flow.flowID, store: harness.pendingStore, now: flow.createdAt.addingTimeInterval(-30)
        )
        guard case .poll = action else { return XCTFail("Expected a poll, got \(action)") }
    }

    func testSignInRunsFromTheCodeToTheStoredSignInAndSurvivesARestart() async throws {
        let approval = MacLockedValues<MacAccountURLProtocolStub.Reply>()
        approval.append(.init(status: 403))
        let polls = MacLockedValues<Bool>()
        MacAccountURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/usercode": return .init(status: 200, body: MacSignInHarness.userCode)
            case "/api/accounts/deviceauth/token":
                polls.append(true)
                return approval.values.last
            default: return .init(status: 200, body: MacSignInHarness.tokenReply(.a))
            }
        }
        let session = harness.session()
        let waiting = CodexDeviceAuthPollResult(
            status: .pending, message: "Still waiting for approval. Finish in Safari, then check again."
        )

        let start = try await session.beginSignIn()
        XCTAssertEqual(start.userCode, "ABCD-1234")
        XCTAssertEqual(start.verificationURL, CodexSignInService.verificationURL)
        let first = try await session.pollSignIn(flowID: start.flowID)
        XCTAssertEqual(first, waiting)
        // Too early for another request. A server that still waits gives the same answer, so only the count tells.
        let second = try await session.pollSignIn(flowID: start.flowID)
        XCTAssertEqual(second, waiting)
        XCTAssertEqual(polls.values.count, 1)

        approval.append(.init(status: 400, body: #"{"error":"slow_down"}"#))
        try harness.allowNextPoll()
        let slowed = try await session.pollSignIn(flowID: start.flowID)
        XCTAssertEqual(slowed, waiting)
        XCTAssertEqual(polls.values.count, 2)
        XCTAssertEqual(try harness.pendingStore.load()?.interval, 10)

        approval.append(.init(status: 429))
        try harness.allowNextPoll()
        let limited = try await session.pollSignIn(flowID: start.flowID)
        XCTAssertEqual(limited, waiting)
        XCTAssertEqual(polls.values.count, 3)

        approval.append(.init(status: 200, body: MacSignInHarness.approved))
        try harness.allowNextPoll()
        let signedIn = try await session.pollSignIn(flowID: start.flowID)
        XCTAssertEqual(signedIn.status, .signedIn)
        XCTAssertEqual(polls.values.count, 4)
        let account = try XCTUnwrap(harness.tokenStore.load()?.account)
        XCTAssertEqual(account.email, "a@example.invalid")

        MacAccountURLProtocolStub.handler = { request in
            XCTFail("A finished flow needs no request: \(request)")
            return .init(status: 500)
        }
        let afterRestart = try await harness.session().pollSignIn(flowID: start.flowID)
        XCTAssertEqual(afterRestart.status, .signedIn)
        XCTAssertEqual(try harness.tokenStore.load()?.account, account)
    }

    func testAHarnessSharesNothingAndLeavesNothingBehind() throws {
        let other = MacSignInHarness()
        defer { other.cleanUp() }
        try harness.saveSignIn(.a)
        try harness.savePending()
        XCTAssertNil(try other.tokenStore.load())
        XCTAssertNil(try other.pendingStore.load())

        let key = CodexFinishedSignInMarker.key
        for name in [harness.suiteName, other.suiteName] {
            CodexFinishedSignInMarker(suiteName: name).flowID = name
        }
        MacAccountURLProtocolStub.handler = { _ in .init(status: 200) }

        harness.cleanUp()

        XCTAssertNil(MacAccountURLProtocolStub.handler)
        XCTAssertNil(UserDefaults(suiteName: harness.suiteName)?.string(forKey: key))
        XCTAssertEqual(UserDefaults(suiteName: other.suiteName)?.string(forKey: key), other.suiteName)
    }

    func testSignInFailuresSayWhetherTheCodeStillWorks() async throws {
        MacAccountURLProtocolStub.handler = { _ in .init(status: 429) }
        let limited = await macErrorMessage { _ = try await harness.session().beginSignIn() }
        XCTAssertEqual(limited, "device code request failed with status 429 Too Many Requests")

        MacAccountURLProtocolStub.handler = { _ in throw URLError(.notConnectedToInternet) }
        let offline = await macErrorMessage { _ = try await harness.session().beginSignIn() }
        XCTAssertEqual(offline, "No internet connection. Try again when you are online.")

        let replies: [(Int, String, String, Bool)] = [
            (503, "", "device auth temporarily failed with status 503 Service Unavailable", false),
            (200, "nonsense", "OpenAI sent an unexpected reply. Try again.", false),
            (400, "", "device auth failed with status 400 Bad Request. Start again.", true)
        ]
        for (status, body, message, isTerminal) in replies {
            let record = try harness.savePending()
            MacAccountURLProtocolStub.handler = { _ in .init(status: status, body: body) }
            let session = harness.session()
            let shown = await macErrorMessage { _ = try await session.pollSignIn(flowID: record.flowID) }
            XCTAssertEqual(shown, message)
            XCTAssertEqual(CodexSignInApprovalOutcome.isTerminalFailure(message), isTerminal, message)
            XCTAssertEqual(try harness.pendingStore.load() == nil, isTerminal, message)
        }

        let exchanges: [(Int, String)] = [
            (429, "token endpoint temporarily failed with status 429 Too Many Requests"),
            (400, "token endpoint returned status 400 Bad Request. Start again.")
        ]
        for (status, message) in exchanges {
            let record = try harness.savePending()
            MacAccountURLProtocolStub.handler = { request in
                request.url?.path == "/oauth/token"
                    ? .init(status: status) : .init(status: 200, body: MacSignInHarness.approved)
            }
            let session = harness.session()
            let shown = await macErrorMessage { _ = try await session.pollSignIn(flowID: record.flowID) }
            XCTAssertEqual(shown, message)
        }

        let session = harness.session()
        let unknown = await macErrorMessage {
            _ = try await session.pollSignIn(flowID: String(repeating: "z", count: 43))
        }
        XCTAssertEqual(unknown, "Sign-in code expired. Start again.")
    }

    func testCancelLeavesAnEarlierSignInUnlessItsOwnFlowStoredIt() async throws {
        try harness.saveSignIn(.a)
        let session = harness.session()
        let other = String(repeating: "z", count: 43)
        MacAccountURLProtocolStub.handler = { _ in .init(status: 200) }

        // Nothing pending.
        try await session.cancelSignIn(flowID: other)
        XCTAssertNotNil(try harness.tokenStore.load())

        // Another flow is pending.
        var record = try harness.savePending()
        try await session.cancelSignIn(flowID: other)
        XCTAssertNotNil(try harness.pendingStore.load())

        // This flow is pending.
        try await session.cancelSignIn(flowID: record.flowID)
        XCTAssertNil(try harness.pendingStore.load())
        XCTAssertNotNil(try harness.tokenStore.load())

        // Approved, not yet exchanged.
        record = try harness.savePending()
        record.approved = try harness.approvedRecord()
        try harness.pendingStore.save(record)
        try await session.cancelSignIn(flowID: record.flowID)
        XCTAssertNil(try harness.pendingStore.load())
        XCTAssertNotNil(try harness.tokenStore.load())

        // A run that stopped after it saved the tokens of this flow.
        record.exchangedTokens = try harness.tokenStore.load()
        try harness.pendingStore.save(record)
        try await session.cancelSignIn(flowID: record.flowID)
        XCTAssertNil(try harness.pendingStore.load())
        XCTAssertNil(try harness.tokenStore.load())
    }

    func testCancellingAFinishedFlowSignsOutAndANewFlowForgetsIt() async throws {
        MacAccountURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/usercode": return .init(status: 200, body: MacSignInHarness.userCode)
            case "/api/accounts/deviceauth/token": return .init(status: 200, body: MacSignInHarness.approved)
            default: return .init(status: 200, body: MacSignInHarness.tokenReply(.a))
            }
        }
        let session = harness.session()
        let first = try await session.beginSignIn()
        _ = try await session.pollSignIn(flowID: first.flowID)
        try await harness.session().cancelSignIn(flowID: first.flowID)
        XCTAssertNil(try harness.tokenStore.load())

        let second = try await session.beginSignIn()
        _ = try await session.pollSignIn(flowID: second.flowID)
        _ = try await session.beginSignIn()
        try await session.cancelSignIn(flowID: second.flowID)
        XCTAssertNotNil(try harness.tokenStore.load(), "A new flow ends the claim of the earlier one.")
    }

    func testSignOutReturnsAtItsLimitWhenTheRevocationHangs() async throws {
        try harness.saveSignIn(.a)
        MacAccountURLProtocolStub.handler = { _ in nil }
        let started = ContinuousClock.now

        try await harness.session(revocationLimit: .milliseconds(300)).signOut()

        let waited = ContinuousClock.now - started
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(300))
        XCTAssertLessThan(waited, .seconds(3))
        XCTAssertNil(try harness.tokenStore.load())
    }
}

/// Runs `operation` and returns the sentence of its error.
func macErrorMessage(_ operation: () async throws -> Void) async -> String? {
    do {
        try await operation()
        XCTFail("Expected an error")
        return nil
    } catch {
        return error.localizedDescription
    }
}

/// Invented accounts, an in-memory Keychain, stubbed requests and a defaults suite of its own.
struct MacSignInHarness {
    enum Person: String {
        case a
        case b
    }

    static let usage = #"""
    {"plan_type":"pro","rate_limit":{
    "primary_window":{"used_percent":100,"limit_window_seconds":18000,"reset_at":1800003600},
    "secondary_window":{"used_percent":70,"limit_window_seconds":604800,"reset_at":1000}}}
    """#
    static let userCode = #"{"device_auth_id":"device-auth","user_code":"ABCD-1234","interval":"5"}"#
    static let approved = #"{"authorization_code":"approved-code","code_verifier":"approved-verifier"}"#

    let backend = MacMemoryKeychain()
    let suiteName = "CodexMacAccountSessionTests.\(UUID().uuidString)"
    let urlSession: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacAccountURLProtocolStub.self]
        urlSession = URLSession(configuration: configuration)
    }

    var tokenStore: CodexTokenStore {
        CodexTokenStore(backend: backend, service: CodexMacAccountSession.keychainService)
    }

    var pendingStore: CodexPendingAuthStore {
        CodexPendingAuthStore(backend: backend, service: CodexMacAccountSession.keychainService)
    }

    /// A new instance with the same stores stands for a restarted service.
    func session(
        revocationLimit: Duration = .seconds(2),
        earlierSignIn: (any CodexEarlierSignIn)? = nil
    ) -> CodexMacAccountSession {
        CodexMacAccountSession(
            session: urlSession,
            backend: backend,
            earlierSignIn: earlierSignIn,
            coordinator: CodexCredentialCoordinator(),
            suiteName: suiteName,
            revocationLimit: revocationLimit
        )
    }

    func cleanUp() {
        MacAccountURLProtocolStub.handler = nil
        urlSession.invalidateAndCancel()
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    func saveSignIn(_ person: Person, expiresAt: Date = Date().addingTimeInterval(3_600)) throws {
        try tokenStore.save(CodexSignInTokens(
            idToken: Self.idToken(person),
            accessToken: "access-\(person.rawValue)",
            refreshToken: "refresh-\(person.rawValue)",
            createdAt: Date(),
            expiresAt: expiresAt,
            email: "\(person.rawValue)@example.invalid",
            accountID: "workspace-\(person.rawValue)",
            planType: "plus"
        ))
    }

    @discardableResult
    func savePending(interval: Int = 1) throws -> CodexPendingAuthRecord {
        let now = Date()
        let record = CodexPendingAuthRecord(
            flowID: String(repeating: "f", count: 43),
            userCode: "ABCD-1234",
            deviceAuthID: "device-auth",
            interval: interval,
            createdAt: now,
            expiresAt: now.addingTimeInterval(CodexPendingAuthStore.ttl),
            lastPolledAt: nil
        )
        try pendingStore.save(record)
        return record
    }

    func allowNextPoll() throws {
        var record = try XCTUnwrap(try pendingStore.load())
        record.nextPollAt = nil
        try pendingStore.save(record)
    }

    func approvedRecord() throws -> CodexApprovedAuthRecord {
        CodexApprovedAuthRecord(
            try JSONDecoder().decode(CodexDeviceApprovedResponse.self, from: Data(Self.approved.utf8))
        )
    }

    static func jwt(_ claims: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: claims)) ?? Data()
        let payload = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "header.\(payload).signature"
    }

    static func idToken(_ person: Person) -> String {
        jwt([
            "email": "\(person.rawValue)@example.invalid",
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "workspace-\(person.rawValue)", "chatgpt_plan_type": "plus"
            ]
        ])
    }

    static func tokenReply(_ person: Person) -> String {
        #"{"id_token":"\#(idToken(person))","access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}"#
    }
}

final class MacMemoryKeychain: CodexSecureDataStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    /// Counted down by each call; the call that finds zero fails.
    private var loadsBeforeFailure: Int?
    var failsSave = false
    var refusal: CodexKeychainRefusal?
    /// Whether each call could have asked the person.
    let questions = MacLockedValues<Bool>()

    func failLoad(after successfulLoads: Int) {
        lock.withLock { loadsBeforeFailure = successfulLoads }
    }

    func recover() {
        lock.withLock {
            loadsBeforeFailure = nil
            failsSave = false
        }
    }

    func load(service: String, account: String) throws -> Data? {
        questions.append(CodexKeychainQuestions.areAllowed)
        return try lock.withLock {
            if let refusal { throw refusal }
            if let remaining = loadsBeforeFailure {
                guard remaining > 0 else { throw CodexSignInError.secureStoreFailure("Injected load failure.") }
                loadsBeforeFailure = remaining - 1
            }
            return values["\(service)|\(account)"]
        }
    }

    func save(_ data: Data, service: String, account: String, accessibility: CodexSecureAccessibility) throws {
        questions.append(CodexKeychainQuestions.areAllowed)
        try lock.withLock {
            if let refusal { throw refusal }
            if failsSave { throw CodexSignInError.secureStoreFailure("Injected save failure.") }
            values["\(service)|\(account)"] = data
        }
    }

    func remove(service: String, account: String) throws {
        questions.append(CodexKeychainQuestions.areAllowed)
        lock.withLock { _ = values.removeValue(forKey: "\(service)|\(account)") }
    }
}

final class MacAccountURLProtocolStub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var body = ""
        var headers: [String: String]?
    }

    /// Nil from the handler leaves the request without an answer.
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> Reply?)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.unsupportedURL) }
            guard let reply = try handler(request), let url = request.url,
                  let response = HTTPURLResponse(
                    url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers ?? [:]
                  ) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class MacLockedValues<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    func append(_ value: Value) {
        lock.withLock { stored.append(value) }
    }

    var values: [Value] {
        lock.withLock { stored }
    }
}
#endif
