import Foundation
import os
import Security

public struct OpenAIAPICredential: Codable, Sendable {
    public let key: String
    public let kind: OpenAIAPIKeyKind
    public let organizationID: String?
    public init(key: String, kind: OpenAIAPIKeyKind, organizationID: String? = nil) {
        self.key = key; self.kind = kind; self.organizationID = organizationID
    }
}

/// This product's API credential is separate from ChatGPT subscription authentication.
public struct OpenAIAPICredentialStore: Sendable {
    private static let logger = Logger(subsystem: "com.magrathean.CodexexApp", category: "openai-api-credential")
    private let service: String
    public init(service: String = "uk.magrathean.codexex.openai-api") { self.service = service }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "api-monitor", kSecAttrSynchronizable as String: false]
    }
    public func load() throws -> OpenAIAPICredential? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.failure("read", status) }
        guard let data = result as? Data,
              let credential = try? JSONDecoder().decode(OpenAIAPICredential.self, from: data) else {
            Self.logger.error("The saved API credential could not be decoded")
            throw CredentialError.damaged
        }
        #if os(iOS)
        // Earlier versions saved the key so that it could be read only while the device was unlocked.
        var earlier = self.query
        earlier[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let upgrade: [String: Any] = [kSecAttrAccessible as String: Self.accessibility]
        let upgradeStatus = SecItemUpdate(earlier as CFDictionary, upgrade as CFDictionary)
        if upgradeStatus != errSecSuccess, upgradeStatus != errSecItemNotFound { _ = Self.failure("upgrade", upgradeStatus) }
        #endif
        return credential
    }
    public func save(_ credential: OpenAIAPICredential) throws {
        try OpenAIAPIClient.validateCredential(credential.key, kind: credential.kind)
        try OpenAIAPIClient.validateOrganizationID(credential.organizationID)
        let data = try JSONEncoder().encode(credential)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: Self.accessibility]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addition = query
            addition.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addition as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Self.failure("add", addStatus) }
        } else if status != errSecSuccess { throw Self.failure("update", status) }
    }
    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure("delete", status) }
    }
    /// Readable after the first unlock, so that a background check works on a locked iPhone, and never on another device.
    /// The Mac keeps the item in the login Keychain, which does not apply this setting.
    private static var accessibility: CFString { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
    private static func failure(_ operation: String, _ status: OSStatus) -> CredentialError {
        logger.error("Keychain \(operation, privacy: .public) of the API credential failed with status \(status, privacy: .public)")
        return status == errSecInteractionNotAllowed ? .locked : .unavailable
    }
    public enum CredentialError: Error, LocalizedError {
        case locked, unavailable, damaged
        public var errorDescription: String? {
            switch self {
            case .locked: "The API credential could not be accessed in Keychain. Unlock the device and try again."
            case .unavailable: "The API credential could not be accessed in Keychain. Try again."
            case .damaged: "The saved API credential is damaged. Enter the key or sign in again to replace it."
            }
        }
    }
}
