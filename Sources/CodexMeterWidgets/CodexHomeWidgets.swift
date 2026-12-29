import CodexMeterCore
import SwiftUI
import UIKit
import WidgetKit

struct MonitoringWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: MonitoringWidgetSnapshot
}

struct MonitoringTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> MonitoringWidgetEntry { sample }
    func getSnapshot(in context: Context, completion: @escaping (MonitoringWidgetEntry) -> Void) {
        completion(context.isPreview ? sample : .init(date: .now, snapshot: MonitoringWidgetStore().load() ?? .empty))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<MonitoringWidgetEntry>) -> Void) {
        let now = Date()
        let value = MonitoringWidgetStore().load() ?? .empty
        // Entries only re-render the cached observation (age text, stale and reset states); every entry
        // carries the same snapshot, so none can advance the observation time. Only the app obtains new data.
        let entries = MonitoringWidgetTimeline.entryDates(for: value, now: now)
            .map { MonitoringWidgetEntry(date: $0, snapshot: value) }
        completion(Timeline(entries: entries, policy: .after(MonitoringWidgetTimeline.reloadDate(now: now))))
    }
    private var sample: MonitoringWidgetEntry {
        let now = Date()
        let quota = CodexSnapshot(capturedAt: now, executablePath: "", account: .init(authType: "preview", email: nil, planType: nil),
            limits: [.init(id: "codex", rawLimitName: nil, bucket: .codex,
                          primary: .init(usedPercent: 12, windowDurationMinutes: 300, resetsAt: now.addingTimeInterval(3600)),
                          secondary: .init(usedPercent: 32, windowDurationMinutes: 10080, resetsAt: now.addingTimeInterval(86400)), credits: nil)])
        return .init(date: now, snapshot: .init(snapshot: quota, apiRemainingUSD: Decimal(string: "2.37"), apiUpdatedAt: now, isPreview: true))
    }
}

struct CodexSubscriptionWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MonitoringWidgetStore.quotaKind, provider: MonitoringTimelineProvider()) { entry in
            MonitoringHomeWidgetView(entry: entry, showsAPI: false)
        }
        .configurationDisplayName("Subscription quota")
        .description("Subscription allowance and reset times from your latest check.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct CodexAPIBalanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MonitoringWidgetStore.apiKind, provider: MonitoringTimelineProvider()) { entry in
            MonitoringHomeWidgetView(entry: entry, showsAPI: true)
        }
        .configurationDisplayName("API balance")
        .description("Dollars remaining from your latest API balance check.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct MonitoringHomeWidgetView: View {
    static let backgroundColor = Color(uiColor: .secondarySystemBackground)
    @Environment(\.widgetFamily) private var environmentFamily
    let entry: MonitoringWidgetEntry
    let showsAPI: Bool
    #if DEBUG
    var familyOverride: WidgetFamily? = nil
    #endif
    private var family: WidgetFamily {
        #if DEBUG
        return familyOverride ?? environmentFamily
        #else
        return environmentFamily
        #endif
    }

    var body: some View {
        // Built here, once per render and only for the widget's own product. Never store it on the entry or in
        // `init`: its clock and day texts follow the time zone in force when the view is drawn.
        MonitoringHomeWidgetContent(
            presentation: showsAPI
                ? .api(entry.snapshot.apiPresentation(now: entry.date))
                : .quota(entry.snapshot.quotaPresentation(now: entry.date)),
            family: family,
            link: showsAPI ? entry.snapshot.apiLink : entry.snapshot.quotaLink,
            isPreview: entry.snapshot.isPreview
        )
    }
}

/// The one presentation that a widget shows.
private enum MonitoringHomeWidgetPresentation {
    case quota(MonitoringQuotaPresentation)
    case api(MonitoringAPIPresentation)
}

private struct MonitoringHomeWidgetContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let presentation: MonitoringHomeWidgetPresentation
    let family: WidgetFamily
    let link: MonitoringWidgetLink
    let isPreview: Bool

    private var isAccessory: Bool {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: true
        default: false
        }
    }
    private let accent = CodexMeterDesign.Tone.allowance.color
    private var compactText: Bool { dynamicTypeSize.isAccessibilitySize }
    private var showsAPI: Bool {
        switch presentation {
        case .quota: false
        case .api: true
        }
    }
    private var isStale: Bool {
        switch presentation {
        case .quota(let quota): quota.isStale
        case .api(let api): api.isStale
        }
    }
    private var hasObservation: Bool {
        switch presentation {
        case .quota(let quota): quota.observedAt != nil
        case .api(let api): api.observedAt != nil
        }
    }
    private var checkedText: String {
        switch presentation {
        case .quota(let quota): quota.checkedText
        case .api(let api): api.checkedText
        }
    }

    var body: some View {
        layout
            .foregroundStyle(.primary)
            .containerBackground(for: .widget) { isAccessory ? Color.clear : MonitoringHomeWidgetView.backgroundColor }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(showsAPI ? "Codexex API balance" : "Codexex subscription quota")
            .accessibilityValue(accessibilitySummary)
            .accessibilityHint(link.isConnectionRecovery && !showsAPI ? "Opens Codexex to connect" : "Opens Codexex")
            .widgetURL(link.url)
    }

    @ViewBuilder private var layout: some View {
        switch presentation {
        case .quota(let quota):
            switch family {
            case .accessoryCircular: circular(quota)
            case .accessoryRectangular: rectangular(quota)
            case .accessoryInline: inline(quota)
            default: home { quotaContent(quota) }
            }
        case .api(let api):
            home { apiContent(api) }
        }
    }

    private func home<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: compactText ? 4 : 6) {
            header
            content()
            Spacer(minLength: 0)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Lock Screen (subscription only)

    @ViewBuilder private func circular(_ quota: MonitoringQuotaPresentation) -> some View {
        if let reading = quota.circular {
            Gauge(value: reading.leftFraction) {
                Text(reading.periodText).minimumScaleFactor(0.5)
            } currentValueLabel: {
                VStack(spacing: 0) {
                    Text(reading.leftText)
                    if let mark = reading.mark { Text(mark).font(.caption2.weight(.semibold)) }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            }
            .gaugeStyle(.accessoryCircular)
            .privacySensitive()
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: quota.level.systemImage).font(.title2)
            }
        }
    }

    private func rectangular(_ quota: MonitoringQuotaPresentation) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if quota.isDiscreet {
                    Text(quota.level.title).font(.headline).widgetAccentable()
                } else if let row = quota.limiting {
                    Text("\(row.name) \(row.leftText) left").font(.headline).widgetAccentable().privacySensitive()
                } else {
                    Text("Quota unavailable").font(.headline).widgetAccentable()
                }
                Spacer(minLength: 0)
                if let mark = quota.readingMark { Text(mark).font(.caption2.weight(.semibold)) }
            }
            if let row = quota.limiting {
                Text(quota.isDiscreet ? "\(row.name) · \(row.resetShortText)" : row.resetShortText).font(.caption)
            }
            Text(hasObservation ? checkedText : "Open Codexex to connect").font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder private func inline(_ quota: MonitoringQuotaPresentation) -> some View {
        let mark = quota.readingMark.map { "\($0) · " } ?? ""
        if quota.isDiscreet {
            Label(mark + quota.level.title, systemImage: quota.level.systemImage)
        } else if let row = quota.limiting {
            Label("\(mark)\(row.name) \(row.leftText) left", systemImage: "gauge.with.dots.needle.67percent")
                .privacySensitive()
        } else {
            Label("Quota unavailable", systemImage: "gauge.with.dots.needle.67percent")
        }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: 6) {
            Label(showsAPI ? "Codexex API" : "Codexex",
                  systemImage: showsAPI ? "chart.bar.xaxis" : "gauge.with.dots.needle.67percent")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            if isPreview {
                Text("Sample data").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            } else if isStale && hasObservation {
                Text("Stale").font(.caption2.weight(.semibold)).foregroundStyle(CodexMeterDesign.Tone.attention.color).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if isPreview {
            Text("Sample data, not your account").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        } else if hasObservation {
            // Day + clock + relative age, so yesterday's check never reads as today's.
            Text(checkedText)
                .font(.caption2)
                .foregroundStyle(isStale ? CodexMeterDesign.Tone.attention.color : CodexMeterDesign.Tone.unconfirmed.color)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        } else {
            Text(notCheckedText).font(.caption2).foregroundStyle(.secondary).lineLimit(showsAPI ? 2 : 1)
        }
    }

    /// A missing balance does not mean a missing key: balance access can be off, or its check can have failed.
    private var notCheckedText: String {
        showsAPI ? "Open Codexex to check your balance" : "Open Codexex to connect"
    }

    // MARK: API

    @ViewBuilder private func apiContent(_ api: MonitoringAPIPresentation) -> some View {
        if api.isDiscreet {
            discreetBlock(title: api.discreetTitle, detail: api.discreetDetail)
        } else if let amount = api.amountText {
            VStack(alignment: .leading, spacing: 2) {
                Text(amount)
                    .font(CodexMeterDesign.metric(family == .systemSmall ? .title : .largeTitle))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .privacySensitive()
                Text("\(api.unit) remaining")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } else {
            unavailable("Balance unavailable")
        }
    }

    // MARK: Quota

    @ViewBuilder private func quotaContent(_ quota: MonitoringQuotaPresentation) -> some View {
        if quota.isDiscreet {
            discreetQuota(quota)
        } else if !quota.hasValue {
            unavailable("Quota unavailable")
        } else if family == .systemMedium {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(quota.rows) { row in
                    GridRow {
                        Text(row.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        amountText(row, style: .title3)
                        resetText(row, alignment: .trailing).gridColumnAlignment(.trailing)
                    }
                }
            }
        } else if let row = quota.limiting {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                amountText(row, style: .title)
                resetText(row, alignment: .leading)
            }
        }
    }

    private func amountText(_ row: MonitoringQuotaRow, style: Font.TextStyle) -> some View {
        let tone = CodexMeterDesign.Tone.allowance(usedPercent: row.usedPercent, resetPassed: row.resetStatus.isPassed)
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            // The figure stays neutral until the shared rule says that the allowance is used up.
            Text(row.leftText).font(CodexMeterDesign.metric(style))
                .foregroundStyle(tone == .exhausted ? tone.color : .primary)
            Text("left").font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .privacySensitive()
    }

    private func resetText(_ row: MonitoringQuotaRow, alignment: TextAlignment) -> some View {
        Text(family == .systemSmall ? row.resetLongText : row.resetShortText)
            .font(.caption)
            .foregroundStyle(row.resetStatus.isPassed ? CodexMeterDesign.Tone.attention.color : CodexMeterDesign.Tone.unconfirmed.color)
            .multilineTextAlignment(alignment)
            .lineLimit(family == .systemSmall ? 2 : 1)
            .minimumScaleFactor(0.7)
    }

    private func discreetQuota(_ quota: MonitoringQuotaPresentation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            discreetBlock(title: quota.level.title, detail: quota.level.detail)
            if family == .systemMedium {
                ForEach(quota.rows) { row in
                    Text("\(row.name) · \(row.resetShortText)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            } else if let row = quota.limiting {
                Text("\(row.name) · \(row.resetShortText)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func discreetBlock(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.7)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func unavailable(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(message).font(.headline).lineLimit(2)
            Text(link.isConnectionRecovery && !showsAPI ? "Tap to connect" : "Tap to check").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Accessibility

    private var accessibilitySummary: String {
        var parts: [String] = []
        switch presentation {
        case .api(let api):
            if api.isDiscreet { parts.append(api.discreetTitle) }
            else { parts.append(api.amountText.map { "\($0) remaining in US dollars" } ?? "Balance unavailable") }
        case .quota(let quota):
            if quota.isDiscreet {
                parts.append(quota.level.title)
                parts.append(contentsOf: quota.rows.map { "\($0.name). \($0.resetShortText)" })
            } else if quota.hasValue {
                parts.append(contentsOf: quota.rows.map { "\($0.name) \($0.leftText) left. \($0.resetLongText)" })
            } else {
                parts.append("Quota unavailable")
            }
        }
        if isPreview {
            parts.append("Sample data")
        } else if hasObservation {
            parts.append(isStale ? "Stale. Update needed" : "Up to date")
            parts.append(checkedText)
        } else {
            parts.append(notCheckedText)
        }
        return parts.joined(separator: ". ")
    }
}

#if DEBUG
/// Renders the production presentation without reading storage or asking WidgetKit for a timeline.
@MainActor enum CodexWidgetDesignFixtures {
    static var homeBackground: Color { MonitoringHomeWidgetView.backgroundColor }

    static func home(
        snapshot: MonitoringWidgetSnapshot,
        date: Date,
        family: WidgetFamily,
        showsAPI: Bool
    ) -> some View {
        MonitoringHomeWidgetView(
            entry: .init(date: date, snapshot: snapshot), showsAPI: showsAPI, familyOverride: family
        )
            .background(MonitoringHomeWidgetView.backgroundColor)
    }
}
#endif
