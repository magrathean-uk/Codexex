#if os(macOS)
import AppKit
import SwiftUI

/// Semantic system colours for the Mac surfaces. Only the action tints are Codexex's own.
enum CodexTheme {
    static let hairline = Color(nsColor: .separatorColor)
    static let accent = Color(nsColor: .systemBlue)
    static let actionTint = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(red: 0.45, green: 0.73, blue: 1.00, alpha: 1)
                : NSColor(red: 0.05, green: 0.35, blue: 0.72, alpha: 1)
        })
    static let prominentTint = Color(red: 0.05, green: 0.35, blue: 0.72)
}

enum GlassSurfaceStyle {
    case primary
}

/// A content group inside the popover: the system group box.
struct GlassCard<Content: View>: View {
    @ViewBuilder let content: Content

    init(style _: GlassSurfaceStyle = .primary, @ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        PopupPlainSection { content }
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
