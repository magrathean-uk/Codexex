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

enum CodexLocalUsageText {
    static func headerSummary(sessions: Int, projects: Int, users: Int) -> String {
        "\(sessions) sessions · \(projects) projects · \(users) users"
    }
}

struct CodexLocalUsageCardView: View {
    let summary: CodexLocalUsageSummary
    var grantAccess: (() -> Void)?

    var body: some View {
        GlassCard(style: .primary) {
            VStack(alignment: .leading, spacing: 10) {
                header

                HStack(spacing: 10) {
                    metric("Indexed tokens", value: compactTokens(summary.total.totalTokens), systemImage: "sum")
                    metric("Cached input", value: compactTokens(summary.total.cachedInputTokens), systemImage: "tray.full.fill")
                    metric("Output", value: compactTokens(summary.total.outputTokens), systemImage: "bolt.fill")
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
                    projects: summary.projects.count,
                    users: inferredUserCount
                ))
                .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(summary.coverage.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

    private var inferredUserCount: Int {
        summary.sessions.isEmpty ? 0 : 1
    }

    private var lowerRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let issue = summary.configReport.issues.first, summary.sessions.isEmpty {
                emptyState(issue)
            } else {
                ForEach(Array(summary.sessionAutopsies.prefix(3).enumerated()), id: \.element.id) { index, autopsy in
                    infoRow(index == 0 ? "Top session" : "Session \(index + 1)", value: autopsyText(autopsy))
                }

                if summary.sessionAutopsies.count > 3 {
                    infoRow("More", value: "\(summary.sessionAutopsies.count - 3) more sessions in local history")
                }

                if let top = summary.projects.first {
                    infoRow("Top project", value: "\(top.displayName) · \(compactTokens(top.tokens.totalTokens)) indexed tokens")
                }

                if let model = summary.modelSummaries.first {
                    infoRow("Top model", value: "\(model.model) · \(compactTokens(model.tokens.totalTokens))")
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

    private func metric(_ title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.tint)

            Text(value)
                .font(.title3.weight(.semibold))
                .contentTransition(.numericText())

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
    }

    private func issueRow(_ issue: CodexLocalConfigIssue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            infoRow(issue.title, value: issue.detail)

            if issue.kind == .missingSessionData, let grantAccess {
                Button("Grant Sessions Access", action: grantAccess)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    private func autopsyText(_ autopsy: CodexLocalSessionAutopsy) -> String {
        let project = autopsy.projectName ?? "Unknown project"
        let share = Int(autopsy.totalSharePercent.rounded())
        return "\(project) · \(autopsy.model) · \(compactTokens(autopsy.tokens.totalTokens)) · \(share)%"
    }

    private func compactTokens(_ value: Int) -> String {
        if value >= 1_000_000 {
            return "\(Int((Double(value) / 1_000_000).rounded()))M"
        }
        if value >= 1_000 {
            return "\(Int((Double(value) / 1_000).rounded()))K"
        }
        return "\(value)"
    }
}
#endif
