#if os(macOS)
import SwiftUI
import CodexMeterCore

enum CodexLocalUsageHeaderAccessory: Equatable {
    case context(String)
    case confidence(String)

    static func resolve(
        needsSessionsAccess: Bool,
        contextWindowPercent: Double?,
        attributionConfidenceTitle: String
    ) -> CodexLocalUsageHeaderAccessory {
        if let contextWindowPercent {
            return .context("Context \(Int(contextWindowPercent.rounded()))%")
        }
        return .confidence(attributionConfidenceTitle)
    }
}

struct CodexLocalUsageCardView: View {
    let summary: CodexLocalUsageSummary
    /// The folder this summary was read from; nil for sample data.
    var folderPath: String?

    var body: some View {
        GlassCard(style: .primary) {
            VStack(alignment: .leading, spacing: 10) {
                header

                HStack(spacing: 10) {
                    metric("Indexed tokens", tokens: summary.total.totalTokens, systemImage: "sum")
                    metric("Cached input", tokens: summary.total.cachedInputTokens, systemImage: "tray.full.fill")
                    metric("Output", tokens: summary.total.outputTokens, systemImage: "bolt.fill")
                }

                lowerRows
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.coverage.isComplete ? "All indexed sessions" : "Recent indexed sessions")
                    .font(.headline)

                Text(CodexLocalUsageText.headerSummary(
                    sessions: summary.sessions.count,
                    projects: summary.projects.count
                ))
                .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Coverage wraps rather than truncating, so its counts stay readable.
                Text(summary.coverage.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                sourceLine
            }

            Spacer(minLength: 0)

            switch CodexLocalUsageHeaderAccessory.resolve(
                needsSessionsAccess: needsSessionsAccess,
                contextWindowPercent: summary.contextWindowPercent,
                attributionConfidenceTitle: summary.attributionConfidence.title
            ) {
            case .context(let text):
                headerPill(text, color: contextColor, showsHelp: false)
            case .confidence(let text):
                headerPill(text, color: confidenceColor, showsHelp: true)
            }
        }
    }

    private var needsSessionsAccess: Bool {
        summary.configReport.issues.contains { $0.kind == .missingSessionData }
    }

    /// Ties the figures to the folder and moment they were read.
    private var sourceLine: some View {
        let source = folderPath.map { "Read from \($0)" } ?? "Sample data"
        return Text("\(source) · \(Text(summary.capturedAt, style: .relative)) ago")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var lowerRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let issue = summary.configReport.issues.first, summary.sessions.isEmpty {
                emptyState(issue)
            } else {
                ForEach(Array(summary.sessionAutopsies.prefix(3).enumerated()), id: \.element.id) { index, autopsy in
                    labelledRow(
                        index == 0 ? "Top session" : "Session \(index + 1)",
                        name: "\(autopsy.projectName ?? "Unknown project") · \(autopsy.model)",
                        units: "\(CodexLocalUsageText.compactTokens(autopsy.tokens.totalTokens)) · \(Int(autopsy.totalSharePercent.rounded()))%",
                        exactTokens: autopsy.tokens.totalTokens)
                }

                if summary.sessionAutopsies.count > 3 {
                    let extra = summary.sessionAutopsies.count - 3
                    infoRow("More", value: "\(CodexLocalUsageText.exact(extra)) more \(extra == 1 ? "session" : "sessions") in local history")
                }

                if let top = summary.projects.first {
                    labelledRow(
                        "Top project", name: top.displayName,
                        units: "\(CodexLocalUsageText.compactTokens(top.tokens.totalTokens)) tokens",
                        exactTokens: top.tokens.totalTokens)
                }

                if let model = summary.modelSummaries.first {
                    labelledRow(
                        "Top model", name: model.model,
                        units: "\(CodexLocalUsageText.compactTokens(model.tokens.totalTokens)) tokens",
                        exactTokens: model.tokens.totalTokens)
                }

                if let signal = summary.wasteSignals.first {
                    infoRow(signal.title, value: signal.detail)
                } else if let issue = summary.configReport.issues.first {
                    issueRow(issue)
                } else {
                    infoRow("Attribution", value: summary.attributionConfidence.detail)
                }
            }
        }
    }

    private var confidenceColor: Color {
        switch summary.attributionConfidence.level {
        case .high:
            return CodexTheme.accent
        case .partial:
            return .orange
        case .unknown:
            return .secondary
        }
    }

    private var contextColor: Color {
        guard let context = summary.contextWindowPercent else { return .secondary }
        return context >= 80 ? .red : context >= 60 ? .orange : .secondary
    }

    private func metric(_ title: String, tokens: Int, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.tint)

            Text(CodexLocalUsageText.compactTokens(tokens))
                .font(.title3.weight(.semibold))
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("\(CodexLocalUsageText.exact(tokens)) tokens")
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(CodexLocalUsageText.exact(tokens)) tokens")
    }

    private func headerPill(_ text: String, color: Color, showsHelp: Bool) -> some View {
        HStack(spacing: 4) {
            Text(text)
            if showsHelp {
                Image(systemName: "questionmark.circle")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(color)
    }

    private func emptyState(_ issue: CodexLocalConfigIssue) -> some View {
        ContentUnavailableView {
            Label(issue.title, systemImage: "doc.text")
        } description: {
            Text(issue.detail)
        }
        .frame(maxWidth: .infinity)
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 74, alignment: .leading)

            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
    }

    /// A long project or model label shortens in the middle; the units and shares stay whole.
    private func labelledRow(_ title: String, name: String, units: String, exactTokens: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 74, alignment: .leading)

            Text(name)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(0)

            Spacer(minLength: 0)

            Text(units)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
        }
        .help("\(name) · \(CodexLocalUsageText.exact(exactTokens)) tokens")
    }

    private func issueRow(_ issue: CodexLocalConfigIssue) -> some View {
        infoRow(issue.title, value: issue.detail)
    }
}
#endif
