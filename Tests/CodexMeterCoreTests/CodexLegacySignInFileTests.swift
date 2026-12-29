#if os(macOS)
import Foundation
import XCTest
@testable import CodexMeterCore

/// Every file is in a temporary folder and every account is invented.
final class CodexLegacySignInFileTests: XCTestCase {
    private var root = URL.temporaryDirectory
    private var folder = URL.temporaryDirectory
    private var keychain = MacMemoryKeychain()
    /// In whole seconds, as a token holds them.
    private var testStart = Date()

    private let lastRefresh = "2026-12-26T19:08:00.123456789Z"
    private let lastRefreshDate = Date(timeIntervalSince1970: 1_798_312_080.123456789)

    override func setUpWithError() throws {
        try super.setUpWithError()
        testStart = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        root = URL.temporaryDirectory.appending(path: "legacy-\(UUID().uuidString)", directoryHint: .isDirectory)
        folder = root.appending(path: "Helper", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        keychain = MacMemoryKeychain()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testWithoutAFileTheKeychainDecides() throws {
        XCTAssertNil(try store().load())
        try plainStore.save(tokens(refreshToken: "kept", createdAt: Date()))
        XCTAssertEqual(try store().load()?.refreshToken, "kept")
    }

    func testAReadableFileMovesIntoAnEmptyKeychainAndLeavesNothingBehind() throws {
        try writeSignIn(accessToken: accessToken(expiresAt: Date(timeIntervalSince1970: 1_900_000_000)))
        for name in [
            "pending-device-auth.json", ".pending-device-auth.lock",
            "auth.json.lock", "auth.lock",
            ".pending-device-auth.json.abc.tmp", ".auth-123"
        ] {
            try Data("x".utf8).write(to: folder.appending(path: name))
        }

        let loaded = try XCTUnwrap(try store().load())

        XCTAssertEqual(loaded.refreshToken, "file-refresh")
        XCTAssertEqual(loaded.email, "a@example.invalid")
        XCTAssertEqual(loaded.accountID, "workspace-from-tokens", "The stored account ID wins over the claim.")
        XCTAssertEqual(loaded.planType, "plus")
        XCTAssertEqual(loaded.createdAt.timeIntervalSince(lastRefreshDate), 0, accuracy: 0.001)
        XCTAssertEqual(loaded.expiresAt, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(try plainStore.load(), loaded)
        XCTAssertFalse(exists(folder))
    }

    func testAFolderThatHoldsSomethingElseStays() throws {
        try writeSignIn()
        let other = folder.appending(path: "something-else")
        try Data("x".utf8).write(to: other)

        _ = try store().load()

        XCTAssertTrue(exists(other))
        XCTAssertFalse(exists(signInFile))
    }

    func testTheNewerOfFileAndKeychainWins() throws {
        try plainStore.save(tokens(refreshToken: "keychain", createdAt: lastRefreshDate.addingTimeInterval(60)))
        try writeSignIn()
        XCTAssertEqual(try store().load()?.refreshToken, "keychain")
        XCTAssertFalse(exists(signInFile))

        try plainStore.save(tokens(refreshToken: "keychain", createdAt: lastRefreshDate.addingTimeInterval(-60)))
        try writeSignIn()
        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")
        XCTAssertEqual(try plainStore.load()?.refreshToken, "file-refresh")
        XCTAssertFalse(exists(signInFile))
    }

    func testADamagedKeychainSignInIsReplacedByTheFile() throws {
        try keychain.save(
            Data("damaged".utf8), service: CodexMacAccountSession.keychainService,
            account: "chatgpt-tokens", accessibility: .afterFirstUnlockThisDeviceOnly
        )
        try writeSignIn()

        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")
        XCTAssertFalse(exists(signInFile))
    }

    func testAMissingRefreshTimeIsOlderThanAnyKeychainSignIn() throws {
        try writeSignIn(lastRefresh: nil)
        let imported = try XCTUnwrap(try store().load())
        XCTAssertEqual(imported.createdAt, .distantPast)

        try writeSignIn(lastRefresh: nil, refreshToken: "old")
        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")
    }

    func testTheExpiryComesFromTheAccessTokenThenFromTheRefreshTime() throws {
        try writeSignIn(accessToken: "opaque")
        let fromRefresh = try XCTUnwrap(try store().load())
        XCTAssertEqual(
            fromRefresh.expiresAt.timeIntervalSince(lastRefreshDate), 8 * 24 * 60 * 60, accuracy: 0.001
        )

        try plainStore.clear()
        try writeSignIn(lastRefresh: nil, accessToken: "opaque")
        let unknown = try XCTUnwrap(try store().load())
        XCTAssertTrue(unknown.shouldRefresh)

        try plainStore.clear()
        try writeSignIn(accessToken: MacSignInHarness.jwt(["exp": 1_000]))
        let expired = try XCTUnwrap(try store().load())
        XCTAssertEqual(expired.expiresAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(expired.refreshToken, "file-refresh")
    }

    func testAFileWithoutTokensIsNoSignIn() throws {
        try Data(#"{"auth_mode":"chatgpt","tokens":null}"#.utf8).write(to: signInFile)
        XCTAssertNil(try store().load())
        XCTAssertFalse(exists(signInFile))
    }

    func testAnUnusableFileStaysAndTheKeychainSignInIsUsed() throws {
        let target = root.appending(path: "elsewhere.json")
        try signInData().write(to: target)
        let cases: [(String, () throws -> Void)] = [
            ("damaged", { try Data("{".utf8).write(to: self.signInFile) }),
            ("tokens of another shape", { try Data(#"{"tokens":{"id_token":3}}"#.utf8).write(to: self.signInFile) }),
            ("oversized", { try Data(count: 1_024 * 1_024 + 1).write(to: self.signInFile) }),
            ("symlink", { try FileManager.default.createSymbolicLink(at: self.signInFile, withDestinationURL: target) })
        ]
        for (name, make) in cases {
            try? FileManager.default.removeItem(at: signInFile)
            try plainStore.clear()
            try make()

            XCTAssertThrowsError(try store().load(), name) { error in
                guard case .secureStoreFailure? = error as? CodexSignInError else {
                    return XCTFail("\(name): \(error)")
                }
            }
            XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: path(signInFile)), name)

            try plainStore.save(tokens(refreshToken: "keychain", createdAt: Date()))
            XCTAssertEqual(try store().load()?.refreshToken, "keychain", name)
            XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: path(signInFile)), name)

            // A new sign-in replaces it.
            try store().save(tokens(refreshToken: "new", createdAt: Date()))
            XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: path(signInFile)), name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        XCTAssertTrue(exists(target), "A link is never followed.")
    }

    func testAStopAfterAnyStepContinuesWithTheSameSignIn() throws {
        // The Keychain cannot be saved: the file stays.
        try writeSignIn()
        keychain.failsSave = true
        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")
        XCTAssertTrue(exists(signInFile))
        keychain.recover()
        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")

        // Saved, but not read back: the file stays.
        try plainStore.clear()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeSignIn()
        keychain.failLoad(after: 1)
        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")
        XCTAssertTrue(exists(signInFile))
        keychain.recover()
        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")
        XCTAssertFalse(exists(signInFile))

        // Saved and read back, but the file was not deleted. A renewal then must not be undone.
        try plainStore.clear()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeSignIn()
        let interrupted = InterruptedLegacyFiles(folder: folder)
        interrupted.failsRemove = true
        XCTAssertEqual(try store(files: interrupted).load()?.refreshToken, "file-refresh")
        XCTAssertTrue(exists(signInFile))
        try plainStore.save(tokens(refreshToken: "renewed", createdAt: lastRefreshDate.addingTimeInterval(60)))
        XCTAssertEqual(try store().load()?.refreshToken, "renewed")
        XCTAssertFalse(exists(signInFile))

        // The file was deleted, but not the rest.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pending = folder.appending(path: "pending-device-auth.json")
        try Data("x".utf8).write(to: pending)
        XCTAssertEqual(try store().load()?.refreshToken, "renewed")
        XCTAssertFalse(exists(pending))
    }

    func testARefusedSaveUsesTheFileUntilItNeedsARenewal() throws {
        keychain.failsSave = true
        // A renewal is due two minutes before the expiry. The first case leaves a minute for a slow run.
        for secondsLeft in [180, 3_600] as [TimeInterval] {
            try writeSignIn(accessToken: accessToken(expiresAt: testStart.addingTimeInterval(secondsLeft)))
            XCTAssertEqual(try store().load()?.refreshToken, "file-refresh", "\(secondsLeft) s left")
            XCTAssertTrue(exists(signInFile))
            XCTAssertNil(try plainStore.load())
        }

        let longExpired = Date(timeIntervalSince1970: 1_000)
        for expiry in [testStart.addingTimeInterval(120), testStart.addingTimeInterval(60), longExpired] {
            try writeSignIn(accessToken: accessToken(expiresAt: expiry))
            XCTAssertThrowsError(try store().load(), "expires at \(expiry)")
            XCTAssertTrue(exists(signInFile))
        }
    }

    func testAKeychainDateLaterThanNowIsNotNewer() throws {
        try plainStore.save(tokens(refreshToken: "clock-ahead", createdAt: Date().addingTimeInterval(86_400)))
        try writeSignIn()

        XCTAssertEqual(try store().load()?.refreshToken, "file-refresh")
        XCTAssertEqual(try plainStore.load()?.refreshToken, "file-refresh")
        XCTAssertFalse(exists(signInFile))
    }

    func testAPendingFileGoesWithoutAnySignIn() throws {
        let pending = folder.appending(path: "pending-device-auth.json")
        try Data("x".utf8).write(to: pending)

        XCTAssertNil(try store().load())
        XCTAssertFalse(exists(pending))
    }

    func testAKeychainThatCannotBeReadKeepsTheFileAndSendsNothing() async throws {
        try writeSignIn()
        keychain.failLoad(after: 0)
        XCTAssertThrowsError(try store().load())
        XCTAssertTrue(exists(signInFile))

        let harness = MacSignInHarness()
        defer { harness.cleanUp() }
        harness.backend.failLoad(after: 0)
        MacAccountURLProtocolStub.handler = { request in
            XCTFail("Nothing may be sent: \(request)")
            return .init(status: 500)
        }
        let response = try await harness.session(earlierSignIn: CodexLegacySignInFile(folder: folder))
            .fetchSnapshot()

        XCTAssertEqual(response.errorCode, .signInUnreadable)
        XCTAssertNil(response.authMode)
        XCTAssertTrue(exists(signInFile))
    }

    func testClearRemovesTheFileFirstAndTriesBoth() throws {
        try plainStore.save(tokens(refreshToken: "keychain", createdAt: Date()))
        try writeSignIn()
        try store().clear()
        XCTAssertNil(try plainStore.load())
        XCTAssertFalse(exists(folder))
        XCTAssertNil(try store().load(), "A sign-out must not bring an old sign-in back.")

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try plainStore.save(tokens(refreshToken: "keychain", createdAt: Date()))
        try writeSignIn()
        let interrupted = InterruptedLegacyFiles(folder: folder)
        interrupted.failsRemove = true
        XCTAssertThrowsError(try store(files: interrupted).clear())
        XCTAssertNil(try plainStore.load())
    }

    func testTheRefreshTimeHasUpToNineDecimals() {
        for text in ["2026-12-26T19:08:00Z", "2026-12-26T19:08:00.5Z", lastRefresh] {
            XCTAssertNotNil(CodexLegacySignInFile.date(text), text)
        }
        XCTAssertNil(CodexLegacySignInFile.date("2026-12-26T19:08:00.1234567890Z"))
        XCTAssertNil(CodexLegacySignInFile.date("yesterday"))
    }

    private var signInFile: URL { folder.appending(path: "auth.json") }

    private var plainStore: CodexTokenStore {
        CodexTokenStore(backend: keychain, service: CodexMacAccountSession.keychainService)
    }

    private func store(files: (any CodexLegacySignInFiles)? = nil) -> CodexTokenStore {
        CodexTokenStore(
            backend: keychain,
            service: CodexMacAccountSession.keychainService,
            earlierSignIn: CodexLegacySignInFile(files: files ?? CodexLegacySignInFolder(folder: folder))
        )
    }

    private func tokens(refreshToken: String, createdAt: Date) -> CodexSignInTokens {
        CodexSignInTokens(
            idToken: MacSignInHarness.idToken(.a),
            accessToken: "access",
            refreshToken: refreshToken,
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(3_600)
        )
    }

    private func accessToken(expiresAt: Date) -> String {
        MacSignInHarness.jwt(["exp": expiresAt.timeIntervalSince1970])
    }

    private func signInData(
        lastRefresh: String? = "2026-12-26T19:08:00.123456789Z",
        refreshToken: String = "file-refresh",
        accessToken: String? = nil
    ) throws -> Data {
        var object: [String: Any] = [
            "auth_mode": "chatgpt",
            "OPENAI_API_KEY": NSNull(),
            "something_new": true,
            "tokens": [
                "id_token": MacSignInHarness.idToken(.a),
                "access_token": accessToken ?? self.accessToken(expiresAt: testStart.addingTimeInterval(3_600)),
                "refresh_token": refreshToken,
                "account_id": "workspace-from-tokens"
            ]
        ]
        if let lastRefresh { object["last_refresh"] = lastRefresh }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func writeSignIn(
        lastRefresh: String? = "2026-12-26T19:08:00.123456789Z",
        refreshToken: String = "file-refresh",
        accessToken: String? = nil
    ) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try signInData(lastRefresh: lastRefresh, refreshToken: refreshToken, accessToken: accessToken)
            .write(to: signInFile)
    }

    private func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: path(url)) }
}

private final class InterruptedLegacyFiles: CodexLegacySignInFiles, @unchecked Sendable {
    private let files: CodexLegacySignInFolder
    var failsRemove = false

    init(folder: URL) {
        files = CodexLegacySignInFolder(folder: folder)
    }

    func readSignIn() throws -> Data? { try files.readSignIn() }

    func removeSignIn() throws {
        if failsRemove { throw CodexSignInError.secureStoreFailure("Injected remove failure.") }
        try files.removeSignIn()
    }

    func removeRemains() { files.removeRemains() }
}
#endif
