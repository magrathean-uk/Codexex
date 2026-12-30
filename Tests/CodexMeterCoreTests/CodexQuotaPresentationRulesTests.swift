import Foundation
import XCTest
@testable import CodexMeterCore

final class CodexQuotaPresentationRulesTests: XCTestCase {
    func testCreditsAreShownOnlyWhenReportedAndAMissingBalanceIsNotZero() {
        // A nil label means the credits are hidden.
        let cases: [(credits: CodexCredits?, label: String?)] = [
            (nil, nil),
            (.init(hasCredits: false, unlimited: false, balance: nil), nil),
            (.init(hasCredits: true, unlimited: false, balance: "  "), nil),
            (.init(hasCredits: true, unlimited: false, balance: "12.345678901234"), "12.35"),
            // A reported zero and unlimited credits stay visible.
            (.init(hasCredits: false, unlimited: false, balance: "0"), "0.00"),
            (.init(hasCredits: false, unlimited: false, balance: "0.00"), "0.00"),
            (.init(hasCredits: false, unlimited: false, balance: "-0.00"), "0.00"),
            (.init(hasCredits: true, unlimited: true, balance: nil), "Unlimited"),
            // A missing balance is not presented as zero.
            (.init(hasCredits: true, unlimited: false, balance: nil), "Unavailable"),
            (.init(hasCredits: true, unlimited: false, balance: "-12.50"), "-12.50")
        ]
        for (credits, label) in cases {
            XCTAssertEqual(
                CodexQuotaPresentationRules.visibleCredits(credits)?.displayText,
                label,
                String(describing: credits)
            )
        }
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
