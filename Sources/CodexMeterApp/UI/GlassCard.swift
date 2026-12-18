#if os(macOS)
import AppKit
import SwiftUI

/// Semantic system colours for the Mac surfaces. Only the action tints are Codexex's own.
enum CodexTheme {
    static let window = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .quaternarySystemFill)
    static let surfaceRaised = Color(nsColor: .tertiarySystemFill)
    static let control = Color(nsColor: .tertiarySystemFill)
    static let hairline = Color(nsColor: .separatorColor)
    static let hairlineStrong = Color(nsColor: .separatorColor)
    static let text = Color.primary
    static let muted = Color.secondary
    static let dim = Color.secondary
    static let accent = Color(nsColor: .systemBlue)
    static let actionTint = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(red: 0.45, green: 0.73, blue: 1.00, alpha: 1)
                : NSColor(red: 0.05, green: 0.35, blue: 0.72, alpha: 1)
        })
    static let prominentTint = Color(red: 0.05, green: 0.35, blue: 0.72)
    static let accent2 = Color(nsColor: .systemCyan)
    static let amber = Color(nsColor: .systemOrange)
    static let danger = Color(nsColor: .systemRed)
    static let success = Color(nsColor: .systemGreen)
}

enum GlassSurfaceStyle {
    case primary
    case secondary
    case inset

    var radius: CGFloat {
        switch self {
        case .primary, .secondary:
            return GlassTokens.cardRadius
        case .inset:
            return GlassTokens.insetRadius
        }
    }

    var padding: CGFloat {
        switch self {
        case .primary, .secondary:
            return GlassTokens.cardPadding
        case .inset:
            return GlassTokens.insetPadding
        }
    }
}

/// A content group inside the popover: the system group box, or an inset well for nested details.
struct GlassCard<Content: View>: View {
    private let style: GlassSurfaceStyle
    @ViewBuilder let content: Content

    init(style: GlassSurfaceStyle = .primary, @ViewBuilder content: () -> Content) {
        self.style = style
        self.content = content()
    }

    var body: some View {
        switch style {
        case .inset:
            content
                .padding(style.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.fill.tertiary, in: .rect(cornerRadius: style.radius, style: .continuous))
        case .primary, .secondary:
            GroupBox {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// A plain popover section in the system group box.
struct PopupPlainSection<Content: View>: View {
    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        GroupBox {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
#endif
