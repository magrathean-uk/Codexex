import Foundation
import CodexMeterCore

struct CodexRefreshBackoff: Sendable, Equatable {
    enum FailureClass: Sendable, Equatable {
        case rateLimited
        /// No connection, no answer in time, or a server that fails.
        case unreachable
        case other
    }

    private static let maximumRetryDelay: TimeInterval = 10 * 60
    private static let maximumRateLimitDelay: TimeInterval = 60 * 60

    private(set) var failureCount = 0
    private(set) var nextAutomaticRefreshAt: Date?
    private(set) var lastFailure: FailureClass?

    /// Only a rate limit holds automatic checks back.
    func allowsAutomaticRefresh(now: Date = Date()) -> Bool {
        guard lastFailure == .rateLimited, let nextAutomaticRefreshAt else { return true }
        // A date further away than any wait means that the clock was ahead when it was set.
        return now >= nextAutomaticRefreshAt
            || nextAutomaticRefreshAt.timeIntervalSince(now) > Self.maximumRateLimitDelay
    }

    /// How long the refresh loop waits. An unreachable service, such as after the Mac wakes, is tried again before
    /// the normal interval ends; a rate limit or any other failure keeps the interval.
    func automaticRefreshDelay(interval: TimeInterval, now: Date = Date()) -> TimeInterval {
        guard lastFailure == .unreachable, let nextAutomaticRefreshAt, nextAutomaticRefreshAt > now else {
            return interval
        }
        return min(interval, nextAutomaticRefreshAt.timeIntervalSince(now))
    }

    mutating func recordSuccess() {
        lastFailure = nil
        failureCount = 0
        nextAutomaticRefreshAt = nil
    }

    mutating func recordFailure(_ failureClass: FailureClass, now: Date = Date()) {
        failureCount = failureClass == lastFailure ? min(failureCount + 1, 8) : 1
        lastFailure = failureClass
        let growth = pow(2, Double(failureCount - 1))
        switch failureClass {
        case .rateLimited:
            // Twice the shortest interval, so that at least one automatic check is left out there.
            nextAutomaticRefreshAt = now.addingTimeInterval(min(Self.maximumRateLimitDelay, 600 * growth))
        case .unreachable:
            let deterministicJitter = TimeInterval((failureCount * 7) % 11)
            nextAutomaticRefreshAt = now.addingTimeInterval(min(Self.maximumRetryDelay, 45 * growth + deterministicJitter))
        case .other:
            nextAutomaticRefreshAt = nil
        }
    }

    /// The code decides. The sentence counts only when the check failed before the helper could send a code.
    static func classify(errorCode: CodexServiceErrorCode? = nil, errorMessage: String) -> FailureClass {
        switch errorCode {
        case .rateLimited:
            return .rateLimited
        case .offline, .timedOut, .serverUnavailable:
            return .unreachable
        case .refused, .invalidReply, .noQuota, .signedOut, .signInExpired, .signInUnreadable, .other:
            return .other
        case nil:
            break
        }
        let text = errorMessage.lowercased()
        if text.contains("429") || text.contains("rate-limit") || text.contains("rate limiting") || text.contains("rate-limiting") {
            return .rateLimited
        }
        // A refusal for one account does not end by itself, so it is no reason to try again early.
        if text.contains("unavailable for this account") { return .other }
        if text.contains("500") || text.contains("502") || text.contains("503") || text.contains("504") || text.contains("server") || text.contains("unavailable") {
            return .unreachable
        }
        return .other
    }
}
