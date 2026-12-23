import XCTest
import CodexMeterCore
@testable import CodexMeterApp

final class CodexRefreshBackoffTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRateLimitLeavesOutChecksAndGrowsUntilASuccess() {
        var backoff = CodexRefreshBackoff()
        XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now))
        for wait in [600.0, 1_200, 2_400, 3_600, 3_600] {
            backoff.recordFailure(.rateLimited, now: now)
            XCTAssertFalse(backoff.allowsAutomaticRefresh(now: now.addingTimeInterval(wait - 1)))
            XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now.addingTimeInterval(wait)))
        }

        backoff.recordSuccess()
        XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now))
    }

    func testNoOtherFailureHoldsAnAutomaticCheckBack() {
        for failure in [CodexRefreshBackoff.FailureClass.unreachable, .other] {
            var backoff = CodexRefreshBackoff()
            for _ in 0..<6 { backoff.recordFailure(failure, now: now) }
            XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now))
        }
    }

    func testCorrectedClockEndsARateLimitThatLiesTooFarAhead() {
        var backoff = CodexRefreshBackoff()
        backoff.recordFailure(.rateLimited, now: now.addingTimeInterval(2 * 86_400))
        XCTAssertTrue(backoff.allowsAutomaticRefresh(now: now))
    }

    /// Replies as the helper writes them. The code decides, whatever the sentence says.
    func testHelperRepliesAreClassifiedByTheirCode() throws {
        let replies: [(code: String?, message: String, expected: CodexRefreshBackoff.FailureClass)] = [
            ("offline", "No internet connection. Try again when you are online.", .unreachable),
            ("timedOut", "OpenAI took too long to respond. Try again.", .unreachable),
            ("serverUnavailable", "OpenAI quota service is temporarily unavailable. Try again shortly.", .unreachable),
            ("rateLimited", "Quota refresh is rate-limited. Try again shortly.", .rateLimited),
            ("refused", "Quota access is unavailable for this account. Your ChatGPT sign-in is still active.", .other),
            ("invalidReply", "OpenAI sent an unexpected reply. Try again.", .other),
            ("other", "Quota is temporarily unavailable. Refresh again shortly.", .other),
            ("aCodeOfALaterVersion", "Quota is temporarily unavailable.", .other),
            (nil, "Quota access is unavailable for this account. Your ChatGPT sign-in is still active.", .other),
            (nil, "Quota is temporarily unavailable. Refresh again shortly.", .unreachable),
        ]
        for reply in replies {
            let code = reply.code.map { "\"\($0)\"" } ?? "null"
            let json = #"{"authMode":"chatGPT","snapshot":null,"errorMessage":"\#(reply.message)","errorCode":\#(code)}"#
            let response = try JSONDecoder().decode(CodexServiceSnapshotResponse.self, from: Data(json.utf8))
            XCTAssertEqual(
                CodexRefreshBackoff.classify(
                    errorCode: response.errorCode, errorMessage: try XCTUnwrap(response.errorMessage)),
                reply.expected, json)
        }
    }

    func testOnlyAnUnreachableServiceShortensTheNextWait() {
        let expected: [(CodexRefreshBackoff.FailureClass, TimeInterval)] = [
            (.unreachable, 52), (.rateLimited, 300), (.other, 300),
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
