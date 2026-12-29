import Foundation
import Testing
@testable import CodexMeterCore

struct OpenAIAPIClientTests {
    @Test func standardValidationIsReadOnlyAndHostPinned() async throws {
        let client = OpenAIAPIClient { request in
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/models")
            #expect(request.httpMethod == "GET")
            #expect(request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-fixture")
            return (Data(#"{"data":[{"id":"example"}]}"#.utf8), Self.response(request))
        }
        try await client.validate(key: "sk-test-fixture")
    }
    @Test func wrongProviderKeyCannotReachTransport() async {
        let client = OpenAIAPIClient { _ in
            Issue.record("A different provider’s secret reached OpenAI")
            throw OpenAIAPIError.unavailable
        }
        await #expect(throws: OpenAIAPIError.self) { try await client.validate(key: "sk-ant-api03-fixture") }
    }
    @Test func invalidKeyCannotReachTransport() async {
        let client = OpenAIAPIClient { _ in
            Issue.record("A malformed key reached the transport")
            throw OpenAIAPIError.unavailable
        }
        await #expect(throws: OpenAIAPIError.self) { try await client.validate(key: "fixture\r\nInjected: value") }
    }
    @Test func providerBodyAndTransportErrorsNeverAppearInErrors() async {
        let client = OpenAIAPIClient { request in
            (Data("secret fixture credential".utf8), Self.response(request, status: 401))
        }
        do { try await client.validate(key: "sk-test-fixture"); Issue.record("Expected rejection") }
        catch { #expect(error.localizedDescription == "OpenAI rejected this key. Check or replace it.") }
        let network = OpenAIAPIClient { _ in throw NSError(domain: "secret fixture credential", code: 1) }
        do { try await network.validate(key: "sk-test-fixture"); Issue.record("Expected rejection") }
        catch { #expect(!error.localizedDescription.contains("secret")) }
    }
    @Test func crossHostResponseIsRejected() async {
        let client = OpenAIAPIClient { _ in
            (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: URL(string: "https://other.example/v1/models")!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: OpenAIAPIError.self) { try await client.validate(key: "sk-test-fixture") }
    }
    @Test func adminReportUsesHourBucketsAndDecimalCurrency() async throws {
        let client = OpenAIAPIClient { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            #expect(request.httpMethod == "GET")
            #expect(items.contains { $0.name == "start_time" && Int($0.value!) != nil })
            let body: String
            if request.url!.path.contains("usage") {
                #expect(items.contains(URLQueryItem(name: "bucket_width", value: "1h")))
                #expect(items.contains(URLQueryItem(name: "group_by", value: "model")))
                body = #"{"data":[{"results":[{"input_tokens":100,"input_cached_tokens":40,"output_tokens":25,"num_model_requests":2,"model":"example"}]}],"has_more":false,"next_page":null}"#
            } else {
                #expect(request.url!.path == "/v1/organization/costs")
                #expect(items.contains(URLQueryItem(name: "bucket_width", value: "1d")))
                body = #"{"data":[{"results":[{"amount":{"value":0.1,"currency":"usd"}},{"amount":{"value":0.2,"currency":"usd"}}]}],"has_more":false,"next_page":null}"#
            }
            return (Data(body.utf8), Self.response(request))
        }
        let report = try await client.report(key: "sk-test-fixture", now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(report.usage.inputTokens == 100)
        #expect(report.usage.cachedInputTokens == 40)
        #expect(report.usage.outputTokens == 25)
        #expect(report.usage.requests == 2)
        #expect(report.usage.byModel == ["example": 2])
        #expect(report.costsByCurrency == ["USD": Decimal(string: "0.3")!])
        #expect(report.costStart <= report.usageStart)
        #expect(report.end.timeIntervalSince(report.usageStart) == 86_400)
    }
    @Test func reportAsksForTheSamePeriodThatItNames() async throws {
        let sent = RequestLog()
        let client = OpenAIAPIClient { request in
            await sent.append(request)
            return (Data(#"{"data":[],"has_more":false}"#.utf8), Self.response(request))
        }
        let report = try await client.report(key: "sk-test-fixture", now: Date(timeIntervalSince1970: 1_800_000_000))
        let requests = await sent.requests
        #expect(requests.map { $0.url!.path } == ["/v1/organization/usage/completions", "/v1/organization/costs"])
        // Usage covers the last 24 hours, and costs start with the UTC day in which those hours begin.
        #expect(requests.map { Self.values("bucket_width", in: $0) } == [["1h"], ["1d"]])
        #expect(requests.map { Self.values("start_time", in: $0) } == [["1799913600"], ["1799884800"]])
        #expect(requests.map { Self.values("end_time", in: $0) } == [["1800000000"], ["1800000000"]])
        #expect(report.usageStart == Date(timeIntervalSince1970: 1_799_913_600))
        #expect(report.costStart == Date(timeIntervalSince1970: 1_799_884_800))
        #expect(report.end == Date(timeIntervalSince1970: 1_800_000_000))
    }
    @Test func missingOrEmptyPaginationCursorFailsOnTheFirstRequest() async {
        for paging in [#""has_more":true"#, #""has_more":true,"next_page":null"#, #""has_more":true,"next_page":"""#] {
            let sent = RequestLog()
            let client = OpenAIAPIClient { request in
                await sent.append(request)
                return (Data("{\"data\":[],\(paging)}".utf8), Self.response(request))
            }
            await #expect(throws: OpenAIAPIError.malformedResponse) { try await client.report(key: "sk-test-fixture") }
            #expect(await sent.requests.count == 1)
        }
    }
    @Test func repeatedPaginationCursorFailsOnTheSecondRequest() async {
        let sent = RequestLog()
        let client = OpenAIAPIClient { request in
            await sent.append(request)
            return (Data(#"{"data":[],"has_more":true,"next_page":"repeated"}"#.utf8), Self.response(request))
        }
        await #expect(throws: OpenAIAPIError.malformedResponse) { try await client.report(key: "sk-test-fixture") }
        #expect(await sent.requests.count == 2)
    }
    @Test func endlessUniquePaginationCursorsStopAtTheLimit() async {
        let sent = RequestLog()
        let client = OpenAIAPIClient { request in
            await sent.append(request)
            let next = await sent.requests.count
            return (Data("{\"data\":[],\"has_more\":true,\"next_page\":\"page-\(next)\"}".utf8), Self.response(request))
        }
        await #expect(throws: OpenAIAPIError.paginationLimit) { try await client.report(key: "sk-test-fixture") }
        #expect(await sent.requests.count == 10)
    }
    @Test func reportAddsUpEveryPage() async throws {
        let client = OpenAIAPIClient { request in
            let isUsage = request.url!.path.contains("usage")
            let isLast = Self.values("page", in: request) == ["second"]
            let results = switch (isUsage, isLast) {
            case (true, false): #"{"input_tokens":100,"input_cached_tokens":40,"output_tokens":25,"num_model_requests":2,"model":"first"},{"input_tokens":10,"input_cached_tokens":4,"output_tokens":5,"num_model_requests":1,"model":"shared"}"#
            case (true, true): #"{"input_tokens":3000,"output_tokens":700,"num_model_requests":16,"model":"shared"},{"input_tokens":200,"input_cached_tokens":8,"output_tokens":60,"num_model_requests":32,"model":"last"}"#
            case (false, false): #"{"amount":{"value":2.5,"currency":"usd"}}"#
            case (false, true): #"{"amount":{"value":-0.75,"currency":"usd"}},{"amount":{"value":4,"currency":"eur"}}"#
            }
            let paging = isLast ? #""has_more":false"# : #""has_more":true,"next_page":"second""#
            return (Data("{\"data\":[{\"results\":[\(results)]}],\(paging)}".utf8), Self.response(request))
        }
        let report = try await client.report(key: "sk-test-fixture", now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(report.usage.inputTokens == 3_310)
        #expect(report.usage.outputTokens == 790)
        #expect(report.usage.requests == 51)
        #expect(report.usage.byModel == ["first": 2, "shared": 17, "last": 32])
        // One row on the last page leaves out its cached tokens, so the total covers three rows of four.
        #expect(report.usage.cachedInputTokens == 52)
        #expect(report.usage.cachedInputCoverage == .partial(reported: 3, of: 4))
        #expect(report.costsByCurrency == ["USD": Decimal(string: "1.75")!, "EUR": 4])
    }
    @Test func answerAfterACancellationIsNotReturned() async {
        // The transport ignores the cancellation and completes, on the only page of a check and on the last page of a report.
        let validation = OpenAIAPIClient { request in
            withUnsafeCurrentTask { $0?.cancel() }
            return (Data(#"{"data":[]}"#.utf8), Self.response(request))
        }
        await #expect(throws: CancellationError.self) { try await Task { try await validation.validate(key: "sk-test-fixture") }.value }
        let report = OpenAIAPIClient { request in
            if request.url!.path.contains("costs") { withUnsafeCurrentTask { $0?.cancel() } }
            return (Data(#"{"data":[],"has_more":false}"#.utf8), Self.response(request))
        }
        await #expect(throws: CancellationError.self) { try await Task { try await report.report(key: "sk-test-fixture") }.value }
    }
    @Test func cancellationBetweenPagesStopsTheReport() async {
        let sent = RequestLog()
        let client = OpenAIAPIClient { request in
            await sent.append(request)
            withUnsafeCurrentTask { $0?.cancel() }
            return (Data(#"{"data":[],"has_more":true,"next_page":"second"}"#.utf8), Self.response(request))
        }
        await #expect(throws: CancellationError.self) { try await Task { try await client.report(key: "sk-test-fixture") }.value }
        #expect(await sent.requests.count == 1)
    }
    @Test func cancelledTransportErrorStaysACancellation() async {
        let cancelled = OpenAIAPIClient { _ in throw URLError(.cancelled) }
        await #expect(throws: CancellationError.self) { try await cancelled.validate(key: "sk-test-fixture") }
        // Any other failure of a cancelled check is a consequence of the cancellation too.
        let interrupted = OpenAIAPIClient { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            throw URLError(.networkConnectionLost)
        }
        await #expect(throws: CancellationError.self) { try await Task { try await interrupted.validate(key: "sk-test-fixture") }.value }
    }
    @Test func offlineTransportErrorStaysUnavailable() async {
        let client = OpenAIAPIClient { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: OpenAIAPIError.unavailable) { try await client.validate(key: "sk-test-fixture") }
    }
    @Test func reportSkipsEmptyBucketsAndKeepsPartialCountersAndCostAdjustments() async throws {
        let client = OpenAIAPIClient { request in
            let body = request.url!.path.contains("usage")
                ? #"""
                {"data":[{"results":[]},
                  {"results":[{"input_tokens":3,"output_tokens":2,"num_model_requests":1}]},
                  {"results":[{"input_tokens":6,"output_tokens":4,"input_cached_tokens":0,"num_model_requests":2,"model":"m"}]}],
                 "has_more":false}
                """#
                : #"""
                {"data":[{"results":[{"amount":{"currency":"usd","value":2}}]},
                  {"results":[]},
                  {"results":[{"amount":{"currency":"EUR","value":4}},{"amount":{"currency":"USD","value":-1}}]}],
                 "has_more":false}
                """#
            return (Data(body.utf8), Self.response(request))
        }
        let report = try await client.report(key: "sk-test-fixture", now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(report.usage.byModel == ["Unspecified": 1, "m": 2])
        #expect(report.usage.inputTokens == 9)
        #expect(report.usage.outputTokens == 6)
        #expect(report.usage.cachedInputCoverage == .partial(reported: 1, of: 2))
        #expect(report.costsByCurrency == ["USD": 1, "EUR": 4])
    }

    @Test func pageMarkerWithAPlusSignIsEscaped() async throws {
        let client = OpenAIAPIClient { request in
            let query = request.url!.query(percentEncoded: true)!
            #expect(!query.contains("+"))
            let isLast = query.contains("page=a%2Bb")
            let paging = isLast ? #""has_more":false"# : #""has_more":true,"next_page":"a+b""#
            return (Data("{\"data\":[],\(paging)}".utf8), Self.response(request))
        }
        _ = try await client.report(key: "sk-test-fixture")
    }
    @Test func removedEndpointIsNotReportedAsAConnectionProblem() async {
        let expectations: [(Int, OpenAIAPIError)] = [(404, .endpointChanged), (410, .endpointChanged), (500, .unavailable)]
        for (status, expected) in expectations {
            let client = OpenAIAPIClient { request in (Data(), Self.response(request, status: status)) }
            await #expect(throws: expected) { try await client.balance(key: "sess-test-fixture", allowUnofficial: true) }
        }
    }
    @Test func integerOverflowIsRejected() async {
        let client = OpenAIAPIClient { request in
            let body = request.url!.path.contains("usage") ? #"{"data":[{"results":[{"input_tokens":9223372036854775807,"output_tokens":0,"num_model_requests":0},{"input_tokens":1,"output_tokens":0,"num_model_requests":0}]}],"has_more":false}"# : #"{"data":[],"has_more":false}"#
            return (Data(body.utf8), Self.response(request))
        }
        await #expect(throws: OpenAIAPIError.self) { try await client.report(key: "sk-test-fixture") }
    }
    @Test func sessionCannotBeSentToModelsOrAdminReporting() async {
        let client = OpenAIAPIClient { _ in
            Issue.record("Billing token reached a public API")
            throw OpenAIAPIError.unavailable
        }
        await #expect(throws: OpenAIAPIError.self) { try await client.validate(key: "sess-test-fixture") }
        await #expect(throws: OpenAIAPIError.self) { try await client.report(key: "sess-test-fixture") }
    }
    @Test func billingCredentialRequiresSessionSyntax() throws {
        try OpenAIAPIClient.validateCredential("sess-test-fixture", kind: .billingSession)
        #expect(throws: OpenAIAPIError.self) { try OpenAIAPIClient.validateCredential("sk-test-fixture", kind: .billingSession) }
    }
    @Test func existingCredentialWithoutOrganizationDecodesWithoutChangingScope() throws {
        let credential = try JSONDecoder().decode(OpenAIAPICredential.self, from: Data(#"{"key":"sk-test-fixture","kind":"regular"}"#.utf8))
        #expect(credential.organizationID == nil)
    }
    @Test func obsoleteStoredCredentialRemainsDecodableForRemoval() throws {
        let credential = try JSONDecoder().decode(OpenAIAPICredential.self, from: Data(#"{"key":"sess-test-fixture","kind":"billingSession","organizationID":"org-test"}"#.utf8))
        #expect(credential.kind == .billingSession)
        #expect(credential.organizationID == "org-test")
    }
    @Test func unofficialBalanceIsDeniedByDefaultBeforeTransport() async {
        let client = OpenAIAPIClient { _ in
            Issue.record("Unofficial balance reached transport without consent")
            throw OpenAIAPIError.unavailable
        }
        await #expect(throws: OpenAIAPIError.unofficialAccessDisabled) { try await client.balance(key: "sess-test-fixture") }
        await #expect(throws: OpenAIAPIError.unofficialAccessDisabled) { try await client.balance(key: "sk-test-fixture", allowUnofficial: false) }
    }
    @Test func enabledBalancePreservesDecimalAndSelectedOrganization() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let client = OpenAIAPIClient { request in
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/dashboard/billing/credit_grants")
            #expect(request.httpMethod == "GET" && request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sess-test-fixture")
            #expect(request.value(forHTTPHeaderField: "OpenAI-Organization") == "org-selected")
            return (Data(#"{"total_available":2.00017}"#.utf8), Self.response(request))
        }
        let balance = try await client.balance(key: "sess-test-fixture", organizationID: "org-selected", now: now, allowUnofficial: true)
        #expect(balance.remainingUSD == Decimal(string: "2.00017"))
        #expect(balance.fetchedAt == now)
    }
    @Test func unknownBalanceDoesNotBecomeZeroOrCostEstimate() async {
        let client = OpenAIAPIClient { request in
            (Data(#"{"total_granted":10,"total_used":8}"#.utf8), Self.response(request))
        }
        await #expect(throws: OpenAIAPIError.malformedResponse) { try await client.balance(key: "sk-test-fixture", allowUnofficial: true) }
    }
    @Test func zeroAndNegativeReportedBalancesArePreserved() async throws {
        for dollars in ["0", "-0.25"] {
            let client = OpenAIAPIClient { request in
                (Data("{\"total_available\":\(dollars)}".utf8), Self.response(request))
            }
            #expect(try await client.balance(key: "sk-test-fixture", allowUnofficial: true).remainingUSD == Decimal(string: dollars))
        }
    }
    @Test func onlyAReportedZeroGrantMeansNoPrepaidCredits() async throws {
        let bodies: [(String, Bool)] = [
            (#"{"total_available":0,"total_granted":0}"#, true),
            (#"{"total_available":0,"total_granted":10}"#, false),
            (#"{"total_available":0}"#, false),
            (#"{"total_available":0,"total_granted":null}"#, false),
            (#"{"total_available":0,"total_granted":"unknown"}"#, false),
            (#"{"total_available":-0.25,"total_granted":0}"#, false)
        ]
        for (body, expected) in bodies {
            let client = OpenAIAPIClient { request in (Data(body.utf8), Self.response(request)) }
            #expect(try await client.balance(key: "sess-test-fixture", allowUnofficial: true).hasNoPrepaidCredits == expected)
        }
    }
    @Test func invalidBillingScopeIsRejectedBeforeTransport() async {
        let client = OpenAIAPIClient { _ in
            Issue.record("Malformed organization reached transport")
            throw OpenAIAPIError.unavailable
        }
        await #expect(throws: OpenAIAPIError.invalidKey) { try await client.balance(key: "sess-test-fixture", organizationID: "org-test\r\nInjected: value", allowUnofficial: true) }
    }

    private static func values(_ name: String, in request: URLRequest) -> [String?] {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.filter { $0.name == name }.map(\.value)
    }
    private static func response(_ request: URLRequest, status: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}

private actor RequestLog {
    private(set) var requests: [URLRequest] = []
    func append(_ request: URLRequest) { requests.append(request) }
}
