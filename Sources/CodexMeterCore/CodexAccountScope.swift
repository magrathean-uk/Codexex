import CryptoKit
import Foundation

/// An opaque, local-only identity for the signed-in subscription account.
/// It is a SHA-256 of the email address and, where the sign-in names one, the workspace, with a fixed prefix.
/// That keeps the plain address out of the stored history. The prefix is not a secret: someone who has the
/// file and guesses the address can confirm the guess.
public struct CodexAccountScope: Sendable, Hashable, Codable {
    public let rawValue: String
    /// The mark that earlier versions stored for the same email address without its workspace.
    /// Only used to recognise readings of an earlier version; it is not part of the identity.
    public let legacyRawValue: String?

    public init(rawValue: String) {
        self.rawValue = rawValue
        legacyRawValue = nil
    }

    /// Nil when the account offers no stable identifier; such readings are never attributed to a series.
    public init?(account: CodexAccount) {
        let identifier = (account.email ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard identifier.isEmpty == false else { return nil }
        let emailMark = Self.mark("codexex.account-scope.v1|\(account.authType)|\(identifier)")
        guard let workspace = account.workspaceHash, workspace.isEmpty == false else {
            rawValue = emailMark
            legacyRawValue = nil
            return
        }
        rawValue = Self.mark("codexex.account-scope.v2|\(account.authType)|\(identifier)|\(workspace)")
        legacyRawValue = emailMark
    }

    /// The only form in which the provider's account identifier leaves the sign-in code. The earlier Mac helper used the same form.
    public static func workspaceHash(accountID: String?) -> String? {
        guard let accountID, accountID.isEmpty == false else { return nil }
        return mark("codexex.workspace.v1|\(accountID)")
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.rawValue == rhs.rawValue }

    public func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }

    private enum CodingKeys: String, CodingKey { case rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .rawValue)
        legacyRawValue = nil
    }

    private static func mark(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

public extension CodexSnapshot {
    var accountScope: CodexAccountScope? { CodexAccountScope(account: account) }
}
