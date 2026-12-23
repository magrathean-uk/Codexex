import XCTest
@testable import CodexMeterApp

final class CodexRefreshBackoffTests: XCTestCase {
    func testRateLimitedFailuresBackOffAndSuccessClears() {
        var backoff = CodexRefreshBackoff(maximumDelay: 600)
        let now = Date(timeIntervalSince1970: 100)

        XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now))
        backoff.recordFailure(.rateLimited, now: now)
        XCTAssertFalse(backoff.allowsAutomaticRefresh(now: now.addingTimeInterval(5)))
        XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now.addingTimeInterval(30)))

        backoff.recordSuccess()
        XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now.addingTimeInterval(6)))
    }

    func testOtherFailuresDoNotThrottleRefreshLoop() {
        var backoff = CodexRefreshBackoff()
        let now = Date(timeIntervalSince1970: 100)
        backoff.recordFailure(.other, now: now)
        XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now))
    }

    func testRefusalForOneAccountIsNotAnUnreachableService() {
        let refused = "Quota access is unavailable for this account. Your ChatGPT sign-in is still active."
        let unreachable = "Quota is temporarily unavailable. Refresh again shortly."

        XCTAssertEqual(CodexRefreshBackoff.classify(errorMessage: refused), .other)
        XCTAssertEqual(CodexRefreshBackoff.classify(errorMessage: unreachable), .serverUnavailable)
    }

    func testOnlyAnUnreachableServiceShortensTheNextWait() {
        let now = Date(timeIntervalSince1970: 100)
        let expected: [(CodexRefreshBackoff.FailureClass, TimeInterval)] = [
            (.serverUnavailable, 52), (.rateLimited, 300), (.other, 300),
        ]
        for (failure, delay) in expected {
            var backoff = CodexRefreshBackoff()
            backoff.recordFailure(failure, now: now)
            XCTAssertEqual(backoff.automaticRefreshDelay(interval: 300, now: now), delay)

            backoff.recordSuccess()
            XCTAssertEqual(backoff.automaticRefreshDelay(interval: 300, now: now), 300)
        }
    }
}
