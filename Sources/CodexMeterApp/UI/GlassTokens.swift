#if os(macOS)
import SwiftUI

enum GlassTokens {
    static let popupWidth: CGFloat = 360
    static let popupMaxHeight: CGFloat = 560
    static let popupFooterReservedHeight: CGFloat = 80
    static let popupMinimumUsableHeight: CGFloat = 360
    static let popupScreenMargin: CGFloat = 72
    static let popupScreenEdgeInset: CGFloat = 8
    /// Smallest scrolling strip worth showing when the fixed controls take most of a short screen.
    static let popupMinimumScrollHeight: CGFloat = 120
    static let settingsWidth: CGFloat = 820
    static let settingsHeight: CGFloat = 540

    static let pagePadding: CGFloat = 9
    static let popupSectionPadding: CGFloat = 9
    static let cardPadding: CGFloat = 14
    static let insetPadding: CGFloat = 10
    static let contentSpacing: CGFloat = 7
    static let sectionSpacing: CGFloat = 12


    static let cardRadius: CGFloat = 12
    static let insetRadius: CGFloat = 8

    static let pillHeight: CGFloat = 28
    static let summaryBannerMinHeight: CGFloat = 0
    static let historyGraphHeight: CGFloat = 48
}
#endif
