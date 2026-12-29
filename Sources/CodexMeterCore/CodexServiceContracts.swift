import Foundation

public enum CodexAuthMode: String, Codable, Sendable {
    case chatGPT
}

/// Why a quota check brought no reading. The Mac service sends it beside the sentence for the person,
/// so that no caller has to read the sentence.
public enum CodexServiceErrorCode: String, Codable, Sendable, Equatable {
    case offline
    case timedOut
    case refused
    case rateLimited
    case serverUnavailable
    case invalidReply
    case noQuota
    case signedOut
    case signInExpired
    case signInUnreadable
    case other

    /// A code that this version does not know is an ordinary failure, not an unreadable reply.
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .other
    }
}

public struct CodexServiceSnapshotResponse: Codable, Sendable, Equatable {
    public let authMode: CodexAuthMode?
    public let snapshot: CodexSnapshot?
    public let errorMessage: String?
    /// Nil when the reply holds a reading, or when it comes from a service that sends no code.
    public let errorCode: CodexServiceErrorCode?
    /// Until when OpenAI asked not to be asked again. Nil when it named no time, or from a service that sends none.
    public let retryAfter: Date?

    public init(
        authMode: CodexAuthMode?,
        snapshot: CodexSnapshot?,
        errorMessage: String?,
        errorCode: CodexServiceErrorCode? = nil,
        retryAfter: Date? = nil
    ) {
        self.authMode = authMode
        self.snapshot = snapshot
        self.errorMessage = errorMessage
        self.errorCode = errorCode
        self.retryAfter = retryAfter
    }
}

public struct CodexDeviceAuthStart: Codable, Sendable, Equatable {
    public let flowID: String
    public let verificationURL: URL
    public let userCode: String

    public init(flowID: String, verificationURL: URL, userCode: String) {
        self.flowID = flowID
        self.verificationURL = verificationURL
        self.userCode = userCode
    }

    enum CodingKeys: String, CodingKey {
        case flowID = "flowId"
        case verificationURL = "verificationUri"
        case userCode
    }
}

public enum CodexDeviceAuthPollStatus: String, Codable, Sendable, Equatable {
    case pending
    case signedIn
}

public struct CodexDeviceAuthPollResult: Codable, Sendable, Equatable {
    public let status: CodexDeviceAuthPollStatus
    public let message: String?

    public init(status: CodexDeviceAuthPollStatus, message: String? = nil) {
        self.status = status
        self.message = message
    }
}
