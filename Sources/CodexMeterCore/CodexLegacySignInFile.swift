#if os(macOS)
import Darwin
import Foundation

/// The files that the earlier Mac helper left behind.
public protocol CodexLegacySignInFiles: Sendable {
    /// Nil when there is no sign-in file. Throws for one that cannot be read safely.
    func readSignIn() throws -> Data?
    func removeSignIn() throws
    /// Removes what else the helper kept, and its folder if that is then empty. Failures are not errors.
    func removeRemains()
}

public struct CodexLegacySignInFolder: CodexLegacySignInFiles {
    private static let sizeLimit = 1_024 * 1_024
    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public func readSignIn() throws -> Data? {
        let descriptor = open(path(of: "auth.json"), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw Self.unreadable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var information = stat()
        guard fstat(descriptor, &information) == 0,
              information.st_mode & S_IFMT == S_IFREG,
              information.st_size <= off_t(Self.sizeLimit) else { throw Self.unreadable }
        let data = try handle.read(upToCount: Self.sizeLimit + 1) ?? Data()
        guard data.count <= Self.sizeLimit else { throw Self.unreadable }
        return data
    }

    public func removeSignIn() throws {
        guard unlink(path(of: "auth.json")) == 0 || errno == ENOENT else {
            throw CodexSignInError.secureStoreFailure("Could not delete saved sign-in.")
        }
    }

    public func removeRemains() {
        let folderPath = folder.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folderPath)) ?? []
        for name in names where name == "pending-device-auth.json"
            || name == ".pending-device-auth.lock"
            || name == "auth.json.lock" || name == "auth.lock"
            || name.hasPrefix(".pending-device-auth.json.")
            || name.hasPrefix(".auth-") {
            _ = unlink(path(of: name))
        }
        // Fails for a folder that still holds anything.
        _ = rmdir(folderPath)
    }

    private func path(of name: String) -> String {
        folder.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
    }

    private static let unreadable = CodexSignInError.secureStoreFailure("Saved sign-in could not be read.")
}

/// Moves the sign-in that the earlier Mac helper kept in `auth.json` into the Keychain. A refresh
/// token works only once, so the file is deleted as soon as the Keychain holds it or a newer one.
public struct CodexLegacySignInFile: CodexEarlierSignIn {
    private enum Content {
        case signIn(CodexSignInTokens)
        case empty
        case damaged
    }

    private let files: any CodexLegacySignInFiles

    public init(files: any CodexLegacySignInFiles) {
        self.files = files
    }

    public init(folder: URL) {
        self.init(files: CodexLegacySignInFolder(folder: folder))
    }

    public func load(
        saved: () throws -> CodexSavedSignIn,
        save: (CodexSignInTokens) throws -> Void
    ) throws -> CodexSignInTokens? {
        let data: Data?
        do {
            data = try files.readSignIn()
        } catch {
            return try keychainOnly(saved)
        }
        guard let data else {
            // A run that stopped after the sign-in file was deleted can have left the rest, tokens included.
            files.removeRemains()
            return try saved().usableTokens()
        }

        switch Self.content(of: data) {
        case .damaged:
            return try keychainOnly(saved)
        case .empty:
            let tokens = try saved().usableTokens()
            try? remove()
            return tokens
        case .signIn(let earlier):
            // Newer in the file means that the person went back to an earlier version and signed in there.
            // A date later than now comes from a clock that was ahead, and says nothing about the order.
            if case .tokens(let current) = try saved(),
               current == earlier || (current.createdAt >= earlier.createdAt && current.createdAt <= Date()) {
                try? remove()
                return current
            }
            do {
                try save(earlier)
                guard case .tokens(let stored) = try saved(), stored == earlier else {
                    throw CodexSignInError.secureStoreFailure("Could not save sign-in.")
                }
            } catch {
                // The file still holds this sign-in. A renewal would use up its refresh token, so it has to wait.
                guard earlier.shouldRefresh == false else { throw error }
                return earlier
            }
            try? remove()
            return earlier
        }
    }

    public func remove() throws {
        try files.removeSignIn()
        files.removeRemains()
    }

    /// The file stays for a new sign-in to replace.
    private func keychainOnly(_ saved: () throws -> CodexSavedSignIn) throws -> CodexSignInTokens {
        guard let tokens = try saved().usableTokens() else {
            throw CodexSignInError.secureStoreFailure("Saved sign-in could not be read.")
        }
        return tokens
    }

    private static func content(of data: Data) -> Content {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .damaged
        }
        guard let value = object["tokens"], (value is NSNull) == false else { return .empty }
        guard let tokens = value as? [String: Any],
              let idToken = tokens["id_token"] as? String,
              let accessToken = tokens["access_token"] as? String,
              let refreshToken = tokens["refresh_token"] as? String,
              CodexChatGPTAuthParsing.jwtPayload(idToken) != nil else { return .damaged }

        let lastRefresh = (object["last_refresh"] as? String).flatMap(date)
        let claims = CodexChatGPTAuthParsing.claims(fromJWT: idToken)
        let expiry: Date? = (CodexChatGPTAuthParsing.jwtPayload(accessToken)?["exp"] as? NSNumber)
            .map(\.doubleValue)
            .flatMap { (0 ... 253_402_300_799).contains($0) ? Date(timeIntervalSince1970: $0) : nil }
        return .signIn(CodexSignInTokens(
            idToken: idToken,
            accessToken: accessToken,
            refreshToken: refreshToken,
            createdAt: lastRefresh ?? .distantPast,
            expiresAt: expiry ?? lastRefresh?.addingTimeInterval(8 * 24 * 60 * 60) ?? Date(),
            email: claims.email,
            accountID: tokens["account_id"] as? String ?? claims.accountID,
            planType: claims.planType
        ))
    }

    /// The Codex library writes up to nine decimals of a second.
    static func date(_ text: String) -> Date? {
        var whole = text
        var fraction: TimeInterval = 0
        if let point = text.firstIndex(of: ".") {
            let digits = text[text.index(after: point)...].prefix { $0.isASCII && $0.isNumber }
            guard (1 ... 9).contains(digits.count), let value = Double("0.\(digits)") else { return nil }
            fraction = value
            whole = String(text[..<point]) + String(text[digits.endIndex...])
        }
        return (try? Date(whole, strategy: .iso8601))?.addingTimeInterval(fraction)
    }
}
#endif
