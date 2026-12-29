#if os(macOS)
import Foundation
import XCTest
@testable import CodexMeterCore

/// Compares the Mac sign-in with the answers of the Rust helper that it replaced. The answers were
/// recorded from that helper (f8c063d) against a local stand-in server with made-up accounts.
/// Each difference that is meant is listed by name, so that a new one fails and a gone one does too.
final class CodexMacHelperParityTests: XCTestCase {
    private var harness = MacSignInHarness()
    private var recording: [String: Any] = [:]
    private var folders: [URL] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        harness = MacSignInHarness()
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/mac-helper-replies.json")
        let text = Self.withTokens(try String(contentsOf: file, encoding: .utf8))
        recording = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    override func tearDown() {
        harness.cleanUp()
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    func testQuotaRepliesGiveTheReadingOfTheHelper() async throws {
        // The helper refused a whole reply for one odd field. The shared mapper leaves out the field.
        let readable = [
            "fraction percent", "text percent", "missing percent", "missing reset_at", "missing duration",
            "credits number balance", "plan None"
        ]
        // The helper knew these plans not at all and showed the plan of the last renewal instead.
        let named = ["guest", "hc", "k12", "free_workspace", "quorum", "something_new"].map { "plan \($0)" }

        // Without a reset time the shared mapper counts from the seconds that are left, which the helper ignored.
        let timed = ["reset zero", "reset negative"]

        // With one window left out, the shared mapper also forbids to guess the period of the other one.
        // The periods that the app shows stay the same.
        let guarded = ["negative percent"]

        var different: [String] = []
        for entry in try entries("usage") + entries("status") {
            let name = try XCTUnwrap(entry["name"] as? String)
            let session = try importedSession(try object(recording["auth_json"]))
            MacAccountURLProtocolStub.handler = Self.reply(entry)
            let new = try await session.fetchSnapshot()
            let old = try old(entry)
            if summary(new) != summary(old) { different.append(name) }
            if guarded.contains(name) {
                XCTAssertEqual(
                    String(describing: new.snapshot?.codexLimit?.resolvedPeriods),
                    String(describing: old.snapshot?.codexLimit?.resolvedPeriods), name
                )
            }
            if readable.contains(name) { XCTAssertNotNil(new.snapshot, name) }
        }
        XCTAssertEqual(different.sorted(), (readable + named + timed + guarded).sorted())
    }

    func testASignInWrittenByTheHelperKeepsItsAccount() async throws {
        // The helper ignored an account ID outside the claim object, and named a missing plan "Unknown".
        var different: [String] = []
        for entry in try entries("accounts") {
            let name = try XCTUnwrap(entry["name"] as? String)
            let session = try importedSession(try object(entry["auth_json"]))
            MacAccountURLProtocolStub.handler = { _ in .init(status: 200, body: Self.usageWithoutPlan) }
            let response = try await session.fetchSnapshot()
            let new = try XCTUnwrap(response.snapshot, name)
            let old = try XCTUnwrap(try old(entry).snapshot, name)
            XCTAssertEqual(new.account.email, old.account.email, name)
            if new.accountScope != old.accountScope
                || CodexPlanMark.normalized(new.account.planType) != CodexPlanMark.normalized(old.account.planType) {
                different.append(name)
            }
        }
        XCTAssertEqual(different.sorted(), ["no plan", "top level account"])
    }

    func testRenewalsEndAsTheyDidInTheHelper() async throws {
        for entry in try entries("renewal") where entry["status"] != nil {
            let name = try XCTUnwrap(entry["name"] as? String)
            let session = try importedSession(try object(recording["auth_json"]))
            let renewal = Self.reply(entry)
            let quotaRequests = MacLockedValues<Int>()
            MacAccountURLProtocolStub.handler = { request in
                guard request.url?.path == "/backend-api/wham/usage" else { return try renewal(request) }
                quotaRequests.append(1)
                return quotaRequests.values.count == 1
                    ? .init(status: 401, body: "{}") : .init(status: 200, body: Self.usageWithoutPlan)
            }
            let new = try await session.fetchSnapshot()
            let old = try old(entry)
            XCTAssertEqual(new.errorCode, old.errorCode, name)
            XCTAssertEqual(new.errorMessage, old.errorMessage, name)
            XCTAssertEqual(new.authMode, old.authMode, name)
            XCTAssertEqual(new.snapshot?.accountScope, old.snapshot?.accountScope, name)
            XCTAssertEqual(new.snapshot?.limits, old.snapshot?.limits, name)
        }
    }

    /// OpenAI refuses the quota again after the renewal. The helper asked twice as well, and kept the sign-in.
    func testAQuotaRefusedAgainAfterARenewalKeepsTheSignIn() async throws {
        let withoutStatus = try entries("renewal").filter { $0["status"] == nil }
        XCTAssertEqual(withoutStatus.map { $0["name"] as? String }, ["still 401"])
        let refused = try XCTUnwrap(withoutStatus.first)
        let renewed = try XCTUnwrap(entries("renewal").first { $0["name"] as? String == "ok" })
        let session = try importedSession(try object(recording["auth_json"]))
        let renewal = Self.reply(renewed)
        let body = renewed["body"]
        let tokens = try (body as? [String: Any])
            ?? object(JSONSerialization.jsonObject(with: Data(XCTUnwrap(body as? String).utf8)))
        let renewedToken = "Bearer \(try XCTUnwrap(tokens["access_token"] as? String))"
        let paths = MacLockedValues<String>()
        let quotaTokens = MacLockedValues<String>()
        let isRefused = MacLockedValues<Bool>()
        isRefused.append(true)
        MacAccountURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            guard path == "/backend-api/wham/usage" else { return try renewal(request) }
            quotaTokens.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            return isRefused.values.last == true
                ? .init(status: 401, body: "{}") : .init(status: 200, body: Self.usageWithoutPlan)
        }

        let new = try await session.fetchSnapshot()
        let old = try old(refused)
        XCTAssertEqual(paths.values, ["/backend-api/wham/usage", "/oauth/token", "/backend-api/wham/usage"])
        XCTAssertNil(new.snapshot)
        XCTAssertEqual(new.errorCode, old.errorCode)
        XCTAssertEqual(new.errorMessage, old.errorMessage)
        XCTAssertEqual(new.authMode, old.authMode)

        // The next check uses the renewed sign-in of the same account and renews nothing.
        isRefused.append(false)
        let next = try await session.fetchSnapshot()
        XCTAssertEqual(paths.values.count, 4)
        XCTAssertEqual(paths.values.last, "/backend-api/wham/usage")
        XCTAssertEqual(quotaTokens.values.count, 3)
        XCTAssertNotEqual(quotaTokens.values.first, renewedToken)
        XCTAssertEqual(Array(quotaTokens.values.dropFirst()), [renewedToken, renewedToken])
        let snapshot = try XCTUnwrap(next.snapshot)
        let recorded = try XCTUnwrap(self.old(renewed).snapshot)
        XCTAssertEqual(snapshot.accountScope, recorded.accountScope)
        XCTAssertEqual(snapshot.account.email, recorded.account.email)
    }

    func testSignInStepsKeepTheSentencesAndTheFlowOfTheHelper() async throws {
        for entry in try entries("begin") {
            let session = newSession()
            MacAccountURLProtocolStub.handler = Self.reply(entry)
            let message = try object(entry["reply"])["message"] as? String
            do {
                _ = try await session.beginSignIn()
                XCTFail("Expected an error for \(entry["status"] ?? "")")
            } catch {
                XCTAssertEqual(error.localizedDescription, message)
            }
        }
        for step in ["poll", "exchange"] {
            for entry in try entries(step) {
                let name = "\(step) \(entry["status"] ?? "") \(String(describing: entry["body"] ?? "").prefix(40))"
                let session = newSession()
                let flow = try harness.savePending()
                let reply = Self.reply(entry)
                MacAccountURLProtocolStub.handler = { request in
                    step == "exchange" && request.url?.path != "/oauth/token"
                        ? .init(status: 200, body: MacSignInHarness.approved) : try reply(request)
                }
                let answer = try object(entry["reply"])
                do {
                    let result = try await session.pollSignIn(flowID: flow.flowID)
                    XCTAssertEqual(
                        answer["type"] as? String,
                        result.status == .signedIn ? "signedIn" : "deviceAuthPending", name
                    )
                    XCTAssertEqual(result.message, answer["message"] as? String, name)
                } catch {
                    XCTAssertEqual(answer["type"] as? String, "error", name)
                    XCTAssertEqual(error.localizedDescription, answer["message"] as? String, name)
                }
                XCTAssertEqual(try harness.pendingStore.load() != nil, entry["flow_kept"] as? Bool, name)
            }
        }
    }

    // MARK: - Recording

    private static let usageWithoutPlan = """
    {"plan_type":"unknown","rate_limit":{
    "primary_window":{"used_percent":12,"limit_window_seconds":18000,"reset_after_seconds":1200,"reset_at":1798300000},
    "secondary_window":{"used_percent":34,"limit_window_seconds":604800,"reset_after_seconds":3600,"reset_at":1798800000}}}
    """

    /// The file holds the claims of each made-up token in hexadecimal form, and no token.
    private static func withTokens(_ text: String) -> String {
        text.replacing(/claims:([0-9a-f]+)/) { match in
            let digits = Array(match.output.1.utf8)
            let claims = stride(from: 0, to: digits.count, by: 2).compactMap {
                UInt8(String(decoding: digits[$0 ..< $0 + 2], as: UTF8.self), radix: 16)
            }
            let payload = Data(claims).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return "header.\(payload).sig"
        }
    }

    private func entries(_ key: String) throws -> [[String: Any]] {
        let found = try XCTUnwrap(recording[key] as? [[String: Any]])
        XCTAssertFalse(found.isEmpty)
        return found
    }

    private func object(_ value: Any?) throws -> [String: Any] {
        try XCTUnwrap(value as? [String: Any])
    }

    private static func reply(
        _ entry: [String: Any]
    ) -> @Sendable (URLRequest) throws -> MacAccountURLProtocolStub.Reply? {
        let status = entry["status"] as? Int ?? 200
        let body = entry["body"] as? String
            ?? (try? JSONSerialization.data(withJSONObject: entry["body"] ?? [:]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        return { _ in .init(status: status, body: body) }
    }

    /// The app read the helper's reply with this type. The two values that change with each run were left out.
    private func old(_ entry: [String: Any]) throws -> CodexServiceSnapshotResponse {
        var payload = try object(try object(entry["reply"])["payload"])
        if var snapshot = payload["snapshot"] as? [String: Any] {
            snapshot["capturedAt"] = 1_798_290_000
            snapshot["executablePath"] = ""
            payload["snapshot"] = snapshot
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(
            CodexServiceSnapshotResponse.self, from: JSONSerialization.data(withJSONObject: payload)
        )
    }

    /// Everything that the app shows or stores of a reply.
    private func summary(_ response: CodexServiceSnapshotResponse) -> [String] {
        [
            response.authMode?.rawValue ?? "-", response.errorCode?.rawValue ?? "-", response.errorMessage ?? "-",
            response.snapshot?.account.email ?? "-", response.snapshot?.accountScope?.rawValue ?? "-",
            CodexPlanMark.normalized(response.snapshot?.account.planType) ?? "-",
            String(describing: response.snapshot?.limits)
        ]
    }

    private func newSession() -> CodexMacAccountSession {
        harness.cleanUp()
        harness = MacSignInHarness()
        return harness.session()
    }

    /// A session whose only sign-in is the file that the helper wrote.
    private func importedSession(_ signIn: [String: Any]) throws -> CodexMacAccountSession {
        harness.cleanUp()
        harness = MacSignInHarness()
        let folder = URL.temporaryDirectory.appending(path: "parity-\(UUID().uuidString)", directoryHint: .isDirectory)
        folders.append(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: signIn).write(to: folder.appending(path: "auth.json"))
        return harness.session(earlierSignIn: CodexLegacySignInFile(folder: folder))
    }
}
#endif
