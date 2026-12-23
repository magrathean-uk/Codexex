#if os(macOS)
import AppKit
import SwiftUI
import CodexMeterCore

/// The allowance summary: one aligned, amount-first row per period with a short meter and the
/// day, clock and relative time of its reset. Refresh and check age live once, in the popup footer.
struct PopupResetDashboardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: CodexMenuBarModel
    let snapshot: CodexSnapshot
    let onOpenSettings: () -> Void

    /// Green means allowance is available, so a used-up reading takes the exhausted tone. The shown
    /// text decides: only an exact 100% reads as used up, and an unknown reading never does.
    static func tone(for row: PopupAllowanceRow, direction: CodexQuotaDisplayDirection) -> CodexMeterDesign.Tone {
        let usedUpText = CodexQuotaPercentFormatter.labeledText(usedPercent: 100, direction: direction)
        return row.amountText == usedUpText ? .exhausted : .allowance
    }

    /// Pace is a menu bar mode; plain readings in the popup are shown as used under it,
    /// matching the menu bar's latest-reading figure.
    private var direction: CodexQuotaDisplayDirection {
        model.menuBarDisplayMode.displayDirection
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let summary = PopupAllowanceSummary.make(snapshot: snapshot, direction: direction, now: context.date)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(summary.rows) { row in
                    allowanceRow(row)
                }
                if let label = summary.nextResetLabel, let next = summary.nextReset {
                    HStack(alignment: .firstTextBaseline) {
                        Text(label)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(CodexTimeText.dayAndClock(next, now: context.date))
                            .monospacedDigit()
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("mac.popup.nextReset")
                }
                if let credits = summary.credits {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Codex credits")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(credits.displayText)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(credits.isNegativeBalance ? CodexMeterDesign.Tone.exhausted.color : .primary)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("mac.popup.codexCredits")
                }
                if summary.isEmpty {
                    Text("No allowance reading in the last check.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.primary)
    }

    private func allowanceRow(_ row: PopupAllowanceRow) -> some View {
        let tint = Self.tone(for: row, direction: direction).color
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.title)
                    .font(.callout.weight(.semibold))
                    .frame(width: 72, alignment: .leading)
                Text(row.amountText)
                    .font(CodexMeterDesign.metric())
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .codexMeterValueTransition(row.amountText, reduceMotion: reduceMotion)
                Spacer(minLength: 0)
            }
            CodexMeterBar(fraction: row.fraction, tint: tint)
            Text(row.resetText)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(row.resetStatus.isPassed ? CodexMeterDesign.Tone.attention.color : CodexMeterDesign.Tone.unconfirmed.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.title) allowance, \(row.accessibilityAmount)")
        .accessibilityValue(row.resetText)
        .accessibilityIdentifier("mac.popup.allowance.\(row.period.rawValue)")
    }
}
#endif
