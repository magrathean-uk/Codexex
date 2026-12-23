#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Semantic design roles shared by the Mac popup, menu item, iOS dashboard, widgets and Live Activity.
/// Each platform maps the roles to its own controls; the roles themselves are defined once here.
public enum CodexMeterDesign {
    // MARK: Spacing (the existing 4 pt rhythm)

    public static let spaceXS: CGFloat = 4
    public static let spaceS: CGFloat = 8
    public static let spaceM: CGFloat = 12
    public static let spaceL: CGFloat = 16

    /// The quiet meter: six points tall on every surface.
    public static let meterHeight: CGFloat = 6

    // MARK: Metric typography (rounded, tabular figures)

    /// The figure that is the point of a view (an allowance amount).
    public static func heroMetric(_ style: Font.TextStyle = .title) -> Font {
        .system(style, design: .rounded, weight: .bold).monospacedDigit()
    }

    /// A figure beside a title, such as a compact row amount.
    public static func metric(_ style: Font.TextStyle = .title2) -> Font {
        .system(style, design: .rounded, weight: .semibold).monospacedDigit()
    }

    /// A small figure inside a widget or Live Activity row.
    public static func compactMetric(_ style: Font.TextStyle = .headline) -> Font {
        .system(style, design: .rounded, weight: .semibold).monospacedDigit()
    }

    // MARK: Tones

    /// What a reading means to the reader. The tone never changes the figure, only its emphasis.
    public enum Tone: String, CaseIterable, Sendable {
        /// A confirmed reading with allowance available.
        case allowance
        /// Attention: a reset has passed or a reading is ageing.
        case attention
        /// The allowance is used up, or a balance is negative.
        case exhausted
        /// Unconfirmed or stale: the reading is not current.
        case unconfirmed

        public var color: Color {
            switch self {
            case .allowance: CodexMeterDesign.allowanceColor
            case .attention: .orange
            case .exhausted: .red
            case .unconfirmed: .secondary
            }
        }

        /// The one rule for the colour of an allowance figure and its meter, on every surface.
        /// A window whose reset has passed or that has no figure says nothing about what is left now.
        public static func allowance(usedPercent: Double?, resetPassed: Bool = false) -> Tone {
            guard let usedPercent, usedPercent.isFinite, resetPassed == false else { return .allowance }
            return usedPercent >= 100 ? .exhausted : .allowance
        }
    }

    /// Allowance green, tuned for contrast in each appearance.
    public static let allowanceColor = dynamicColor(
        light: (0.04, 0.43, 0.21),
        dark: (0.55, 0.96, 0.68)
    )

    // MARK: History series identity

    /// A history series keeps one colour on every surface and in both appearances.
    public enum Series: String, CaseIterable, Sendable {
        case weekly
        case fiveHour

        public var color: Color {
            switch self {
            case .weekly: Color(red: 0.13, green: 0.84, blue: 0.91)
            case .fiveHour: Color(red: 0.10, green: 0.15, blue: 1.00).opacity(0.42)
            }
        }
    }

    // MARK: Motion

    /// A changed figure gets one restrained numeric transition; an unchanged figure does not move.
    public static func animateValue(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.35)
    }

    private static func dynamicColor(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        #if canImport(UIKit)
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #elseif canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        Color(red: light.0, green: light.1, blue: light.2)
        #endif
    }
}

/// The quiet six-point meter. Decorative: the amount beside it carries the accessible reading.
public struct CodexMeterBar: View {
    private let fraction: Double
    private let tint: Color

    public init(fraction: Double, tint: Color = CodexMeterDesign.allowanceColor) {
        self.fraction = Self.clamped(fraction)
        self.tint = tint
    }

    /// A non-finite or out-of-range reading never draws outside the track.
    public static func clamped(_ fraction: Double) -> Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    public var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(tint)
                        .frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: CodexMeterDesign.meterHeight)
            .accessibilityHidden(true)
    }
}

public extension View {
    /// Applies the shared numeric transition to a metric that can change on refresh.
    /// An unchanged value never animates; a changed one gets a single numeric transition.
    func codexMeterValueTransition<V: Equatable>(_ value: V, reduceMotion: Bool = false) -> some View {
        self.contentTransition(.numericText())
            .animation(CodexMeterDesign.animateValue(reduceMotion: reduceMotion), value: value)
    }
}
#endif
