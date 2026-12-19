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
    static let cardPadding: CGFloat = 14
    static let popupSectionPadding: CGFloat = 9
    static let insetPadding: CGFloat = 10
    static let contentSpacing: CGFloat = 7
    static let sectionSpacing: CGFloat = 12

    static let popupHeadlineFontSize: CGFloat = 16
    static let popupBodyFontSize: CGFloat = 12.5
    static let popupMetaFontSize: CGFloat = 11

    static let cardRadius: CGFloat = 12
    static let popupSectionRadius: CGFloat = 12
    static let popupRadius: CGFloat = 12
    static let settingsRadius: CGFloat = 12
    static let groupRadius: CGFloat = 12
    static let insetRadius: CGFloat = 8

    static let pillHeight: CGFloat = 28
    static let pillRadius: CGFloat = 8
    static let infoChipHeight: CGFloat = 50
    static let emptyStateHeight: CGFloat = 66
    static let infoChipRadius: CGFloat = 8
    static let statusIconSize: CGFloat = 34
    static let summaryBannerMinHeight: CGFloat = 0
    static let summaryIconSize: CGFloat = 32
    static let quotaHeadlineSize: CGFloat = 16
    static let quotaBarHeight: CGFloat = 7
    static let limitCardMinHeight: CGFloat = 0
    static let historyGraphHeight: CGFloat = 48
    static let revealOffset: CGFloat = 10
    static let revealDuration: Double = 0.32
    static let cardHighlightOpacity: Double = 0
    static let cardShadowRadius: CGFloat = 0
    static let barGlowRadius: CGFloat = 0
    static let shimmerDuration: Double = 0
    static let quotaBarFillDuration: Double = 0
    static let cardInnerGlowOpacity: Double = 0
    static let popupShadowRadius: CGFloat = 0
    static let popupShadowYOffset: CGFloat = 0
    static let ambientBlobBlurRadius: CGFloat = 0
    static let ambientAccentOpacity: Double = 0
    static let cardHoverLift: CGFloat = 0
    static let cardHoverScale: CGFloat = 1
    static let cardHoverAnimationDuration: Double = 0
    static let cardRevealOffset: CGFloat = 0
    static let cardRevealStagger: Double = 0
    static let summaryIconPulseScale: CGFloat = 1
    static let summaryIconPulseDuration: Double = 0
    static let summaryWaveDriftOffset: CGFloat = 0
    static let summaryWaveDriftDuration: Double = 0
    static let historyGraphDrawDuration: Double = 0
    static let refreshSpinDuration: Double = 0.85
}
#endif
