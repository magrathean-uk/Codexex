import Foundation

public enum CodexLocalUsageAggregator {
    /// Signals and the context percentage describe current work, so older rows do not count for them.
    private static let recentInterval: TimeInterval = 24 * 60 * 60
    /// A clock may run a little ahead. A row from further ahead has a wrong time and is not recent.
    static let futureTolerance: TimeInterval = 5 * 60

    /// `summaryOfSameEntries` is an earlier summary of exactly these rows. Only what depends on the
    /// age of a row is then computed again.
    public static func snapshot(
        entries: [CodexLocalUsageEntry],
        dataPath: String,
        capturedAt: Date = Date(),
        configReport: CodexLocalConfigReport = CodexLocalConfigReport(severity: .ok, issues: []),
        coverage: CodexLocalUsageCoverage = .unknown,
        summaryOfSameEntries earlier: CodexLocalUsageSummary? = nil
    ) -> CodexLocalUsageSummary {
        let latest = entries.max { $0.timestamp < $1.timestamp }
        let sessions = earlier?.sessions ?? sessionSummaries(from: entries)
        let total = earlier?.total ?? periodSummary(for: entries)
        let recentEntries = entries.filter {
            (-futureTolerance...recentInterval).contains(capturedAt.timeIntervalSince($0.timestamp))
        }
        let latestContextWindowPercent = recentEntries
            .compactMap { entry -> (Date, Double)? in
                guard let percent = entry.rateLimits?.contextWindowPercent else { return nil }
                return (entry.timestamp, percent)
            }
            .max { lhs, rhs in lhs.0 < rhs.0 }?
            .1

        return CodexLocalUsageSummary(
            capturedAt: capturedAt,
            dataPath: dataPath,
            total: total,
            sessions: sessions,
            projects: earlier?.projects ?? projectSummaries(from: entries),
            modelSummaries: earlier?.modelSummaries ?? modelSummaries(from: entries),
            wasteSignals: wasteSignals(recentEntries: recentEntries),
            configReport: configReport,
            latestProjectName: latest?.projectPath.map(projectDisplayName),
            latestModel: latest?.model,
            contextWindowPercent: latestContextWindowPercent,
            sessionAutopsies: earlier?.sessionAutopsies
                ?? sessionAutopsies(from: sessions, totalTokens: total.totalTokens),
            attributionConfidence: earlier?.attributionConfidence ?? attributionConfidence(entries: entries),
            coverage: coverage
        )
    }

    private static func periodSummary(for entries: [CodexLocalUsageEntry]) -> CodexLocalUsagePeriodSummary {
        CodexLocalUsagePeriodSummary(
            entryCount: entries.count,
            tokens: entries.reduce(.zero) { $0.adding($1.tokens) }
        )
    }

    private static func sessionSummaries(from entries: [CodexLocalUsageEntry]) -> [CodexLocalSessionSummary] {
        Dictionary(grouping: entries, by: \.sessionID)
            .map { sessionID, values in
                // Groups are non-empty. A stable sort used the last row at a tied end time.
                var latest = values[0]
                var start = latest.timestamp
                for row in values.dropFirst() {
                    start = min(start, row.timestamp)
                    if row.timestamp >= latest.timestamp { latest = row }
                }
                return CodexLocalSessionSummary(
                    id: sessionID,
                    projectPath: latest.projectPath,
                    latestModel: latest.model,
                    startedAt: start,
                    lastActivityAt: latest.timestamp,
                    entryCount: values.count,
                    commandCount: values.reduce(0) { codexSaturatingNonnegativeAdd($0, $1.commandCount) },
                    tokens: values.reduce(.zero) { $0.adding($1.tokens) }
                )
            }
            .sorted { lhs, rhs in
                if lhs.tokens.totalTokens != rhs.tokens.totalTokens {
                    return lhs.tokens.totalTokens > rhs.tokens.totalTokens
                }
                return lhs.lastActivityAt > rhs.lastActivityAt
            }
    }

    private static func projectSummaries(from entries: [CodexLocalUsageEntry]) -> [CodexLocalProjectSummary] {
        let withProject = entries.compactMap { entry -> (String, CodexLocalUsageEntry)? in
            guard let path = entry.projectPath else { return nil }
            return (path, entry)
        }

        return Dictionary(grouping: withProject, by: { $0.0 })
            .map { path, pairs in
                let values = pairs.map(\.1)
                let latest = values.max { $0.timestamp < $1.timestamp }!
                return CodexLocalProjectSummary(
                    id: path,
                    displayName: projectDisplayName(path),
                    path: path,
                    latestModel: latest.model,
                    lastActivityAt: latest.timestamp,
                    sessionCount: Set(values.map(\.sessionID)).count,
                    commandCount: values.reduce(0) { codexSaturatingNonnegativeAdd($0, $1.commandCount) },
                    tokens: values.reduce(.zero) { $0.adding($1.tokens) }
                )
            }
            .sorted { lhs, rhs in
                if lhs.tokens.totalTokens != rhs.tokens.totalTokens {
                    return lhs.tokens.totalTokens > rhs.tokens.totalTokens
                }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
    }

    private static func modelSummaries(from entries: [CodexLocalUsageEntry]) -> [CodexLocalModelSummary] {
        Dictionary(grouping: entries, by: \.model)
            .map { model, values in
                CodexLocalModelSummary(
                    model: model,
                    entryCount: values.count,
                    tokens: values.reduce(.zero) { $0.adding($1.tokens) }
                )
            }
            .sorted { lhs, rhs in
                if lhs.tokens.totalTokens != rhs.tokens.totalTokens {
                    return lhs.tokens.totalTokens > rhs.tokens.totalTokens
                }
                return lhs.model.localizedCaseInsensitiveCompare(rhs.model) == .orderedAscending
            }
    }

    /// Every request sends the whole session again, so the limits count tokens without the cached input.
    private static func wasteSignals(recentEntries: [CodexLocalUsageEntry]) -> [CodexLocalWasteSignal] {
        var signals: [CodexLocalWasteSignal] = []
        let tokens = recentEntries.reduce(CodexLocalTokenUsage.zero) { $0.adding($1.tokens) }
        let sessions = sessionSummaries(from: recentEntries)

        if tokens.uncachedTokens >= 50_000 && tokens.cacheHitRate >= 0.95 {
            signals.append(
                CodexLocalWasteSignal(
                    id: "high-cache-read",
                    kind: .highCacheRead,
                    title: "High cache read",
                    detail: "\(Int((tokens.cacheHitRate * 100).rounded()))% of the input came from the cache. Long sessions send their history again with each request."
                )
            )
        }

        if let heavyToolSession = sessions.first(where: { $0.commandCount >= 10 }) {
            signals.append(
                CodexLocalWasteSignal(
                    id: "tool-loop-\(heavyToolSession.id)",
                    kind: .toolLoop,
                    title: "Tool loop",
                    detail: "\(heavyToolSession.commandCount) shell/tool completions in one session."
                )
            )
        }

        if let overkill = recentEntries.first(where: {
            $0.model.localizedCaseInsensitiveContains("max")
            && $0.tokens.uncachedTokens >= 50_000
            && Double($0.tokens.outputTokens) / Double($0.tokens.uncachedTokens) < 0.02
        }) {
            signals.append(
                CodexLocalWasteSignal(
                    id: "model-overkill-\(overkill.model)",
                    kind: .modelOverkill,
                    title: "Model overkill",
                    detail: "\(overkill.model) used \(compactTokens(overkill.tokens.uncachedTokens)) uncached tokens in one request for a small output."
                )
            )
        }

        if let heavySession = sessions.first(where: { $0.tokens.uncachedTokens >= 150_000 }) {
            signals.append(
                CodexLocalWasteSignal(
                    id: "heavy-session-\(heavySession.id)",
                    kind: .heavySession,
                    title: "Heavy session",
                    detail: "\(projectDisplayName(heavySession.projectPath ?? "Unknown")) used \(compactTokens(heavySession.tokens.uncachedTokens)) uncached tokens in the last 24 hours."
                )
            )
        }

        // Keep the first qualifying row at a tied time, as in the previous stable sort.
        var spike: CodexLocalUsageEntry?
        for row in recentEntries where row.tokens.uncachedTokens >= 75_000 {
            if let spike, row.timestamp <= spike.timestamp { continue }
            spike = row
        }
        if let spike {
            signals.append(
                CodexLocalWasteSignal(
                    id: "sudden-spike-\(spike.id)",
                    kind: .suddenSpike,
                    title: "Sudden spike",
                    detail: "\(compactTokens(spike.tokens.uncachedTokens)) uncached tokens in one request."
                )
            )
        }

        return signals.sorted { lhs, rhs in
            signalPriority(lhs.kind) > signalPriority(rhs.kind)
        }
    }

    private static func sessionAutopsies(
        from sessions: [CodexLocalSessionSummary],
        totalTokens: Int
    ) -> [CodexLocalSessionAutopsy] {
        sessions.map { session in
            let share = totalTokens > 0
                ? (Double(session.tokens.totalTokens) / Double(totalTokens)) * 100
                : 0
            return CodexLocalSessionAutopsy(
                id: session.id,
                projectName: session.projectPath.map(projectDisplayName),
                model: session.latestModel,
                tokens: session.tokens,
                totalSharePercent: share,
                commandCount: session.commandCount,
                entryCount: session.entryCount,
                lastActivityAt: session.lastActivityAt
            )
        }
    }

    private static func attributionConfidence(entries: [CodexLocalUsageEntry]) -> CodexLocalAttributionConfidence {
        guard entries.isEmpty == false else {
            return .unknown
        }

        let hasMissingContext = entries.contains { entry in
            entry.projectPath?.nilIfEmpty == nil || entry.model.nilIfEmpty == nil || entry.model == "unknown"
        }

        if hasMissingContext {
            return CodexLocalAttributionConfidence(
                level: .partial,
                title: "Partial confidence",
                detail: "Some local session rows are missing folder or model context."
            )
        }

        return CodexLocalAttributionConfidence(
            level: .high,
            title: "High confidence",
            detail: "Official local Codex session logs provide session, folder, and model burn. Per-user ownership is not claimed."
        )
    }

    private static func projectDisplayName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent.nilIfEmpty ?? path
    }

    /// Compact forms keep three significant digits and never round across a unit boundary.
    public static func compactTokens(_ value: Int) -> String {
        guard value >= 1_000 else { return String(max(value, 0)) }
        let units: [(suffix: String, size: Double)] = [("K", 1e3), ("M", 1e6), ("B", 1e9)]
        let index = value >= 1_000_000_000 ? 2 : value >= 1_000_000 ? 1 : 0
        let scaled = Double(value) / units[index].size
        let decimals = scaled < 10 ? 2 : scaled < 100 ? 1 : 0
        let factor = pow(10.0, Double(decimals))
        let rounded = (scaled * factor).rounded() / factor
        // Rounding up to 1000 would read as the next unit (1000K for 999,999). Keep the lower
        // unit and its extra digits instead.
        if rounded >= 1000 {
            let floored = (scaled * 1000).rounded(.down) / 1000
            return trimmed(floored, decimals: 3) + units[index].suffix
        }
        return trimmed(rounded, decimals: decimals) + units[index].suffix
    }

    private static func trimmed(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    private static func signalPriority(_ kind: CodexLocalWasteSignalKind) -> Int {
        switch kind {
        case .heavySession:
            return 50
        case .suddenSpike:
            return 40
        case .modelOverkill:
            return 30
        case .toolLoop:
            return 20
        case .highCacheRead:
            return 10
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
