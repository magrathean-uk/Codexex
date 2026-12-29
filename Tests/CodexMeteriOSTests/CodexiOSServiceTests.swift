import Foundation
import CodexMeterCore
import XCTest
@testable import Codexex

final class CodexiOSServiceTests: XCTestCase {
    private let defaultsSuite = "CodexiOSServiceTests.\(UUID().uuidString)"

    override func tearDown() {
        CodexiOSURLProtocolStub.handler = nil
        UserDefaults(suiteName: defaultsSuite)?.removePersistentDomain(forName: defaultsSuite)
        super.tearDown()
    }

    func testSessionUsesBoundedTimeoutsAndNoPersistentWebState() {
        let configuration = CodexiOSService.makeSession().configuration

        XCTAssertEqual(configuration.timeoutIntervalForRequest, 20)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 30)
        XCTAssertFalse(configuration.waitsForConnectivity)
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testMissingInitialRefreshTokenIsAuthExpiredAndClearedWithoutNetwork() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens(refreshToken: "  "))
        let requestCount = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            requestCount.increment()
            return Self.response(for: request, status: 500)
        }
        let service = makeService(backend: backend)

        let outcome = try await service.fetchSnapshot()

        XCTAssertEqual(outcome, .authExpired("Sign-in expired. Sign in again."))
        XCTAssertNil(try tokenStore.load())
        XCTAssertEqual(requestCount.value, 0)
    }

    func testSuccessfulResponsesWithoutDisplayableQuotaAreUnavailable() async throws {
        let payloads = [
            #"{}"#,
            #"{"future_field":{"value":42}}"#,
            #"{"credits":{}}"#,
            #"{"credits":{"has_credits":true}}"#,
            #"{"credits":{"has_credits":true,"balance":"invalid"}}"#,
            #"{"credits":{"balance":"12.50 USD"}}"#,
            #"{"credits":{"balance":"1e"}}"#,
            #"{"credits":{"balance":"NaN"}}"#,
            #"{"credits":{"balance":"Infinity"}}"#
        ]
        for payload in payloads {
            let backend = InMemorySecureDataStore()
            let tokenStore = CodexiOSTokenStore(backend: backend)
            let tokens = makeTokens()
            try tokenStore.save(tokens)
            CodexiOSURLProtocolStub.handler = { request in
                Self.response(for: request, status: 200, data: Data(payload.utf8))
            }
            let service = makeService(backend: backend)

            let outcome = try await service.fetchSnapshot()

            XCTAssertEqual(outcome, .unavailable(
                message: "No quota data yet. Try again.",
                hasStoredCredentials: true,
                retry: .immediate
            ), payload)
            XCTAssertEqual(try tokenStore.load(), tokens, payload)
        }
    }

    func testSuccessfulPartialQuotaAndVisibleCreditsRemainLoaded() async throws {
        let payloads: [(String, Double?, Double?, String?)] = [
            (#"{"credits":{"has_credits":false,"unlimited":false,"balance":"0"}}"#, nil, nil, "0"),
            (#"{"credits":{"has_credits":true,"unlimited":false,"balance":"12.50"}}"#, nil, nil, "12.50"),
            (#"{"credits":{"has_credits":false,"balance":"-12.50"}}"#, nil, nil, "-12.50"),
            (#"{"credits":{"has_credits":false,"unlimited":true}}"#, nil, nil, nil),
            (#"{"rate_limit":{"primary_window":{"used_percent":0,"limit_window_seconds":18000},"secondary_window":{}}}"#, 0, nil, nil),
            (#"{"rate_limit":{"primary_window":{},"secondary_window":{"used_percent":100,"limit_window_seconds":604800}}}"#, nil, 100, nil)
        ]
        for (payload, fiveHour, weekly, credits) in payloads {
            let backend = InMemorySecureDataStore()
            try CodexiOSTokenStore(backend: backend).save(makeTokens())
            CodexiOSURLProtocolStub.handler = { request in
                Self.response(for: request, status: 200, data: Data(payload.utf8))
            }
            let service = makeService(backend: backend)

            let outcome = try await service.fetchSnapshot()

            guard case .loaded(let snapshot) = outcome, let limit = snapshot.codexLimit else {
                XCTFail("Expected displayable quota for \(payload), got \(outcome)")
                continue
            }
            XCTAssertEqual(limit.fiveHourWindow?.usedPercent, fiveHour, payload)
            XCTAssertEqual(limit.weeklyWindow?.usedPercent, weekly, payload)
            XCTAssertEqual(limit.credits?.balance, credits, payload)
        }
    }

    func testUntaggedReadingBesideRejectedWeeklyStaysAvailableWithUnknownPeriod() async throws {
        // #14: a valid zero reading beside a rejected tagged partner is shown once, period unknown.
        let payload = #"{"rate_limit":{"primary_window":{"used_percent":0},"secondary_window":{"limit_window_seconds":604800}}}"#
        let backend = InMemorySecureDataStore()
        try CodexiOSTokenStore(backend: backend).save(makeTokens())
        CodexiOSURLProtocolStub.handler = { request in
            Self.response(for: request, status: 200, data: Data(payload.utf8))
        }
        let outcome = try await makeService(backend: backend).fetchSnapshot()

        guard case .loaded(let snapshot) = outcome, let limit = snapshot.codexLimit else {
            return XCTFail("Expected the zero reading to stay available, got \(outcome)")
        }
        XCTAssertNil(limit.fiveHourWindow)
        XCTAssertNil(limit.weeklyWindow)
        XCTAssertEqual(limit.unknownPeriodWindow?.usedPercent, 0)
    }

    func testEarlyUsage401RefreshesAndRetriesOnce() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens())
        let usageRequests = LockedCounter()
        let refreshRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/backend-api/wham/usage":
                usageRequests.increment()
                if usageRequests.value == 1 {
                    return Self.response(for: request, status: 401)
                }
                return Self.response(for: request, status: 200, data: Self.usagePayload)
            case "/oauth/token":
                refreshRequests.increment()
                return Self.response(for: request, status: 200, data: Self.tokenPayload)
            default:
                return Self.response(for: request, status: 500)
            }
        }
        let service = makeService(backend: backend)

        let outcome = try await service.fetchSnapshot()

        guard case .loaded = outcome else {
            return XCTFail("Expected refreshed usage, got \(outcome)")
        }
        XCTAssertEqual(usageRequests.value, 2)
        XCTAssertEqual(refreshRequests.value, 1)
        XCTAssertEqual(try tokenStore.load()?.accessToken, "new-access")
    }

    func testASecondRefusalAfterARefreshEndsTheCheck() async throws {
        let cases: [(expiresAt: Date, usageCount: Int)] = [
            (Date().addingTimeInterval(3_600), 2),
            (Date().addingTimeInterval(-60), 1)
        ]
        for (expiresAt, usageCount) in cases {
            let backend = InMemorySecureDataStore()
            let tokenStore = CodexiOSTokenStore(backend: backend)
            try tokenStore.save(makeTokens(expiresAt: expiresAt))
            let usageRequests = LockedCounter()
            let refreshRequests = LockedCounter()
            CodexiOSURLProtocolStub.handler = { request in
                if request.url?.path == "/oauth/token" {
                    refreshRequests.increment()
                    return Self.response(for: request, status: 200, data: Self.tokenPayload)
                }
                usageRequests.increment()
                // The 500 ends the check if the limit is ever lost, so that this test fails instead of hanging.
                return Self.response(for: request, status: usageRequests.value > 3 ? 500 : 401)
            }

            let outcome = try await makeService(backend: backend).fetchSnapshot()

            XCTAssertEqual(outcome, .unavailable(
                message: "OpenAI did not accept the refreshed session. Try again later.",
                hasStoredCredentials: true,
                retry: CodexiOSRetryMetadata(retryAfter: nil, isTransient: false)
            ))
            XCTAssertEqual(usageRequests.value, usageCount)
            XCTAssertEqual(refreshRequests.value, 1)
            XCTAssertEqual(try tokenStore.load()?.refreshToken, "new-refresh")
        }
    }

    func testSignInCarriesTheAccountIntoTheFirstReading() async throws {
        let backend = InMemorySecureDataStore()
        let record = makePendingRecord()
        try CodexiOSPendingAuthStore(backend: backend).save(record)
        let exchangeForms = LockedRecorder<[String: String]>()
        let usageRequests = LockedRecorder<URLRequest>()
        CodexiOSURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/token":
                return Self.response(for: request, status: 200, data: Self.approvedPayload)
            case "/oauth/token":
                exchangeForms.append(Self.formFields(of: request))
                return Self.response(for: request, status: 200, data: Data(
                    #"{"id_token":"\#(Self.accountIDToken)","access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}"#.utf8
                ))
            default:
                usageRequests.append(request)
                return Self.response(for: request, status: 200, data: Self.usagePayload)
            }
        }
        let service = makeService(backend: backend)

        _ = try await service.pollSignIn(flowID: record.flowID)
        let outcome = try await service.fetchSnapshot()

        let form = try XCTUnwrap(exchangeForms.values.first)
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["code"], "approved-code")
        XCTAssertEqual(form["code_verifier"], "approved-verifier")
        XCTAssertEqual(form["redirect_uri"], "https://auth.openai.com/deviceauth/callback")
        let usage = try XCTUnwrap(usageRequests.values.first)
        XCTAssertEqual(usage.value(forHTTPHeaderField: "Authorization"), "Bearer new-access")
        XCTAssertEqual(usage.value(forHTTPHeaderField: "ChatGPT-Account-Id"), "account-1")
        guard case .loaded(let snapshot) = outcome else {
            return XCTFail("Expected a reading, got \(outcome)")
        }
        XCTAssertEqual(snapshot.account.email, "person@example.invalid")
        XCTAssertEqual(snapshot.account.workspaceHash, CodexAccountScope.workspaceHash(accountID: "account-1"))
        XCTAssertNotNil(snapshot.account.workspaceHash)
        XCTAssertEqual(snapshot.account.planType, "PRO", "The reply names the current plan; the token still says Plus.")
    }

    func testRefreshReplyWithOnlyAnAccessTokenKeepsTheAccount() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        let original = makeTokens(email: "person@example.invalid", accountID: "account-1", planType: "plus")
        try tokenStore.save(original)
        let refreshForms = LockedRecorder<[String: String]>()
        let usageRequests = LockedRecorder<URLRequest>()
        CodexiOSURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth/token" {
                refreshForms.append(Self.formFields(of: request))
                return Self.response(
                    for: request, status: 200, data: Data(#"{"access_token":"new-access","expires_in":3600}"#.utf8)
                )
            }
            usageRequests.append(request)
            return usageRequests.values.count == 1
                ? Self.response(for: request, status: 401)
                : Self.response(for: request, status: 200, data: Self.usagePayload)
        }

        let outcome = try await makeService(backend: backend).fetchSnapshot()

        let form = try XCTUnwrap(refreshForms.values.first)
        XCTAssertEqual(form["grant_type"], "refresh_token")
        XCTAssertEqual(form["refresh_token"], "refresh-token")
        XCTAssertEqual(
            usageRequests.values.map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer access-token", "Bearer new-access"]
        )
        XCTAssertEqual(
            usageRequests.values.map { $0.value(forHTTPHeaderField: "ChatGPT-Account-Id") }, ["account-1", "account-1"]
        )
        guard case .loaded(let snapshot) = outcome else {
            return XCTFail("Expected a reading, got \(outcome)")
        }
        XCTAssertEqual(snapshot.account.email, "person@example.invalid")
        let saved = try XCTUnwrap(try tokenStore.load())
        XCTAssertEqual(saved.accessToken, "new-access")
        XCTAssertEqual(saved.refreshToken, original.refreshToken)
        XCTAssertEqual(saved.idToken, original.idToken)
        XCTAssertEqual(saved.accountID, "account-1")
        XCTAssertEqual(saved.planType, "plus")
    }

    func testOnlyARejectedRefreshTokenEndsTheSignIn() async throws {
        let expired = CodexiOSSnapshotOutcome.authExpired("Sign-in expired. Sign in again.")
        func kept(_ message: String) -> CodexiOSSnapshotOutcome {
            .unavailable(
                message: message,
                hasStoredCredentials: true,
                retry: CodexiOSRetryMetadata(retryAfter: nil, isTransient: false)
            )
        }
        let replies: [(status: Int, body: String, expected: CodexiOSSnapshotOutcome)] = [
            (403, #"{"error":"access_denied"}"#, kept("OpenAI denied the request. Try again later.")),
            (403, #"{"error":{"code":"refresh_token_reused"}}"#, expired),
            (400, #"{"error":"invalid_request"}"#, kept("OpenAI returned 400. Try again.")),
            (400, #"{"error":"invalid_grant"}"#, expired)
        ]
        for (status, body, expected) in replies {
            let backend = InMemorySecureDataStore()
            let tokenStore = CodexiOSTokenStore(backend: backend)
            let tokens = makeTokens(expiresAt: Date().addingTimeInterval(-60))
            try tokenStore.save(tokens)
            let paths = LockedRecorder<String?>()
            CodexiOSURLProtocolStub.handler = { request in
                paths.append(request.url?.path)
                return Self.response(for: request, status: status, data: Data(body.utf8))
            }

            let outcome = try await makeService(backend: backend).fetchSnapshot()

            XCTAssertEqual(outcome, expected, body)
            XCTAssertEqual(try tokenStore.load(), expected == expired ? nil : tokens, body)
            XCTAssertEqual(paths.values, ["/oauth/token"], body)
        }
    }

    func testExtremeNumbersInAReplyAreUnavailableInsteadOfACrash() async throws {
        let backend = InMemorySecureDataStore()
        try CodexiOSTokenStore(backend: backend).save(makeTokens())
        CodexiOSURLProtocolStub.handler = { request in
            Self.response(for: request, status: 200, data: Data(
                #"{"rate_limit":{"primary_window":{"used_percent":13,"limit_window_seconds":18000,"reset_after_seconds":1e300}}}"#.utf8
            ))
        }

        let outcome = try await makeService(backend: backend).fetchSnapshot()

        guard case .loaded(let snapshot) = outcome else {
            return XCTFail("Expected a reading, got \(outcome)")
        }
        XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.usedPercent, 13)
        XCTAssertNil(snapshot.codexLimit?.fiveHourWindow?.resetsAt)

        let request = URLRequest(url: CodexiOSService.verificationURL)
        for value in ["inf", "nan"] {
            let reply = Self.response(for: request, status: 429, headers: ["Retry-After": value]).0
            XCTAssertNil(CodexiOSService.retryAfter(from: reply), value)
        }
        let distant = Self.response(for: request, status: 429, headers: ["Retry-After": "1e30"]).0
        let retryAfter = try XCTUnwrap(CodexiOSService.retryAfter(from: distant))
        XCTAssertLessThanOrEqual(retryAfter, Date().addingTimeInterval(24 * 60 * 60))
    }

    func testUsage401ClearsCredentialsOnlyWhenRefreshTokenIsRejected() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens())
        let usageRequests = LockedCounter()
        let refreshRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth/token" {
                refreshRequests.increment()
                return Self.response(for: request, status: 401)
            }
            usageRequests.increment()
            return Self.response(for: request, status: 401)
        }
        let service = makeService(backend: backend)

        let outcome = try await service.fetchSnapshot()

        XCTAssertEqual(outcome, .authExpired("Sign-in expired. Sign in again."))
        XCTAssertNil(try tokenStore.load())
        XCTAssertEqual(usageRequests.value, 1)
        XCTAssertEqual(refreshRequests.value, 1)
    }

    func testUsage403PreservesCredentialsWithoutRefreshing() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        let tokens = makeTokens()
        try tokenStore.save(tokens)
        let usageRequests = LockedCounter()
        let refreshRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth/token" {
                refreshRequests.increment()
            } else {
                usageRequests.increment()
            }
            return Self.response(for: request, status: 403)
        }
        let service = makeService(backend: backend)

        let outcome = try await service.fetchSnapshot()

        guard case .unavailable(let message, let hasStoredCredentials, let retry) = outcome else {
            return XCTFail("Expected non-destructive unavailable outcome, got \(outcome)")
        }
        XCTAssertEqual(message, "OpenAI denied access to quota data. Try again later.")
        XCTAssertTrue(hasStoredCredentials)
        XCTAssertFalse(retry.isTransient)
        XCTAssertNil(retry.retryAfter)
        XCTAssertEqual(try tokenStore.load(), tokens)
        XCTAssertEqual(usageRequests.value, 1)
        XCTAssertEqual(refreshRequests.value, 0)
    }

    func testMalformedRefreshResponseDoesNotReplaceStoredCredentials() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        let tokens = makeTokens(expiresAt: Date().addingTimeInterval(-60))
        try tokenStore.save(tokens)
        let usageRequests = LockedCounter()
        let refreshRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth/token" {
                refreshRequests.increment()
                return Self.response(
                    for: request,
                    status: 200,
                    data: Data(
                        #"{"id_token":"header.payload.signature","access_token":" ","refresh_token":"new-refresh","expires_in":3600}"#.utf8
                    )
                )
            }
            usageRequests.increment()
            return Self.response(for: request, status: 500)
        }
        let service = makeService(backend: backend)

        let outcome = try await service.fetchSnapshot()

        guard case .unavailable(let message, let hasStoredCredentials, _) = outcome else {
            return XCTFail("Expected unavailable outcome, got \(outcome)")
        }
        XCTAssertEqual(message, "OpenAI returned an invalid access token. Try again.")
        XCTAssertTrue(hasStoredCredentials)
        XCTAssertEqual(try tokenStore.load(), tokens)
        XCTAssertEqual(refreshRequests.value, 1)
        XCTAssertEqual(usageRequests.value, 0)
    }

    func testInvalidRefreshLifetimeDoesNotReplaceStoredCredentials() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        let tokens = makeTokens(expiresAt: Date().addingTimeInterval(-60))
        try tokenStore.save(tokens)
        CodexiOSURLProtocolStub.handler = { request in
            Self.response(
                for: request,
                status: 200,
                data: Data(
                    #"{"id_token":"header.payload.signature","access_token":"new-access","refresh_token":"new-refresh","expires_in":-1}"#.utf8
                )
            )
        }
        let service = makeService(backend: backend)

        let outcome = try await service.fetchSnapshot()

        guard case .unavailable(let message, let hasStoredCredentials, _) = outcome else {
            return XCTFail("Expected unavailable outcome, got \(outcome)")
        }
        XCTAssertEqual(message, "OpenAI returned an invalid session lifetime. Try again.")
        XCTAssertTrue(hasStoredCredentials)
        XCTAssertEqual(try tokenStore.load(), tokens)
    }

    func testRateLimitReturnsRetryMetadataWithoutDiscardingCredentials() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        let tokens = makeTokens()
        try tokenStore.save(tokens)
        CodexiOSURLProtocolStub.handler = { request in
            Self.response(for: request, status: 429, headers: ["Retry-After": "120"])
        }
        let service = makeService(backend: backend)
        let before = Date()

        let outcome = try await service.fetchSnapshot()

        guard case .unavailable(let message, let hasStoredCredentials, let retry) = outcome else {
            return XCTFail("Expected unavailable outcome, got \(outcome)")
        }
        XCTAssertEqual(message, "OpenAI is rate-limiting requests. Try again soon.")
        XCTAssertTrue(hasStoredCredentials)
        XCTAssertTrue(retry.isTransient)
        let retryAfter = try XCTUnwrap(retry.retryAfter)
        XCTAssertGreaterThanOrEqual(retryAfter, before.addingTimeInterval(119))
        XCTAssertLessThanOrEqual(retryAfter, Date().addingTimeInterval(121))
        XCTAssertEqual(try tokenStore.load(), tokens)
    }

    func testTwoServiceInstancesCannotResaveTokenAfterSignOut() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens(expiresAt: Date().addingTimeInterval(-60)))
        let coordinator = CodexiOSCredentialCoordinator()
        let requestStarted = expectation(description: "refresh request started")
        let revoked = expectation(description: "old and new token revoked")
        revoked.expectedFulfillmentCount = 2
        let revokedTokens = LockedRecorder<String?>()
        let responseGate = DispatchSemaphore(value: 0)
        CodexiOSURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth/revoke" {
                revokedTokens.append(try Self.jsonFields(of: request)["token"])
                revoked.fulfill()
                return Self.response(for: request, status: 200)
            }
            requestStarted.fulfill()
            _ = responseGate.wait(timeout: .now() + 5)
            let json = Data(
                #"{"id_token":"header.payload.signature","access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}"#.utf8
            )
            return Self.response(for: request, status: 200, data: json)
        }
        let first = makeService(backend: backend, coordinator: coordinator)
        let second = makeService(backend: backend, coordinator: coordinator)

        let refresh = Task { try await first.fetchSnapshot() }
        await fulfillment(of: [requestStarted], timeout: 2)
        try await second.signOut()
        responseGate.signal()
        let outcome = try await refresh.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertNil(try tokenStore.load())
        await fulfillment(of: [revoked], timeout: 2)
        // Nobody will use the token that the renewal brought after the sign-out.
        XCTAssertEqual(revokedTokens.values, ["refresh-token", "new-refresh"])
    }

    func testCancelDuringTheExchangeRevokesTheTokensThatNobodyWillUse() async throws {
        try await checkCancelDuringAnExchange(byAnotherService: true)
    }

    func testSignOutRevokesTheRefreshTokenAfterTheLocalCopyIsGoneAndIgnoresAFailure() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens())
        let requests = LockedRecorder<URLRequest>()
        let tokensWereGone = LockedRecorder<Bool>()
        let revoked = expectation(description: "revocation sent")
        CodexiOSURLProtocolStub.handler = { request in
            requests.append(request)
            tokensWereGone.append(try tokenStore.load() == nil)
            revoked.fulfill()
            throw URLError(.notConnectedToInternet)
        }

        try await makeService(backend: backend).signOut()

        XCTAssertNil(try tokenStore.load())
        await fulfillment(of: [revoked], timeout: 2)
        XCTAssertEqual(tokensWereGone.values, [true])
        let request = try XCTUnwrap(requests.values.first)
        XCTAssertEqual(request.url?.absoluteString, "https://auth.openai.com/oauth/revoke")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(try Self.jsonFields(of: request), [
            "token": "refresh-token",
            "token_type_hint": "refresh_token",
            "client_id": "app_EMoamEEZ73f0CkXaXp7hrann"
        ])
    }

    func testAnExpiredSignInIsStillNamedByALaterServiceUntilSignOut() async throws {
        let backend = InMemorySecureDataStore()
        try CodexiOSTokenStore(backend: backend).save(makeTokens(expiresAt: Date().addingTimeInterval(-60)))
        CodexiOSURLProtocolStub.handler = { request in Self.response(for: request, status: 401) }
        let expired = CodexiOSSnapshotOutcome.authExpired("Sign-in expired. Sign in again.")

        let first = try await makeService(backend: backend).fetchSnapshot()
        let second = try await makeService(backend: backend).fetchSnapshot()
        let third = try await makeService(backend: backend).fetchSnapshot()
        XCTAssertEqual([first, second, third], [expired, expired, expired])

        try await makeService(backend: backend).signOut()
        let afterSignOut = try await makeService(backend: backend).fetchSnapshot()
        XCTAssertEqual(afterSignOut, .signedOut)
    }

    func testAReadingStopsBeingCurrentWhenItsAccountSignsOutElsewhere() async throws {
        let backend = InMemorySecureDataStore()
        try CodexiOSTokenStore(backend: backend).save(makeTokens(expiresAt: Date().addingTimeInterval(-60)))
        let coordinator = CodexiOSCredentialCoordinator()
        let revoked = expectation(description: "revocation sent")
        CodexiOSURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth/token":
                return Self.response(for: request, status: 200, data: Self.tokenPayload)
            case "/oauth/revoke":
                revoked.fulfill()
                return Self.response(for: request, status: 200)
            default:
                return Self.response(for: request, status: 200, data: Self.usagePayload)
            }
        }
        let background = makeService(backend: backend, coordinator: coordinator)
        let foreground = makeService(backend: backend, coordinator: coordinator)

        guard case .loaded = try await background.fetchSnapshot() else {
            return XCTFail("Expected a reading")
        }
        let readingIsCurrent = await background.lastReadingCheck()
        XCTAssertTrue(readingIsCurrent(), "Renewed tokens belong to the same sign-in.")
        try await foreground.cancelSignIn()
        XCTAssertTrue(readingIsCurrent())

        try await foreground.signOut()

        XCTAssertFalse(readingIsCurrent())
        await fulfillment(of: [revoked], timeout: 2)
    }

    func testServicesShareOneCredentialCoordinatorByDefault() {
        let backend = InMemorySecureDataStore()
        let service = CodexiOSService(
            keychain: CodexiOSTokenStore(backend: backend),
            pendingStore: CodexiOSPendingAuthStore(backend: backend),
            expiryMarker: CodexiOSSignInExpiryMarker(suiteName: defaultsSuite)
        )

        XCTAssertTrue(service.credentialCoordinator === CodexiOSCredentialCoordinator.shared)
    }

    func testABrokenConnectionIsNotReportedAsMissingInternet() async throws {
        let messages: [(URLError.Code, String)] = [
            (.networkConnectionLost, "The connection to OpenAI was interrupted. Try again."),
            (.notConnectedToInternet, "No internet connection. Try again when you are online.")
        ]
        for (code, expected) in messages {
            let backend = InMemorySecureDataStore()
            try CodexiOSTokenStore(backend: backend).save(makeTokens())
            CodexiOSURLProtocolStub.handler = { _ in throw URLError(code) }

            let outcome = try await makeService(backend: backend).fetchSnapshot()

            XCTAssertEqual(
                outcome, .unavailable(message: expected, hasStoredCredentials: true, retry: .immediate)
            )
        }
    }

    func testSampleDataDuringARefreshKeepsTheRotatedToken() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens(expiresAt: Date().addingTimeInterval(-60)))
        let coordinator = CodexiOSCredentialCoordinator()
        let requestStarted = expectation(description: "refresh request started")
        let responseGate = DispatchSemaphore(value: 0)
        CodexiOSURLProtocolStub.handler = { request in
            requestStarted.fulfill()
            _ = responseGate.wait(timeout: .now() + 5)
            return Self.response(for: request, status: 200, data: Self.tokenPayload)
        }
        let service = makeService(backend: backend, coordinator: coordinator)

        let refresh = Task { try await service.fetchSnapshot() }
        await fulfillment(of: [requestStarted], timeout: 2)
        // Switching on sample data cancels a pending sign-in and so begins a new epoch.
        try await makeService(backend: backend, coordinator: coordinator).cancelSignIn()
        let epoch = try coordinator.loadTokens(from: tokenStore).generation
        responseGate.signal()
        let outcome = try await refresh.value

        XCTAssertEqual(outcome, .superseded)
        XCTAssertEqual(try tokenStore.load()?.refreshToken, "new-refresh")
        XCTAssertTrue(coordinator.isCurrent(epoch), "A sign-in that has just begun must stay valid.")
    }

    func testRotatedTokenSurvivesAKeychainFailureWithoutASecondRequest() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens(expiresAt: Date().addingTimeInterval(-60)))
        let refreshRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            guard request.url?.path == "/oauth/token" else {
                return Self.response(for: request, status: 200, data: Self.usagePayload)
            }
            refreshRequests.increment()
            return Self.response(for: request, status: 200, data: Self.tokenPayload)
        }
        backend.failNextSaveAccount = "chatgpt-tokens"
        let service = makeService(backend: backend)

        let failed = try await service.fetchSnapshot()
        let recovered = try await service.fetchSnapshot()

        guard case .unavailable = failed else {
            return XCTFail("Expected the save failure to surface, got \(failed)")
        }
        guard case .loaded = recovered else {
            return XCTFail("Expected the next check to use the new tokens, got \(recovered)")
        }
        XCTAssertEqual(refreshRequests.value, 1)
        XCTAssertEqual(try tokenStore.load()?.refreshToken, "new-refresh")
    }

    func testRenewedTokensFollowTheirSignIn() async throws {
        let cases: [(replaces: Bool, renewed: String, revoked: [String])] = [
            (false, "new-refresh", ["refresh-token", "new-refresh"]),
            (false, "refresh-token", ["refresh-token"]),
            (true, "new-refresh", ["new-refresh"])
        ]
        for (replaces, renewedToken, expected) in cases {
            let backend = InMemorySecureDataStore()
            let tokenStore = CodexiOSTokenStore(backend: backend)
            let pendingStore = CodexiOSPendingAuthStore(backend: backend)
            let original = makeTokens()
            let renewed = makeTokens(refreshToken: renewedToken)
            try tokenStore.save(original)
            let coordinator = CodexiOSCredentialCoordinator()
            let generation = try coordinator.loadTokens(from: tokenStore).generation
            let revoked = LockedRecorder<String>()
            backend.failNextSaveAccount = "chatgpt-tokens"
            do {
                _ = try await coordinator.refreshTokens(
                    original,
                    expectedGeneration: generation,
                    store: tokenStore,
                    operation: { _ in renewed },
                    revoke: { revoked.append($0.refreshToken) }
                )
                XCTFail("Expected the save to fail")
            } catch {}
            XCTAssertEqual(revoked.values, [])

            if replaces {
                XCTAssertTrue(try coordinator.finishSignIn(
                    tokens: makeTokens(refreshToken: "selected-refresh"),
                    expectedGeneration: generation,
                    tokenStore: tokenStore,
                    pendingStore: pendingStore
                ))
                XCTAssertEqual(revoked.values, expected)
                XCTAssertEqual(try tokenStore.load()?.refreshToken, "selected-refresh")
            }
            try coordinator.signOut(
                tokenStore: tokenStore,
                pendingStore: pendingStore,
                revoke: { revoked.append($0.refreshToken) }
            )

            XCTAssertEqual(revoked.values, replaces ? expected + ["selected-refresh"] : expected)
            XCTAssertNil(try tokenStore.load())
        }
    }

    func testConcurrentServiceInstancesSingleFlightRotatingTokenRefresh() async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        try tokenStore.save(makeTokens(expiresAt: Date().addingTimeInterval(-60)))
        let coordinator = CodexiOSCredentialCoordinator()
        let refreshStarted = expectation(description: "refresh request started")
        refreshStarted.assertForOverFulfill = true
        let responseGate = DispatchSemaphore(value: 0)
        let heldUntilJoined = LockedRecorder<Bool>()
        let refreshRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            if request.url?.path == "/oauth/token" {
                refreshRequests.increment()
                refreshStarted.fulfill()
                heldUntilJoined.append(responseGate.wait(timeout: .now() + 5) == .success)
                let json = Data(
                    #"{"id_token":"header.payload.signature","access_token":"fresh-access","refresh_token":"fresh-refresh","expires_in":3600}"#.utf8
                )
                return Self.response(for: request, status: 200, data: json)
            }
            return Self.response(for: request, status: 200, data: Self.usagePayload)
        }
        let firstService = makeService(backend: backend, coordinator: coordinator)
        let secondService = makeService(backend: backend, coordinator: coordinator)

        let first = Task { try await firstService.fetchSnapshot() }
        await fulfillment(of: [refreshStarted], timeout: 2)
        let secondWaits = expectation(description: "second check waits for the running refresh")
        let second = Task(executorPreference: WaitingCallerExecutor { secondWaits.fulfill() }) {
            try await secondService.fetchSnapshot()
        }
        await fulfillment(of: [secondWaits], timeout: 2)
        responseGate.signal()
        let firstOutcome = try await first.value
        let secondOutcome = try await second.value

        guard case .loaded(let firstSnapshot) = firstOutcome else {
            return XCTFail("Expected first refresh to load, got \(firstOutcome)")
        }
        guard case .loaded(let secondSnapshot) = secondOutcome else {
            return XCTFail("Expected second refresh to load, got \(secondOutcome)")
        }
        XCTAssertEqual(firstSnapshot.codexLimit?.fiveHourWindow?.usedPercent, 13)
        XCTAssertEqual(secondSnapshot.codexLimit?.fiveHourWindow?.usedPercent, 13)
        XCTAssertEqual(refreshRequests.value, 1)
        XCTAssertEqual(heldUntilJoined.values, [true])
        XCTAssertEqual(try tokenStore.load()?.refreshToken, "fresh-refresh")
    }

    func testAReplacedSignInKeepsOwnershipInBothRenewalOrders() async throws {
        for replacedFinishesFirst in [true, false] {
            let backend = InMemorySecureDataStore()
            let tokenStore = CodexiOSTokenStore(backend: backend)
            let pendingStore = CodexiOSPendingAuthStore(backend: backend)
            let replaced = makeTokens(refreshToken: "first-refresh")
            let selected = makeTokens(refreshToken: "second-refresh")
            let replacedRenewal = makeTokens(refreshToken: "first-renewed")
            let selectedRenewal = makeTokens(refreshToken: "second-renewed")
            try tokenStore.save(replaced)
            let coordinator = CodexiOSCredentialCoordinator()
            let revoked = LockedRecorder<String>()
            let (replacedGate, releaseReplaced) = AsyncStream<Void>.makeStream()
            let (selectedGate, releaseSelected) = AsyncStream<Void>.makeStream()

            let replacedGeneration = try coordinator.loadTokens(from: tokenStore).generation
            let replacedWaits = expectation(description: "first renewal is running")
            let first = Task(executorPreference: WaitingCallerExecutor { replacedWaits.fulfill() }) { @Sendable in
                try await coordinator.refreshTokens(
                    replaced,
                    expectedGeneration: replacedGeneration,
                    store: tokenStore,
                    operation: { _ in
                        for await _ in replacedGate {}
                        return replacedRenewal
                    },
                    revoke: { revoked.append($0.refreshToken) }
                )
            }
            await fulfillment(of: [replacedWaits], timeout: 2)

            XCTAssertTrue(try coordinator.finishSignIn(
                tokens: selected,
                expectedGeneration: replacedGeneration,
                tokenStore: tokenStore,
                pendingStore: pendingStore
            ))
            let selectedGeneration = try coordinator.loadTokens(from: tokenStore).generation
            let selectedWaits = expectation(description: "second renewal is running")
            let second = Task(executorPreference: WaitingCallerExecutor { selectedWaits.fulfill() }) { @Sendable in
                try await coordinator.refreshTokens(
                    selected,
                    expectedGeneration: selectedGeneration,
                    store: tokenStore,
                    operation: { _ in
                        for await _ in selectedGate {}
                        return selectedRenewal
                    },
                    revoke: { revoked.append($0.refreshToken) }
                )
            }
            await fulfillment(of: [selectedWaits], timeout: 2)

            let replacedResult: CodexCredentialRefreshResult
            let selectedResult: CodexCredentialRefreshResult
            if replacedFinishesFirst {
                releaseReplaced.finish()
                replacedResult = try await first.value
                releaseSelected.finish()
                selectedResult = try await second.value
            } else {
                releaseSelected.finish()
                selectedResult = try await second.value
                releaseReplaced.finish()
                replacedResult = try await first.value
            }

            let order = "replaced finishes first: \(replacedFinishesFirst)"
            XCTAssertEqual(replacedResult, .superseded, order)
            guard case .ready(let generation, let tokens) = selectedResult else {
                XCTFail("Expected the selected sign-in to be renewed, \(order)")
                continue
            }
            XCTAssertEqual(tokens, selectedRenewal, order)
            XCTAssertTrue(coordinator.isCurrent(generation), order)
            XCTAssertEqual(try tokenStore.load(), selectedRenewal, order)
            XCTAssertEqual(revoked.values, ["first-renewed"], order)
        }
    }

    func testACheckFromAnEarlierEpochStaysSupersededInBothCommitOrders() async throws {
        for earlierCommitsFirst in [true, false] {
            let backend = InMemorySecureDataStore()
            let tokenStore = CodexiOSTokenStore(backend: backend)
            let original = makeTokens()
            let renewed = makeTokens(refreshToken: "new-refresh")
            try tokenStore.save(original)
            let coordinator = CodexiOSCredentialCoordinator()
            let requests = LockedCounter()
            let (gate, release) = AsyncStream<Void>.makeStream()
            let operation: @Sendable (CodexiOSTokens) async throws -> CodexiOSTokens = { _ in
                requests.increment()
                for await _ in gate {}
                return renewed
            }

            let earlierGeneration = try coordinator.loadTokens(from: tokenStore).generation
            let earlierWaits = expectation(description: "earlier check waits")
            let earlierExecutor = WaitingCallerExecutor { earlierWaits.fulfill() }
            let earlier = Task(executorPreference: earlierExecutor) { @Sendable in
                try await coordinator.refreshTokens(
                    original, expectedGeneration: earlierGeneration, store: tokenStore, operation: operation
                )
            }
            await fulfillment(of: [earlierWaits], timeout: 2)

            try coordinator.cancelSignIn(pendingStore: CodexiOSPendingAuthStore(backend: backend))
            let laterGeneration = try coordinator.loadTokens(from: tokenStore).generation
            let laterWaits = expectation(description: "later check joins the renewal")
            let laterExecutor = WaitingCallerExecutor { laterWaits.fulfill() }
            let later = Task(executorPreference: laterExecutor) { @Sendable in
                try await coordinator.refreshTokens(
                    original, expectedGeneration: laterGeneration, store: tokenStore, operation: operation
                )
            }
            await fulfillment(of: [laterWaits], timeout: 2)

            // The held caller cannot commit until the other one has.
            let heldExecutor = earlierCommitsFirst ? laterExecutor : earlierExecutor
            heldExecutor.hold()
            release.finish()
            let earlierResult: CodexCredentialRefreshResult
            let laterResult: CodexCredentialRefreshResult
            if earlierCommitsFirst {
                earlierResult = try await earlier.value
                heldExecutor.release()
                laterResult = try await later.value
            } else {
                laterResult = try await later.value
                heldExecutor.release()
                earlierResult = try await earlier.value
            }

            let order = "earlier commits first: \(earlierCommitsFirst)"
            XCTAssertEqual(earlierResult, .superseded, order)
            guard case .ready(let generation, let tokens) = laterResult else {
                XCTFail("Expected the later check to be renewed, \(order)")
                continue
            }
            XCTAssertEqual(tokens, renewed, order)
            XCTAssertTrue(coordinator.isCurrent(generation), order)
            XCTAssertEqual(try tokenStore.load(), renewed, order)
            XCTAssertEqual(requests.value, 1, order)
        }
    }

    /// A stress check: the gap between the saved-token check and the lease cannot be forced from outside.
    func testCallersRacingAQuickRenewalSendTheRefreshTokenOnce() async throws {
        for _ in 0..<200 {
            let tokenStore = CodexiOSTokenStore(backend: InMemorySecureDataStore())
            let original = makeTokens()
            let renewed = makeTokens(refreshToken: "new-refresh")
            try tokenStore.save(original)
            let coordinator = CodexiOSCredentialCoordinator()
            let generation = try coordinator.loadTokens(from: tokenStore).generation
            let requests = LockedCounter()

            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<8 {
                    group.addTask {
                        _ = try await coordinator.refreshTokens(
                            original,
                            expectedGeneration: generation,
                            store: tokenStore,
                            operation: { _ in
                                requests.increment()
                                return renewed
                            }
                        )
                    }
                }
                try await group.waitForAll()
            }

            XCTAssertEqual(requests.value, 1)
            XCTAssertEqual(try tokenStore.load(), renewed)
        }
    }

    func testSignOutAfterReopeningTheStoreRemovesTheRenewedSignIn() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexiOSServiceTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try CodexiOSTokenStore(backend: FileSecureDataStore(folder: folder))
            .save(makeTokens(expiresAt: Date().addingTimeInterval(-60)))
        let revoked = expectation(description: "revocation sent")
        let revokedTokens = LockedRecorder<String?>()
        let refreshRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth/token":
                refreshRequests.increment()
                return Self.response(for: request, status: 200, data: Self.tokenPayload)
            case "/oauth/revoke":
                revokedTokens.append(try Self.jsonFields(of: request)["token"])
                revoked.fulfill()
                return Self.response(for: request, status: 200)
            default:
                return Self.response(for: request, status: 200, data: Self.usagePayload)
            }
        }
        // Each service gets a new store and coordinator, as after a new launch.
        func reopenedService() -> CodexiOSService {
            makeService(backend: FileSecureDataStore(folder: folder))
        }

        guard case .loaded = try await reopenedService().fetchSnapshot() else {
            return XCTFail("Expected a reading")
        }
        try await reopenedService().signOut()
        await fulfillment(of: [revoked], timeout: 2)
        let afterSignOut = try await reopenedService().fetchSnapshot()

        XCTAssertEqual(afterSignOut, .signedOut)
        XCTAssertNil(try CodexiOSTokenStore(backend: FileSecureDataStore(folder: folder)).load())
        XCTAssertEqual(revokedTokens.values, ["new-refresh"])
        XCTAssertEqual(refreshRequests.value, 1)
    }

    func testApprovedCodeSurvivesTransientExchangeAndServiceRecreationWithoutRepolling() async throws {
        let backend = InMemorySecureDataStore()
        let pendingStore = CodexiOSPendingAuthStore(backend: backend)
        let record = makePendingRecord()
        try pendingStore.save(record)
        let pollRequests = LockedCounter()
        let exchangeRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/token":
                pollRequests.increment()
                return Self.response(for: request, status: 200, data: Self.approvedPayload)
            case "/oauth/token":
                exchangeRequests.increment()
                if exchangeRequests.value == 1 {
                    return Self.response(for: request, status: 500)
                }
                return Self.response(for: request, status: 200, data: Self.tokenPayload)
            default:
                return Self.response(for: request, status: 500)
            }
        }
        let firstService = makeService(
            backend: backend,
            coordinator: CodexiOSCredentialCoordinator()
        )

        do {
            _ = try await firstService.pollSignIn(flowID: record.flowID)
            XCTFail("Expected transient token exchange failure")
        } catch {
            // Approval must remain resumable.
        }
        var persisted = try XCTUnwrap(try pendingStore.load())
        XCTAssertNotNil(persisted.approved)
        XCTAssertNil(persisted.exchangedTokens)
        persisted.nextPollAt = nil
        try pendingStore.save(persisted)

        let recreatedService = makeService(
            backend: backend,
            coordinator: CodexiOSCredentialCoordinator()
        )
        let result = try await recreatedService.pollSignIn(flowID: record.flowID)

        XCTAssertEqual(result, .signedIn)
        XCTAssertEqual(pollRequests.value, 1)
        XCTAssertEqual(exchangeRequests.value, 2)
        XCTAssertNotNil(try CodexiOSTokenStore(backend: backend).load())
        XCTAssertNil(try pendingStore.load())
    }

    func testExchangedTokensSurviveTokenStoreFailureAndResumeWithoutNetwork() async throws {
        let backend = InMemorySecureDataStore()
        let pendingStore = CodexiOSPendingAuthStore(backend: backend)
        let record = makePendingRecord()
        try pendingStore.save(record)
        let pollRequests = LockedCounter()
        let exchangeRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/token":
                pollRequests.increment()
                return Self.response(for: request, status: 200, data: Self.approvedPayload)
            case "/oauth/token":
                exchangeRequests.increment()
                return Self.response(for: request, status: 200, data: Self.tokenPayload)
            default:
                return Self.response(for: request, status: 500)
            }
        }
        backend.failNextSaveAccount = "chatgpt-tokens"
        let firstService = makeService(
            backend: backend,
            coordinator: CodexiOSCredentialCoordinator()
        )

        do {
            _ = try await firstService.pollSignIn(flowID: record.flowID)
            XCTFail("Expected token store failure")
        } catch {
            // Exchanged tokens must remain in the staged record.
        }
        let persisted = try XCTUnwrap(try pendingStore.load())
        XCTAssertNotNil(persisted.exchangedTokens)
        XCTAssertNil(try CodexiOSTokenStore(backend: backend).load())

        let recreatedService = makeService(
            backend: backend,
            coordinator: CodexiOSCredentialCoordinator()
        )
        let result = try await recreatedService.pollSignIn(flowID: record.flowID)

        XCTAssertEqual(result, .signedIn)
        XCTAssertEqual(pollRequests.value, 1)
        XCTAssertEqual(exchangeRequests.value, 1)
        XCTAssertNotNil(try CodexiOSTokenStore(backend: backend).load())
        XCTAssertNil(try pendingStore.load())
    }

    func testConcurrentApprovedExchangeIsSingleFlightPastPollInterval() async throws {
        let backend = InMemorySecureDataStore()
        let pendingStore = CodexiOSPendingAuthStore(backend: backend)
        let createdAt = Date().addingTimeInterval(-10)
        var record = makePendingRecord(now: createdAt)
        let approved = try JSONDecoder().decode(
            CodexDeviceApprovedResponse.self,
            from: Self.approvedPayload
        )
        record.approved = CodexiOSApprovedAuthRecord(approved)
        record.nextPollAt = Date().addingTimeInterval(-1)
        try pendingStore.save(record)
        let flowID = record.flowID

        let exchangeStarted = expectation(description: "first exchange started")
        exchangeStarted.assertForOverFulfill = true
        let responseGate = DispatchSemaphore(value: 0)
        let heldUntilJoined = LockedRecorder<Bool>()
        let exchangeRequests = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            guard request.url?.path == "/oauth/token" else {
                return Self.response(for: request, status: 500)
            }
            exchangeRequests.increment()
            if exchangeRequests.value == 1 {
                exchangeStarted.fulfill()
                heldUntilJoined.append(responseGate.wait(timeout: .now() + 5) == .success)
                return Self.response(for: request, status: 200, data: Self.tokenPayload)
            }
            return Self.response(for: request, status: 400)
        }
        let coordinator = CodexiOSCredentialCoordinator()
        let firstService = makeService(backend: backend, coordinator: coordinator)
        let secondService = makeService(backend: backend, coordinator: coordinator)

        let first = Task { @Sendable in try await firstService.pollSignIn(flowID: flowID) }
        await fulfillment(of: [exchangeStarted], timeout: 2)
        // The poll interval has passed, so only the shared exchange keeps the second check from sending its own.
        var running = try XCTUnwrap(try pendingStore.load())
        running.nextPollAt = Date().addingTimeInterval(-1)
        try pendingStore.save(running)
        let secondWaits = expectation(description: "second check waits for the running exchange")
        let second = Task(executorPreference: WaitingCallerExecutor { secondWaits.fulfill() }) { @Sendable in
            try await secondService.pollSignIn(flowID: flowID)
        }
        await fulfillment(of: [secondWaits], timeout: 2)
        responseGate.signal()

        let firstResult = try await first.value
        let secondResult = try await second.value
        XCTAssertEqual(firstResult, .signedIn)
        XCTAssertEqual(secondResult, .signedIn)
        XCTAssertEqual(exchangeRequests.value, 1)
        XCTAssertEqual(heldUntilJoined.values, [true])
        XCTAssertNotNil(try CodexiOSTokenStore(backend: backend).load())
        XCTAssertNil(try pendingStore.load())
    }

    func testDevicePollPersistsServerRetryAfterAcrossServiceInstances() async throws {
        let backend = InMemorySecureDataStore()
        let pendingStore = CodexiOSPendingAuthStore(backend: backend)
        let now = Date()
        let record = CodexiOSPendingAuthRecord(
            flowID: String(repeating: "f", count: 43),
            userCode: "ABCD-1234",
            deviceAuthID: "device-auth",
            interval: 1,
            createdAt: now,
            expiresAt: now.addingTimeInterval(CodexiOSPendingAuthStore.ttl),
            lastPolledAt: nil
        )
        try pendingStore.save(record)
        let requestCount = LockedCounter()
        CodexiOSURLProtocolStub.handler = { request in
            requestCount.increment()
            return Self.response(for: request, status: 429, headers: ["Retry-After": "120"])
        }
        let coordinator = CodexiOSCredentialCoordinator()
        let first = makeService(backend: backend, coordinator: coordinator)

        do {
            _ = try await first.pollSignIn(flowID: record.flowID)
            XCTFail("Expected rate-limit failure")
        } catch {
            // The pending record must survive a transient response.
        }
        let persisted = try XCTUnwrap(try pendingStore.load())
        XCTAssertGreaterThan(persisted.nextPollAt ?? .distantPast, Date().addingTimeInterval(115))

        let second = makeService(backend: backend, coordinator: coordinator)
        let result = try await second.pollSignIn(flowID: record.flowID)
        guard case .pending(let message) = result else {
            return XCTFail("Expected locally throttled pending result")
        }
        XCTAssertTrue(message.contains("Check again in"))
        XCTAssertEqual(requestCount.value, 1)
    }

    func testBeginSignInSavesTheCodeWithALimitedInterval() async throws {
        let backend = InMemorySecureDataStore()
        let requests = LockedRecorder<URLRequest>()
        CodexiOSURLProtocolStub.handler = { request in
            requests.append(request)
            return Self.response(for: request, status: 200, data: Data(
                #"{"device_auth_id":"device-auth","user_code":"ABCD-1234","interval":"120"}"#.utf8
            ))
        }

        let start = try await makeService(backend: backend).beginSignIn()

        let request = try XCTUnwrap(requests.values.first)
        XCTAssertEqual(request.url?.path, "/api/accounts/deviceauth/usercode")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(try Self.jsonFields(of: request), ["client_id": "app_EMoamEEZ73f0CkXaXp7hrann"])
        let saved = try XCTUnwrap(try CodexiOSPendingAuthStore(backend: backend).load())
        XCTAssertEqual(saved.deviceAuthStart, start)
        XCTAssertEqual(start.userCode, "ABCD-1234")
        XCTAssertEqual(saved.deviceAuthID, "device-auth")
        XCTAssertEqual(saved.interval, 30)
    }

    func testARefusedSignInStartDoesNotClaimAnExpiredSignIn() async throws {
        for status in [401, 403] {
            CodexiOSURLProtocolStub.handler = { request in Self.response(for: request, status: status) }
            do {
                _ = try await makeService(backend: InMemorySecureDataStore()).beginSignIn()
                XCTFail("Expected a refusal for \(status)")
            } catch {
                XCTAssertEqual(
                    error.localizedDescription,
                    "OpenAI refused to start the sign-in. Check your network or VPN and try again."
                )
            }
        }
    }

    func testDevicePollKeepsTheCodeWhileApprovalIsMissing() async throws {
        for status in [403, 404] {
            let backend = InMemorySecureDataStore()
            let pendingStore = CodexiOSPendingAuthStore(backend: backend)
            let record = makePendingRecord()
            try pendingStore.save(record)
            CodexiOSURLProtocolStub.handler = { request in Self.response(for: request, status: status) }

            let result = try await makeService(backend: backend).pollSignIn(flowID: record.flowID)

            XCTAssertEqual(result, .pending("Still waiting. Finish in Safari, then check again."), "\(status)")
            let saved = try XCTUnwrap(try pendingStore.load())
            XCTAssertEqual(saved.userCode, record.userCode)
            XCTAssertNil(saved.approved)
        }
    }

    func testDevicePollEndsTheFlowWhenTheCodeIsRejected() async throws {
        let backend = InMemorySecureDataStore()
        let pendingStore = CodexiOSPendingAuthStore(backend: backend)
        let record = makePendingRecord()
        try pendingStore.save(record)
        CodexiOSURLProtocolStub.handler = { request in Self.response(for: request, status: 400) }

        do {
            _ = try await makeService(backend: backend).pollSignIn(flowID: record.flowID)
            XCTFail("Expected the rejected code to end the flow")
        } catch {
            XCTAssertNil(try pendingStore.load())
        }
    }

    func testCodeThatExpiresDuringACheckIsReportedAsExpired() async throws {
        for status in [403, 429] {
            let backend = InMemorySecureDataStore()
            let pendingStore = CodexiOSPendingAuthStore(backend: backend)
            let record = makePendingRecord()
            let expired = makePendingRecord(now: Date().addingTimeInterval(-2 * CodexiOSPendingAuthStore.ttl))
            try pendingStore.save(record)
            CodexiOSURLProtocolStub.handler = { request in
                try pendingStore.save(expired)
                return Self.response(for: request, status: status)
            }

            do {
                _ = try await makeService(backend: backend).pollSignIn(flowID: record.flowID)
                XCTFail("Expected an expired code for \(status)")
            } catch {
                XCTAssertEqual(error as? CodexiOSError, .signInExpired)
            }
        }
    }

    func testDelayedCheckOfAnApprovedCodeSaysThatItIsApproved() async throws {
        let backend = InMemorySecureDataStore()
        let record = makePendingRecord()
        try CodexiOSPendingAuthStore(backend: backend).save(record)
        CodexiOSURLProtocolStub.handler = { request in
            request.url?.path == "/oauth/token"
                ? Self.response(for: request, status: 503, headers: ["Retry-After": "120"])
                : Self.response(for: request, status: 200, data: Self.approvedPayload)
        }
        let service = makeService(backend: backend)

        do {
            _ = try await service.pollSignIn(flowID: record.flowID)
            XCTFail("Expected the exchange to fail")
        } catch {
            // The approval stays saved for the next check.
        }
        let result = try await service.pollSignIn(flowID: record.flowID)

        guard case .pending(let message) = result else {
            return XCTFail("Expected a delayed check, got \(result)")
        }
        XCTAssertTrue(message.hasPrefix("Approved. Check again in "), message)
    }

    func testCancelDuringAnExchangeLeavesNoSignIn() async throws {
        try await checkCancelDuringAnExchange(byAnotherService: false)
    }

    func testPendingSignInIsRecoveredUntilTokensExist() async throws {
        let backend = InMemorySecureDataStore()
        let pendingStore = CodexiOSPendingAuthStore(backend: backend)
        let record = makePendingRecord()
        try pendingStore.save(record)

        let recovered = try await makeService(backend: backend).recoverPendingSignIn()
        XCTAssertEqual(recovered, record.deviceAuthStart)

        try CodexiOSTokenStore(backend: backend).save(makeTokens())
        let afterSignIn = try await makeService(backend: backend).recoverPendingSignIn()
        XCTAssertNil(afterSignIn)
        XCTAssertNil(try pendingStore.load())
    }

    /// Holds the revocation until the cancelled check has ended, and returns once nothing is left to send.
    private func checkCancelDuringAnExchange(byAnotherService: Bool) async throws {
        let backend = InMemorySecureDataStore()
        let tokenStore = CodexiOSTokenStore(backend: backend)
        let pendingStore = CodexiOSPendingAuthStore(backend: backend)
        let record = makePendingRecord()
        try pendingStore.save(record)
        let flowID = record.flowID
        let coordinator = CodexiOSCredentialCoordinator()
        let exchangeStarted = expectation(description: "exchange started")
        let revoked = expectation(description: "new token revoked")
        let sessionEnded = expectation(description: "no request left")
        let revokedTokens = LockedRecorder<String?>()
        let exchangeGate = DispatchSemaphore(value: 0)
        let revocationGate = DispatchSemaphore(value: 0)
        CodexiOSURLProtocolStub.handler = { request in
            switch request.url?.path {
            case "/oauth/token":
                exchangeStarted.fulfill()
                _ = exchangeGate.wait(timeout: .now() + 5)
                return Self.response(for: request, status: 200, data: Self.tokenPayload)
            case "/oauth/revoke":
                _ = revocationGate.wait(timeout: .now() + 5)
                revokedTokens.append(try Self.jsonFields(of: request)["token"])
                revoked.fulfill()
                return Self.response(for: request, status: 200)
            default:
                return Self.response(for: request, status: 200, data: Self.approvedPayload)
            }
        }
        let session = makeSession(delegate: SessionEndObserver { sessionEnded.fulfill() })
        let service = makeService(backend: backend, coordinator: coordinator, session: session)
        let canceller = byAnotherService
            ? makeService(backend: backend, coordinator: coordinator, session: session)
            : service

        let check = Task { @Sendable in try await service.pollSignIn(flowID: flowID) }
        await fulfillment(of: [exchangeStarted], timeout: 2)
        try await canceller.cancelSignIn()
        exchangeGate.signal()

        do {
            _ = try await check.value
            XCTFail("Expected the cancelled sign-in to end")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(revokedTokens.values, [], "The cancelled check does not wait for the revocation.")
        revocationGate.signal()
        await fulfillment(of: [revoked], timeout: 2)
        XCTAssertEqual(revokedTokens.values, ["new-refresh"])
        // The next test replaces the shared handler, so this session must have nothing left to send by then.
        session.finishTasksAndInvalidate()
        await fulfillment(of: [sessionEnded], timeout: 2)
        XCTAssertEqual(revokedTokens.values, ["new-refresh"])
        XCTAssertNil(try tokenStore.load())
        XCTAssertNil(try pendingStore.load())
    }

    private func makeSession(delegate: (any URLSessionDelegate)? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CodexiOSURLProtocolStub.self]
        configuration.timeoutIntervalForRequest = CodexiOSService.requestTimeout
        configuration.timeoutIntervalForResource = CodexiOSService.resourceTimeout
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private func makeService(
        backend: any CodexiOSSecureDataStoring,
        coordinator: CodexiOSCredentialCoordinator = CodexiOSCredentialCoordinator(),
        session: URLSession? = nil
    ) -> CodexiOSService {
        CodexiOSService(
            session: session ?? makeSession(),
            keychain: CodexiOSTokenStore(backend: backend),
            pendingStore: CodexiOSPendingAuthStore(backend: backend),
            credentialCoordinator: coordinator,
            expiryMarker: CodexiOSSignInExpiryMarker(suiteName: defaultsSuite)
        )
    }

    private func makeTokens(
        refreshToken: String = "refresh-token",
        expiresAt: Date = Date().addingTimeInterval(3_600),
        email: String? = nil,
        accountID: String? = nil,
        planType: String? = nil
    ) -> CodexiOSTokens {
        CodexiOSTokens(
            idToken: "header.payload.signature",
            accessToken: "access-token",
            refreshToken: refreshToken,
            createdAt: Date(),
            expiresAt: expiresAt,
            email: email,
            accountID: accountID,
            planType: planType
        )
    }

    private func makePendingRecord(now: Date = Date()) -> CodexiOSPendingAuthRecord {
        CodexiOSPendingAuthRecord(
            flowID: String(repeating: "f", count: 43),
            userCode: "ABCD-1234",
            deviceAuthID: "device-auth",
            interval: 1,
            createdAt: now,
            expiresAt: now.addingTimeInterval(CodexiOSPendingAuthStore.ttl),
            lastPolledAt: nil
        )
    }

    private static let approvedPayload = Data(
        #"{"authorization_code":"approved-code","code_verifier":"approved-verifier"}"#.utf8
    )

    private static let tokenPayload = Data(
        #"{"id_token":"header.payload.signature","access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}"#.utf8
    )

    /// A decodable ID token of an invented person.
    private static let accountIDToken: String = {
        let claims = #"{"email":"person@example.invalid","https://api.openai.com/auth":{"chatgpt_account_id":"account-1","chatgpt_plan_type":"plus"}}"#
        return "header.\(Data(claims.utf8).base64EncodedString()).signature"
    }()

    private static func formFields(of request: URLRequest) -> [String: String] {
        var components = URLComponents()
        components.percentEncodedQuery = CodexiOSPushRegistrationTests.bodyData(from: request)
            .map { String(decoding: $0, as: UTF8.self) }
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private static func jsonFields(of request: URLRequest) throws -> [String: String] {
        let body = try XCTUnwrap(CodexiOSPushRegistrationTests.bodyData(from: request))
        return try JSONDecoder().decode([String: String].self, from: body)
    }

    private static let usagePayload = Data(
        #"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":13,"limit_window_seconds":18000},"secondary_window":{"used_percent":70,"limit_window_seconds":604800}}}"#.utf8
    )

    private static func response(
        for request: URLRequest,
        status: Int,
        headers: [String: String] = [:],
        data: Data = Data()
    ) -> (HTTPURLResponse, Data) {
        (
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!,
            data
        )
    }
}

final class CodexiOSURLProtocolStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else {
                throw URLError(.unsupportedURL)
            }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// Runs the steps of one task and calls `onWait` the first time that none is left to run. The task then waits for
/// work that runs elsewhere, such as a request of another service that it has joined.
private final class WaitingCallerExecutor: TaskExecutor, @unchecked Sendable {
    private let queue = DispatchQueue(label: "CodexiOSServiceTests.waiting-caller")
    private let lock = NSLock()
    private var unfinishedSteps = 0
    /// Steps that wait for `release`. Nil while the task runs freely.
    private var heldSteps: [UnownedJob]?
    private var onWait: (@Sendable () -> Void)?

    init(onWait: @escaping @Sendable () -> Void) {
        self.onWait = onWait
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let step = UnownedJob(job)
        let isHeld = lock.withLock { () -> Bool in
            unfinishedSteps += 1
            heldSteps?.append(step)
            return heldSteps != nil
        }
        if isHeld == false { run(step) }
    }

    func hold() {
        lock.withLock { heldSteps = [] }
    }

    func release() {
        let steps = lock.withLock { () -> [UnownedJob] in
            defer { heldSteps = nil }
            return heldSteps ?? []
        }
        steps.forEach(run)
    }

    private func run(_ step: UnownedJob) {
        queue.async { [self] in
            step.runSynchronously(on: asUnownedTaskExecutor())
            let report = lock.withLock { () -> (@Sendable () -> Void)? in
                unfinishedSteps -= 1
                guard unfinishedSteps == 0 else { return nil }
                defer { onWait = nil }
                return onWait
            }
            report?()
        }
    }
}

/// A disposable store that keeps its items in a folder, so that a new instance reads what an earlier one saved.
private struct FileSecureDataStore: CodexiOSSecureDataStoring {
    let folder: URL

    func load(service: String, account: String) throws -> Data? {
        let file = file(service: service, account: account)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    func save(
        _ data: Data,
        service: String,
        account: String,
        accessibility: CodexiOSSecureAccessibility
    ) throws {
        try data.write(to: file(service: service, account: account), options: .atomic)
    }

    func remove(service: String, account: String) throws {
        let file = file(service: service, account: account)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    private func file(service: String, account: String) -> URL {
        folder.appendingPathComponent("\(service).\(account)")
    }
}

private final class SessionEndObserver: NSObject, URLSessionDelegate {
    private let onEnd: @Sendable () -> Void

    init(onEnd: @escaping @Sendable () -> Void) {
        self.onEnd = onEnd
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: (any Error)?) {
        onEnd()
    }
}

final class LockedRecorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Value] = []

    func append(_ value: Value) {
        lock.withLock { recorded.append(value) }
    }

    var values: [Value] {
        lock.withLock { recorded }
    }
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}
