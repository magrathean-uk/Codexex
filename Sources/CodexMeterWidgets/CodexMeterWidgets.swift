import ActivityKit
import CodexMeterCore
import ImageIO
import SwiftUI
import UIKit
import WidgetKit

#if !WIDGET_DESIGN_CAPTURE
@main
#endif
struct CodexMeterWidgets: WidgetBundle {
    var body: some Widget {
        CodexSubscriptionWidget()
        CodexAPIBalanceWidget()
        CodexQuotaLiveActivity()
    }
}

struct CodexQuotaLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CodexLiveActivityAttributes.self) { context in
            QuotaUsageView(state: context.state, isStale: Self.isStale(context))
                .widgetURL(MonitoringWidgetLink.subscription.url)
        } dynamicIsland: { context in
            let display = CodexLiveActivityDisplay(state: context.state, isStale: Self.isStale(context), now: .now)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { ExpandedAmountView(display: display) }
                DynamicIslandExpandedRegion(.trailing) { ExpandedResetView(display: display) }
                DynamicIslandExpandedRegion(.bottom) { ExpandedFooterView(display: display) }
            } compactLeading: {
                CompactLeadingView(display: display)
            } compactTrailing: {
                CompactTrailingView(display: display)
            } minimal: {
                MeterGlyph(display: display)
                    .accessibilityLabel("Codexex. \(display.accessibilitySummary)")
            }
            .keylineTint(display.tint)
            .widgetURL(MonitoringWidgetLink.subscription.url)
        }
    }

    private static func isStale(_ context: ActivityViewContext<CodexLiveActivityAttributes>) -> Bool {
        CodexLiveActivityPresentation.resolvedStaleness(
            systemIsStale: context.isStale,
            contentStateIsStale: context.state.isStale
        )
    }
}

// MARK: - Shared styling

private extension CodexLiveActivityDisplay.Treatment {
    var tint: Color {
        switch self {
        case .live: QuotaUsageView.accentColor
        case .stale, .passed: CodexMeterDesign.Tone.attention.color
        }
    }
}

private extension CodexLiveActivityDisplay.Row {
    /// The colour of the figure and its meter. Discreet mode shows no figure, so it never reads as used up.
    var allowanceTint: Color {
        let usedFraction = direction == "used" ? fraction : 1 - fraction
        return CodexMeterDesign.Tone.allowance(
            usedPercent: amountText == nil ? nil : usedFraction * 100,
            resetPassed: resetStatus.isPassed
        ).color
    }
}

private extension CodexLiveActivityDisplay {
    /// The colour for the limiting period, or the attention colour while the reading is not current.
    var tint: Color {
        treatment == .live ? (limiting?.allowanceTint ?? treatment.tint) : treatment.tint
    }
}

/// Runs `content` with whether the Dynamic Island slot is limited in width. iOS 27 reports it directly;
/// earlier systems report no limit, so the compact layouts keep their OS 26 behaviour.
private struct LimitedWidthReader<Content: View>: View {
    @ViewBuilder let content: (_ isLimited: Bool) -> Content

    var body: some View {
        if #available(iOS 27.0, *) {
            Modern(content: content)
        } else {
            content(false)
        }
    }

    @available(iOS 27.0, *)
    private struct Modern: View {
        @Environment(\.isDynamicIslandLimitedInWidth) private var isLimited
        let content: (_ isLimited: Bool) -> Content
        var body: some View { content(isLimited) }
    }
}

/// The meter glyph for slots where text cannot fit: needle follows the limiting period's use, a stale
/// or passed reading shows a refresh glyph in orange, and discreet mode shows its state glyph.
private struct MeterGlyph: View {
    let display: CodexLiveActivityDisplay

    var body: some View {
        Image(systemName: display.glyphName)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(display.tint)
    }
}

private struct CompactLeadingView: View {
    let display: CodexLiveActivityDisplay

    var body: some View {
        LimitedWidthReader { isLimited in
            HStack(spacing: 3) {
                MeterGlyph(display: display)
                if !isLimited, !display.isDiscreet, let name = display.limiting?.shortName {
                    Text(name).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Codexex. \(display.accessibilitySummary)")
        }
    }
}

private struct CompactTrailingView: View {
    let display: CodexLiveActivityDisplay

    var body: some View {
        LimitedWidthReader { isLimited in
            // Text appears only when it fits and carries a figure; otherwise the leading glyph speaks alone.
            if !isLimited, !display.isDiscreet, let row = display.limiting, let amount = row.amountText {
                HStack(spacing: 1) {
                    Text(amount)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                    Image(systemName: display.showsUsedQuota ? "arrow.up" : "arrow.down")
                        .font(.system(size: 8, weight: .bold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(display.treatment == .live ? row.allowanceTint : Color.secondary)
                .accessibilityLabel("\(row.name) \(row.amountWithDirection ?? ""). \(display.staleCue ?? "Up to date")")
            }
        }
    }
}

private struct ExpandedAmountView: View {
    let display: CodexLiveActivityDisplay

    var body: some View {
        HStack(spacing: 6) {
            ActivityIcon(size: 24)
            if display.isDiscreet {
                Text(display.level.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            } else if let row = display.limiting, let amount = row.amountText {
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.name).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(amount).font(CodexMeterDesign.heroMetric(.title2))
                            .foregroundStyle(display.treatment == .live ? row.allowanceTint : Color.secondary)
                        Text(row.direction).font(.caption.weight(.semibold))
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
    }
}

private struct ExpandedResetView: View {
    let display: CodexLiveActivityDisplay

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let row = display.limiting {
                Text(row.resetText)
                    .font(.caption)
                    .foregroundStyle(row.treatment == .passed ? CodexMeterDesign.Tone.attention.color : CodexMeterDesign.Tone.unconfirmed.color)
                    .lineLimit(2).multilineTextAlignment(.trailing).minimumScaleFactor(0.8)
            }
            if let stale = display.staleText {
                Text(stale).font(.caption2.weight(.semibold)).foregroundStyle(CodexMeterDesign.Tone.attention.color)
                    .lineLimit(2).multilineTextAlignment(.trailing).minimumScaleFactor(0.8)
            } else if let checked = display.checkedText {
                Text(checked).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct ExpandedFooterView: View {
    let display: CodexLiveActivityDisplay

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !display.isDiscreet, let limiting = display.limiting {
                CodexMeterBar(fraction: limiting.fraction, tint: display.tint)
                // The other period, when reported, shares one line.
                if let other = display.rows.first(where: { $0.period != limiting.period }), let amount = other.amountWithDirection {
                    Text("\(other.name) · \(amount) · \(other.resetText)")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
            } else if display.isDiscreet {
                Text(display.level.detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Codexex")
        .accessibilityValue(display.accessibilitySummary)
    }
}

// MARK: - Lock Screen

private struct QuotaUsageView: View {
    let state: CodexLiveActivityAttributes.ContentState
    let isStale: Bool

    static let backgroundColor = Color(uiColor: .secondarySystemBackground)
    /// Codexex green, adapted so it stays legible on the system's light and dark Live Activity backgrounds.
    static let accentColor = CodexMeterDesign.Tone.allowance.color

    var body: some View {
        let display = CodexLiveActivityDisplay(state: state, isStale: isStale, now: .now)
        // Compact paired rows keep the content inside the 160-point Lock Screen height; type is capped
        // at a size where two rows still fit.
        VStack(alignment: .leading, spacing: 8) {
            header(display)
            if display.isDiscreet {
                discreetBody(display)
            } else {
                ForEach(display.rows) { row in rowView(row, display: display) }
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Codexex Usage")
        .accessibilityValue(display.accessibilitySummary)
        .accessibilityHint("Opens Codexex")
    }

    private func header(_ display: CodexLiveActivityDisplay) -> some View {
        HStack(spacing: 8) {
            ActivityIcon(size: 20)
            Text("CODEXEX")
                .font(.caption.weight(.semibold))
                .tracking(1)
                .lineLimit(1)
            Spacer(minLength: 8)
            // The check time, in orange behind an age cue when stale or past a reset.
            if let stale = display.staleText {
                Text(stale).font(.caption2.weight(.semibold)).foregroundStyle(CodexMeterDesign.Tone.attention.color).lineLimit(1).minimumScaleFactor(0.8)
            } else if let checked = display.checkedText {
                Text(checked).font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        }
    }

    private func rowView(_ row: CodexLiveActivityDisplay.Row, display: CodexLiveActivityDisplay) -> some View {
        let tint = row.treatment == .live ? row.allowanceTint : Color.secondary
        return VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    rowAmount(row, tint: tint)
                    Spacer(minLength: 6)
                    rowReset(row)
                }
                VStack(alignment: .leading, spacing: 1) {
                    rowAmount(row, tint: tint)
                    rowReset(row)
                }
            }
            CodexMeterBar(fraction: row.fraction, tint: tint)
        }
    }

    private func rowAmount(_ row: CodexLiveActivityDisplay.Row, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(row.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(row.amountText ?? "").font(CodexMeterDesign.heroMetric(.title3)).foregroundStyle(tint)
            Text(row.direction).font(.caption.weight(.semibold))
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func rowReset(_ row: CodexLiveActivityDisplay.Row) -> some View {
        Text(row.resetText)
            .font(.caption)
            .foregroundStyle(row.treatment == .passed ? CodexMeterDesign.Tone.attention.color : CodexMeterDesign.Tone.unconfirmed.color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func discreetBody(_ display: CodexLiveActivityDisplay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: display.level.systemImage).foregroundStyle(display.treatment.tint)
                Text(display.level.title).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            ForEach(display.rows) { row in
                Text("\(row.name) · \(row.resetText)")
                    .font(.caption)
                    .foregroundStyle(row.treatment == .passed ? CodexMeterDesign.Tone.attention.color : CodexMeterDesign.Tone.unconfirmed.color)
                    .lineLimit(1)
            }
        }
    }
}

#if DEBUG
extension CodexWidgetDesignFixtures {
    static var activityBackground: Color { QuotaUsageView.backgroundColor }

    /// The exact Lock Screen content; no ActivityKit request is made.
    static func activity(
        state: CodexLiveActivityAttributes.ContentState,
        isStale: Bool
    ) -> some View {
        QuotaUsageView(state: state, isStale: isStale)
    }

    enum IslandRegion: CaseIterable { case leading, trailing, bottom }

    /// The exact content of the three expanded regions. Their arrangement is an approximation, because only
    /// iOS decides the real shape and margins of the island. An `omitted` region keeps its space but draws nothing.
    static func expandedIsland(
        state: CodexLiveActivityAttributes.ContentState,
        isStale: Bool,
        omitting omitted: IslandRegion? = nil
    ) -> some View {
        let display = CodexLiveActivityDisplay(state: state, isStale: isStale, now: .now)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                ExpandedAmountView(display: display).opacity(omitted == .leading ? 0 : 1)
                Spacer(minLength: 0)
                ExpandedResetView(display: display).opacity(omitted == .trailing ? 0 : 1)
            }
            ExpandedFooterView(display: display).opacity(omitted == .bottom ? 0 : 1)
        }
        .padding(16)
    }
}
#endif

/// Prepared small artwork. Each size is decoded straight to a thumbnail through ImageIO, so the
/// full-size source is never held for a 16 to 24 point slot; when preparing fails the view uses a symbol.
@MainActor
private enum ActivityIconAsset {
    private static var cache: [Int: UIImage?] = [:]

    static func image(points: CGFloat) -> UIImage? {
        let pixels = Int((points * 3).rounded(.up))
        if let cached = cache[pixels] { return cached }
        let prepared = thumbnail(maxPixel: pixels)
        cache[pixels] = .some(prepared)
        return prepared
    }

    private static func thumbnail(maxPixel: Int) -> UIImage? {
        guard let url = Bundle.main.url(forResource: "icon-1024", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image, scale: 3, orientation: .up)
    }
}

private struct ActivityIcon: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = ActivityIconAsset.image(points: size) {
                Image(uiImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFit()
            } else {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(QuotaUsageView.accentColor)
                    .padding(size * 0.12)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}

private let previewAttributes = CodexLiveActivityAttributes()
private let previewNormal = CodexLiveActivityAttributes.ContentState(
    weeklyPercentLeft: 68,
    weeklyUsedFraction: 0.32,
    weeklyResetAt: .now.addingTimeInterval(6 * 24 * 60 * 60),
    fiveHourPercentLeft: 100,
    fiveHourResetAt: .now.addingTimeInterval(4 * 60 * 60),
    isStale: false,
    lastUpdatedAt: .now
)
private let previewStale = CodexLiveActivityAttributes.ContentState(
    weeklyPercentLeft: 68,
    weeklyUsedFraction: 0.32,
    weeklyResetAt: .now.addingTimeInterval(6 * 24 * 60 * 60),
    fiveHourPercentLeft: 100,
    fiveHourResetAt: .now.addingTimeInterval(4 * 60 * 60),
    isStale: true,
    lastUpdatedAt: .now
)

#Preview("Lock Screen states", as: .content, using: previewAttributes) {
    CodexQuotaLiveActivity()
} contentStates: {
    previewNormal
    previewStale
}

#Preview("Dynamic Island expanded", as: .dynamicIsland(.expanded), using: previewAttributes) {
    CodexQuotaLiveActivity()
} contentStates: {
    previewNormal
    previewStale
}

#Preview("Dynamic Island compact", as: .dynamicIsland(.compact), using: previewAttributes) {
    CodexQuotaLiveActivity()
} contentStates: {
    previewNormal
    previewStale
}

#Preview("Dynamic Island minimal", as: .dynamicIsland(.minimal), using: previewAttributes) {
    CodexQuotaLiveActivity()
} contentStates: {
    previewNormal
    previewStale
}

#Preview("System stale layout") {
    QuotaUsageView(state: previewNormal, isStale: true)
        .padding()
        .background(.fill.tertiary)
}
