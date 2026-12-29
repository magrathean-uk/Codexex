import Foundation
import XCTest
@testable import CodexMeterCore

final class CodexQuotaPresentationRulesTests: XCTestCase {
    func testCreditsVisibilityIsShared() {
        XCTAssertNil(CodexQuotaPresentationRules.visibleCredits(nil))
        XCTAssertNil(CodexQuotaPresentationRules.visibleCredits(.init(hasCredits: false, unlimited: false, balance: nil)))
        XCTAssertNil(CodexQuotaPresentationRules.visibleCredits(.init(hasCredits: true, unlimited: false, balance: "  ")))

        XCTAssertEqual(
            CodexQuotaPresentationRules.visibleCredits(.init(hasCredits: true, unlimited: false, balance: "12.345678901234"))?.displayText,
            "12.35"
        )
    }

    func testReportedZeroAndUnlimitedCreditsStayVisible() {
        for balance in ["0", "0.00", "-0.00"] {
            XCTAssertEqual(
                CodexQuotaPresentationRules.visibleCredits(.init(hasCredits: false, unlimited: false, balance: balance))?.displayText,
                "0.00"
            )
        }
        XCTAssertEqual(
            CodexQuotaPresentationRules.visibleCredits(.init(hasCredits: true, unlimited: true, balance: nil))?.displayText,
            "Unlimited"
        )
    }

    func testMissingCreditBalanceIsNotPresentedAsZero() {
        XCTAssertEqual(
            CodexQuotaPresentationRules.visibleCredits(.init(hasCredits: true, unlimited: false, balance: nil))?.displayText,
            "Unavailable"
        )
        XCTAssertEqual(
            CodexQuotaPresentationRules.visibleCredits(.init(hasCredits: true, unlimited: false, balance: "-12.50"))?.displayText,
            "-12.50"
        )
    }

    func testVisibilityFollowsTheLabelForEveryKindOfBalance() {
        let balances: [String?] = [
            nil, "", "  ", "\n", "None", "none", " NONE ", "0", "-0.00", "+5", " 12.50 ", "-12.50", ".5", "1e3",
            "1234567.891", "1,234.50", "1.234,50", "12.50 USD", "abc", "NaN", "-", "Nonesuch"
        ]
        let hidden: Set<String> = ["  ", "\n", "None", "none", " NONE "]
        for hasCredits in [false, true] {
            for unlimited in [false, true] {
                for balance in balances {
                    let credits = CodexCredits(hasCredits: hasCredits, unlimited: unlimited, balance: balance)
                    let isVisible = if unlimited {
                        true
                    } else if let balance, balance.isEmpty == false {
                        hidden.contains(balance) == false
                    } else {
                        hasCredits
                    }
                    let name = "\(credits)"
                    XCTAssertEqual(CodexQuotaPresentationRules.visibleCredits(credits), isVisible ? credits : nil, name)

                    // The label decides the same in every language, so no row is blank or says "None".
                    for locale in ["en_US", "de_DE", "fr_FR", "ar_EG", "hi_IN"] {
                        let label = credits.displayText(locale: Locale(identifier: locale))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let saysSomething = label.isEmpty == false && label.caseInsensitiveCompare("None") != .orderedSame
                        XCTAssertEqual(isVisible, saysSomething, "\(name) \(locale)")
                    }
                }
            }
        }
    }
}
