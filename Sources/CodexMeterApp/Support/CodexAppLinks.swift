#if os(macOS)
import Foundation

enum CodexAppLinks {
    static let termsURL = URL(string: "https://magrathean.uk/solutions/codexex/terms/")!
    static let privacyURL = URL(string: "https://magrathean.uk/solutions/codexex/privacy/")!
    static let supportAddress = "contact+codexex@magrathean.uk"
    static let supportURL = URL(string: "mailto:\(supportAddress)")!
    static let manageSubscriptionURL = URL(string: "https://chatgpt.com/#settings/Subscription")!
}
#endif
