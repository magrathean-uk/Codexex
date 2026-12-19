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
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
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
        .description("Codex allowance and reset times from your latest check.")
        .supportedFamilies([.systemSmall, .systemMedium])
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
    private let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.23, green: 0.64, blue: 1, alpha: 1)
            : UIColor(red: 0.05, green: 0.35, blue: 0.72, alpha: 1)
    })
    private var compactText: Bool { dynamicTypeSize.isAccessibilitySize }
    private var quota: MonitoringQuotaPresentation { entry.snapshot.quotaPresentation(now: entry.date) }
    private var api: MonitoringAPIPresentation { entry.snapshot.apiPresentation(now: entry.date) }
    private var link: MonitoringWidgetLink { showsAPI ? entry.snapshot.apiLink : entry.snapshot.quotaLink }
    private var isStale: Bool { showsAPI ? api.isStale : quota.isStale }
    private var hasObservation: Bool { (showsAPI ? api.observedAt : quota.observedAt) != nil }
    private var checkedText: String { showsAPI ? api.checkedText : quota.checkedText }

    var body: some View {
        VStack(alignment: .leading, spacing: compactText ? 4 : 6) {
            header
            if showsAPI { apiContent } else { quotaContent }
            Spacer(minLength: 0)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.primary)
        .containerBackground(for: .widget) { Self.backgroundColor }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsAPI ? "Codexex API balance" : "Codexex subscription quota")
        .accessibilityValue(accessibilitySummary)
        .accessibilityHint(link.isConnectionRecovery ? "Opens Codexex to connect" : "Opens Codexex")
        .widgetURL(link.url)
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
            if entry.snapshot.isPreview {
                Text("Sample data").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            } else if isStale && hasObservation {
                Text("Stale").font(.caption2.weight(.semibold)).foregroundStyle(.orange).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if entry.snapshot.isPreview {
            Text("Sample data, not your account").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        } else if hasObservation {
            // Day + clock + relative age, so yesterday's check never reads as today's.
            Text(checkedText)
                .font(.caption2)
                .foregroundStyle(isStale ? Color.orange : Color.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        } else {
            Text("Open Codexex to connect").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    // MARK: API

    @ViewBuilder private var apiContent: some View {
        if api.isDiscreet {
            discreetBlock(title: api.discreetTitle, detail: api.discreetDetail)
        } else if let amount = api.amountText {
            VStack(alignment: .leading, spacing: 2) {
                Text(amount)
                    .font((family == .systemSmall ? Font.title : .largeTitle).weight(.semibold))
                    .monospacedDigit()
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

    @ViewBuilder private var quotaContent: some View {
        if quota.isDiscreet {
            discreetQuota
        } else if !quota.hasValue {
            unavailable("Quota unavailable")
        } else if family == .systemMedium {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(quota.rows) { row in
                    GridRow {
                        Text(row.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        amountText(row, font: .title3)
                        resetText(row, alignment: .trailing).gridColumnAlignment(.trailing)
                    }
                }
            }
        } else if let row = quota.limiting {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                amountText(row, font: .title)
                resetText(row, alignment: .leading)
            }
        }
    }

    private func amountText(_ row: MonitoringQuotaRow, font: Font) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(row.leftText).font(font.weight(.semibold)).monospacedDigit()
            Text("left").font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .privacySensitive()
    }

    private func resetText(_ row: MonitoringQuotaRow, alignment: TextAlignment) -> some View {
        Text(family == .systemSmall ? row.resetLongText : row.resetShortText)
            .font(.caption)
            .foregroundStyle(row.resetStatus.isPassed ? Color.orange : Color.secondary)
            .multilineTextAlignment(alignment)
            .lineLimit(family == .systemSmall ? 2 : 1)
            .minimumScaleFactor(0.7)
    }

    private var discreetQuota: some View {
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
            Text(link.isConnectionRecovery ? "Tap to connect" : "Tap to check").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Accessibility

    private var accessibilitySummary: String {
        var parts: [String] = []
        if showsAPI {
            if api.isDiscreet { parts.append(api.discreetTitle) }
            else { parts.append(api.amountText.map { "\($0) remaining in US dollars" } ?? "Balance unavailable") }
        } else if quota.isDiscreet {
            parts.append(quota.level.title)
            parts.append(contentsOf: quota.rows.map { "\($0.name). \($0.resetShortText)" })
        } else if quota.hasValue {
            parts.append(contentsOf: quota.rows.map { "\($0.name) \($0.leftText) left. \($0.resetLongText)" })
        } else {
            parts.append("Quota unavailable")
        }
        if entry.snapshot.isPreview {
            parts.append("Sample data")
        } else if hasObservation {
            parts.append(isStale ? "Stale. Update needed" : "Up to date")
            parts.append(checkedText)
        } else {
            parts.append("Open Codexex to connect")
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
