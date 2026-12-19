import CryptoKit
import Foundation

/// An opaque, local-only identity for the signed-in subscription account.
/// It is a salted SHA-256 of the account identifier, so the raw email never reaches stored history.
public struct CodexAccountScope: Sendable, Hashable, Codable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Nil when the account offers no stable identifier; such readings are never attributed to a series.
    public init?(account: CodexAccount) {
        let identifier = (account.email ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard identifier.isEmpty == false else { return nil }
        let digest = SHA256.hash(data: Data("codexex.account-scope.v1|\(account.authType)|\(identifier)".utf8))
        rawValue = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

public extension CodexSnapshot {
    var accountScope: CodexAccountScope? { CodexAccountScope(account: account) }
}
