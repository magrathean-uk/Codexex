#if os(macOS)
import Foundation
import XCTest
@testable import CodexMeterCore

/// Compares the Mac sign-in with the answers of the Rust helper that it replaced. The answers were
/// recorded from that helper (f8c063d) against a local stand-in server with made-up accounts.
/// Each difference that is meant is listed with its field and its value, so that a new one fails and a gone one does too.
final class CodexMacHelperParityTests: XCTestCase {
    /// The one of the current recording. Each recording gets a new one.
    private var harness: MacSignInHarness?
    private var recording: [String: Any] = [:]
    private var folder: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/mac-helper-replies.json")
        let text = Self.withTokens(try String(contentsOf: file, encoding: .utf8))
        recording = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    override func tearDown() {
        cleanUpRecording()
        super.tearDown()
    }

    func testQuotaRepliesGiveTheReadingOfTheHelper() async throws {
        let usage = try entries("usage")
        let complete = try old(XCTUnwrap(usage.first { $0["name"] as? String == "both" }))
        var names: Set<String> = []
        for entry in try usage + entries("status") {
            let name = try XCTUnwrap(entry["name"] as? String)
            names.insert(name)
            let session = try importedSession(try object(recording["auth_json"]))
            MacAccountURLProtocolStub.handler = Self.reply(entry)
            let new = try await session.fetchSnapshot()
            let old = try old(entry)
            let readAt = new.snapshot?.capturedAt ?? .distantPast
            if let changes = Self.readable(readAt: readAt)[name] {
                XCTAssertEqual(old.errorCode, .invalidReply, name)
                XCTAssertNil(old.snapshot, name)
                try assertDiffers(new, from: complete, onlyIn: changes, name)
            } else if let changes = Self.changed(readAt: readAt)[name] {
                try assertDiffers(new, from: old, onlyIn: changes, name)
            } else {
                XCTAssertEqual(differences(new, old), [], name)
            }
            if name == "negative percent" {
                XCTAssertEqual(
                    new.snapshot?.codexLimit?.resolvedPeriods, old.snapshot?.codexLimit?.resolvedPeriods,
                    "The periods that the app shows stay the same."
                )
            }
        }
        let listed = Set(Self.readable(readAt: .now).keys).union(Self.changed(readAt: .now).keys)
        XCTAssertEqual(listed.subtracting(names), [], "Not in the recording.")
    }

    func testASignInWrittenByTheHelperKeepsItsAccount() async throws {
        // The helper ignored an account ID outside the claim object, and named a missing plan "Unknown".
        var meant: [String: [Field: Any]] = [
            "no plan": [.plan: NSNull()],
            "top level account": [
                .workspace: try XCTUnwrap(CodexAccountScope.workspaceHash(accountID: "account-top"))
            ]
        ]
        for entry in try entries("accounts") {
            let name = try XCTUnwrap(entry["name"] as? String)
            let session = try importedSession(try object(entry["auth_json"]))
            MacAccountURLProtocolStub.handler = { _ in .init(status: 200, body: Self.usageWithoutPlan) }
            let new = try await session.fetchSnapshot()
            let old = try old(entry)
            if let changes = meant.removeValue(forKey: name) {
                try assertDiffers(new, from: old, onlyIn: changes, name)
            } else {
                XCTAssertEqual(differences(new, old), [], name)
            }
        }
        XCTAssertTrue(meant.isEmpty, "Not in the recording: \(meant.keys)")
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
            XCTAssertEqual(differences(new, old), [], name)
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
            let session = newHarness().session()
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
                let harness = newHarness()
                let session = harness.session()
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
        return try Self.decoded(payload)
    }

    /// Ends the previous recording, so that nothing of it reaches the next one.
    private func newHarness() -> MacSignInHarness {
        cleanUpRecording()
        let harness = MacSignInHarness()
        self.harness = harness
        return harness
    }

    private func cleanUpRecording() {
        harness?.cleanUp()
        harness = nil
        XCTAssertNil(MacAccountURLProtocolStub.handler)
        if let folder {
            // The import removes the folder itself when nothing else is left in it.
            try? FileManager.default.removeItem(at: folder)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        }
        folder = nil
    }

    /// A session whose only sign-in is the file that the helper wrote.
    private func importedSession(_ signIn: [String: Any]) throws -> CodexMacAccountSession {
        let harness = newHarness()
        let folder = URL.temporaryDirectory.appending(path: "parity-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: signIn).write(to: folder.appending(path: "auth.json"))
        return harness.session(earlierSignIn: CodexLegacySignInFile(folder: folder))
    }

    // MARK: - Differences

    /// What the app shows or stores of a reply, each with its place in the reply.
    /// The time of the reading and the path are left out, because they change with each run.
    private enum Field: String, CaseIterable {
        case authMode, errorCode, errorMessage, snapshot
        case authType = "snapshot.account.authType"
        case email = "snapshot.account.email"
        case workspace = "snapshot.account.workspaceHash"
        case plan = "snapshot.account.planType"
        case limits = "snapshot.limits"
        case limitID = "snapshot.limits.0.id"
        case limitName = "snapshot.limits.0.rawLimitName"
        case bucket = "snapshot.limits.0.bucket"
        case credits = "snapshot.limits.0.credits"
        case usageBlock = "snapshot.limits.0.usageBlock"
        case windowFallback = "snapshot.limits.0.untaggedWindowFallback"
        case primary = "snapshot.limits.0.primary"
        case primaryPercent = "snapshot.limits.0.primary.usedPercent"
        case primaryDuration = "snapshot.limits.0.primary.windowDurationMinutes"
        case primaryReset = "snapshot.limits.0.primary.resetsAt"
        case secondary = "snapshot.limits.0.secondary"
        case secondaryPercent = "snapshot.limits.0.secondary.usedPercent"
        case secondaryDuration = "snapshot.limits.0.secondary.windowDurationMinutes"
        case secondaryReset = "snapshot.limits.0.secondary.resetsAt"
    }

    /// The helper refused a whole reply for one odd field. The shared mapper reads the rest.
    /// Each case names what is then different from the reading of a complete reply.
    private static func readable(readAt: Date) -> [String: [Field: Any]] {
        [
            "fraction percent": [.primaryPercent: 12.5],
            "text percent": [:],
            "missing percent": [.primary: NSNull(), .windowFallback: "disabled"],
            "missing reset_at": [.primaryReset: readAt.timeIntervalSince1970 + 1_200],
            "missing duration": [.primaryDuration: NSNull()],
            "credits number balance": [.credits: ["hasCredits": true, "unlimited": false, "balance": "9.99"]],
            "plan None": [:]
        ]
    }

    /// Each case names what is different from the reading of the helper.
    private static func changed(readAt: Date) -> [String: [Field: Any]] {
        var changes: [String: [Field: Any]] = [
            // Without a reset time the shared mapper counts from the seconds that are left, which the helper ignored.
            "reset zero": [.primaryReset: readAt.timeIntervalSince1970 + 1_200],
            "reset negative": [.primaryReset: readAt.timeIntervalSince1970 + 1_200],
            // With one window left out, the shared mapper also forbids to guess the period of the other one.
            "negative percent": [.windowFallback: "disabled"]
        ]
        // The helper knew these plans not at all and showed the plan of the last renewal instead.
        for plan in ["guest", "hc", "k12", "free_workspace", "quorum", "something_new"] {
            changes["plan \(plan)"] = [.plan: plan]
        }
        return changes
    }

    /// One wrong value for each field, which no reading in the recording has.
    private static var wrong: [Field: Any] {
        [
            .authMode: NSNull(), .errorCode: "other", .errorMessage: "Changed.", .snapshot: NSNull(),
            .authType: "changed", .email: "changed@example.test", .workspace: NSNull(), .plan: "go",
            .limits: [Any](), .limitID: "changed", .limitName: "Changed", .bucket: "other",
            .credits: ["hasCredits": true, "unlimited": false, "balance": "1"],
            .usageBlock: "spendLimit", .windowFallback: "positional",
            .primary: NSNull(), .primaryPercent: 99, .primaryDuration: 60, .primaryReset: 1_000,
            .secondary: NSNull(), .secondaryPercent: 99, .secondaryDuration: 60, .secondaryReset: 1_000
        ]
    }

    /// `new` has exactly the values of `changes` and otherwise those of `old`. A wrong value in any field is found.
    private func assertDiffers(
        _ new: CodexServiceSnapshotResponse, from old: CodexServiceSnapshotResponse,
        onlyIn changes: [Field: Any], _ name: String
    ) throws {
        let expected = try changing(old, changes)
        XCTAssertEqual(differences(new, expected), [], name)
        XCTAssertTrue(differences(expected, old).isSuperset(of: changes.keys), "\(name): no difference any more")

        for field in Field.allCases {
            // Nothing can be wrong in a window that is left out.
            if new.snapshot?.codexLimit?.primary == nil, field.rawValue.contains(".primary") { continue }
            if new.snapshot?.codexLimit?.secondary == nil, field.rawValue.contains(".secondary") { continue }
            let mutated = try changing(new, [field: try XCTUnwrap(Self.wrong[field])])
            XCTAssertTrue(differences(mutated, expected).contains(field), "\(name): a wrong \(field) is not found")
        }
    }

    private func differences(
        _ new: CodexServiceSnapshotResponse, _ old: CodexServiceSnapshotResponse
    ) -> Set<Field> {
        let (newAccount, oldAccount) = (new.snapshot?.account, old.snapshot?.account)
        let (newLimits, oldLimits) = (new.snapshot?.limits ?? [], old.snapshot?.limits ?? [])
        let (newLimit, oldLimit) = (newLimits.first, oldLimits.first)
        let isEqual: [Field: Bool] = [
            .authMode: new.authMode == old.authMode,
            .errorCode: new.errorCode == old.errorCode,
            .errorMessage: new.errorMessage == old.errorMessage,
            .snapshot: (new.snapshot == nil) == (old.snapshot == nil),
            .authType: newAccount?.authType == oldAccount?.authType,
            .email: newAccount?.email == oldAccount?.email,
            .workspace: newAccount?.workspaceHash == oldAccount?.workspaceHash,
            .plan: CodexPlanMark.normalized(newAccount?.planType) == CodexPlanMark.normalized(oldAccount?.planType),
            .limits: newLimits.count == oldLimits.count && newLimits.dropFirst() == oldLimits.dropFirst(),
            .limitID: newLimit?.id == oldLimit?.id,
            .limitName: newLimit?.rawLimitName == oldLimit?.rawLimitName,
            .bucket: newLimit?.bucket == oldLimit?.bucket,
            .credits: newLimit?.credits == oldLimit?.credits,
            .usageBlock: newLimit?.usageBlock == oldLimit?.usageBlock,
            .windowFallback: newLimit?.untaggedWindowFallback == oldLimit?.untaggedWindowFallback,
            .primary: (newLimit?.primary == nil) == (oldLimit?.primary == nil),
            .primaryPercent: newLimit?.primary?.usedPercent == oldLimit?.primary?.usedPercent,
            .primaryDuration: newLimit?.primary?.windowDurationMinutes == oldLimit?.primary?.windowDurationMinutes,
            .primaryReset: isSameMoment(newLimit?.primary?.resetsAt, oldLimit?.primary?.resetsAt),
            .secondary: (newLimit?.secondary == nil) == (oldLimit?.secondary == nil),
            .secondaryPercent: newLimit?.secondary?.usedPercent == oldLimit?.secondary?.usedPercent,
            .secondaryDuration:
                newLimit?.secondary?.windowDurationMinutes == oldLimit?.secondary?.windowDurationMinutes,
            .secondaryReset: isSameMoment(newLimit?.secondary?.resetsAt, oldLimit?.secondary?.resetsAt)
        ]
        return Set(Field.allCases.filter { isEqual[$0] != true })
    }

    /// A date loses a fraction of a microsecond on its way through JSON.
    private func isSameMoment(_ one: Date?, _ other: Date?) -> Bool {
        guard let one, let other else { return one == other }
        return abs(one.timeIntervalSince(other)) < 0.001
    }

    /// The reply with other values in some fields. `NSNull` stands for a missing value.
    private func changing(
        _ response: CodexServiceSnapshotResponse, _ changes: [Field: Any]
    ) throws -> CodexServiceSnapshotResponse {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var payload = try JSONSerialization.jsonObject(with: encoder.encode(response))
        for (field, value) in changes {
            payload = Self.setting(field.rawValue.split(separator: ".")[...], to: value, in: payload)
        }
        return try Self.decoded(payload)
    }

    private static func setting(_ path: ArraySlice<Substring>, to value: Any, in node: Any?) -> Any {
        guard let key = path.first else { return value }
        if let index = Int(key), var list = node as? [Any] {
            list[index] = setting(path.dropFirst(), to: value, in: list[index])
            return list
        }
        var object = node as? [String: Any] ?? [:]
        object[String(key)] = setting(path.dropFirst(), to: value, in: object[String(key)])
        return object
    }

    private static func decoded(_ payload: Any) throws -> CodexServiceSnapshotResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(
            CodexServiceSnapshotResponse.self, from: JSONSerialization.data(withJSONObject: payload)
        )
    }
}
#endif
