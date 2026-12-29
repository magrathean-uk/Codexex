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
    /// The iPhone app waits no longer either, whatever the service asks for.
    private static let maximumRequestedDelay: TimeInterval = 24 * 60 * 60

    private(set) var failureCount = 0
    private(set) var nextAutomaticRefreshAt: Date?
    private(set) var lastFailure: FailureClass?
    /// The end of a wait that the service asked for.
    private var requestedUntil: Date?
    private var recordedAt: Date?

    /// Only a rate limit, or a wait that the service asked for, holds automatic checks back.
    func allowsAutomaticRefresh(now: Date = Date()) -> Bool {
        let holdsBack = lastFailure == .rateLimited ? nextAutomaticRefreshAt : requestedUntil
        return pending(holdsBack, now: now) == nil
    }

    /// How long the refresh loop waits. An unreachable service, such as after the Mac wakes, is tried again before
    /// the normal interval ends; a rate limit or any other failure keeps the interval. The end of a wait that the
    /// service asked for also ends the interval early. The loop still wakes at each interval before it, because it
    /// checks the API connection as well.
    func automaticRefreshDelay(interval: TimeInterval, now: Date = Date()) -> TimeInterval {
        guard lastFailure == .unreachable || nextAutomaticRefreshAt == requestedUntil,
              let next = pending(nextAutomaticRefreshAt, now: now) else { return interval }
        return min(interval, next.timeIntervalSince(now))
    }

    /// Nil once the wait is over. A failure from the future means that the clock was set back since, so its wait
    /// says nothing any more.
    private func pending(_ date: Date?, now: Date) -> Date? {
        guard let date, date > now, let recordedAt,
              recordedAt.timeIntervalSince(now) <= CodexQuotaFreshness.futureTolerance else { return nil }
        return date
    }

    mutating func recordSuccess() {
        self = CodexRefreshBackoff()
    }

    /// The service's own date only makes the wait longer, and one that has passed changes nothing. It stays in force
    /// when a check that someone asked for meanwhile fails without a later date, such as without a connection.
    mutating func recordFailure(_ failureClass: FailureClass, retryAfter: Date? = nil, now: Date = Date()) {
        let requested = [retryAfter, pending(requestedUntil, now: now)].compactMap { $0 }.max()
            .map { min($0, now.addingTimeInterval(Self.maximumRequestedDelay)) }
        failureCount = failureClass == lastFailure ? min(failureCount + 1, 8) : 1
        lastFailure = failureClass
        recordedAt = now
        let growth = pow(2, Double(failureCount - 1))
        let ownWait: TimeInterval?
        switch failureClass {
        case .rateLimited:
            // Twice the shortest interval, so that at least one automatic check is left out there.
            ownWait = min(Self.maximumRateLimitDelay, 600 * growth)
        case .unreachable:
            let deterministicJitter = TimeInterval((failureCount * 7) % 11)
            ownWait = min(Self.maximumRetryDelay, 45 * growth + deterministicJitter)
        case .other:
            ownWait = nil
        }
        requestedUntil = requested.flatMap { $0 > now ? $0 : nil }
        nextAutomaticRefreshAt = [ownWait.map(now.addingTimeInterval), requestedUntil].compactMap { $0 }.max()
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
