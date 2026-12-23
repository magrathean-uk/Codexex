import Foundation

/// The next step a person can take while a browser approval is pending. Titles are shared by the
/// Mac and iOS forms; each platform lays them out in its own native controls.
public enum CodexSignInApprovalAction: Sendable, Equatable {
    case openBrowser
    case checkStatus
    case startAgain

    public var title: String {
        switch self {
        case .openBrowser: "Open browser"
        case .checkStatus: "Check status"
        case .startAgain: "Start again"
        }
    }
}

/// What happened to a browser approval, in words both platforms use. An outcome never claims the
/// account is connected: only a confirmed sign-in does.
public enum CodexSignInApprovalOutcome: Sendable, Equatable {
    /// A code was issued and nothing has been confirmed yet.
    case waiting
    case codeCopied
    case browserUnavailable
    case stillPending
    case timedOut
    case expired
    case cancelled

    public static let copyTitle = "Copy code"
    public static let cancelTitle = "Cancel"

    public var message: String {
        switch self {
        case .waiting: "Approve access in your browser, then check status."
        case .codeCopied: "Code copied."
        case .browserUnavailable: "The browser could not open. Copy the code, then open auth.openai.com/codex/device."
        case .stillPending: "Still waiting for approval in your browser."
        case .timedOut: "Sign-in timed out. Check status, or cancel and sign in again."
        case .expired: "The code expired. Start again."
        case .cancelled: "Sign-in cancelled."
        }
    }

    /// The action that moves the person forward, or nil when there is nothing left to do here.
    public var nextAction: CodexSignInApprovalAction? {
        switch self {
        case .waiting, .stillPending, .codeCopied: .checkStatus
        case .browserUnavailable: .openBrowser
        case .timedOut, .expired, .cancelled: .startAgain
        }
    }

    /// A failure whose code can no longer be used, so only a new code helps.
    public static func isTerminalFailure(_ message: String) -> Bool {
        let normalized = message.lowercased()
        return normalized.contains("start again")
            || normalized.contains("code expired")
            || normalized.contains("invalid flow")
    }
}
