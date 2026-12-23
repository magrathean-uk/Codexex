#if os(macOS)
import Foundation
import CodexMeterCore

/// The support report copied from Settings. It is anonymous aggregate status: versions, which
/// sources answer, how old the latest reading is, and allowance used and remaining. It carries no
/// email, project name, model name, folder path or other local label.
enum CodexDiagnosticsReport {
    /// The category headings in the report, in order. Settings describes exactly these.
    static let categories = [
        "Version", "Refresh", "Sources", "Allowance", "Forecast", "Local activity",
    ]

    static let scopeDescription =
        "Copies a plain-text report with the app version, refresh state, which sources are available, "
        + "the age of the latest reading, allowance used and remaining for each window, and counts of "
        + "local activity. It leaves out your email, project names, folder paths and other local labels."

    static let unknown = "unknown"
    static let unavailable = "unavailable"
}

extension CodexMenuBarModel {
    func diagnosticsReport(now: Date) -> String {
        let iso = ISO8601DateFormatter()
        var lines: [String] = ["Codexex Diagnostics"]

        lines.append("Version")
        lines.append("  App: \(Bundle.main.codexexVersionString)")
        lines.append("  Generated: \(iso.string(from: now))")
        lines.append("  Data: \(previewModeEnabled ? "sample data, not a live reading" : "live")")

        let freshness = CodexQuotaFreshness(
            observedAt: lastUpdatedAt,
            ageLimit: max(Double(refreshIntervalSeconds * 2 + 60), 15 * 60),
            refreshFailed: dashboard.lastError != nil
        )
        lines.append("Refresh")
        lines.append("  Latest reading: \(observationText(freshness, now: now, formatter: iso))")
        lines.append("  Refreshing now: \(isRefreshing ? "yes" : "no")")
        lines.append("  Last refresh failed: \(dashboard.lastError != nil ? "yes" : "no")")
        lines.append("  Stale: \(isDataStale ? "yes" : "no")")
        lines.append("  Auto refresh: \(autoRefreshEnabled ? "on, every \(refreshIntervalSeconds) s" : "off")")
        if let error = lastError {
            lines.append("  Last error: \(CodexSensitiveRedactor.redacted(error))")
        }

        lines.append("Sources")
        lines.append("  ChatGPT subscription: \(subscriptionSourceText)")
        lines.append("  OpenAI API: \(apiMonitor.hasKey ? (apiMonitor.isValidated ? "connected" : "saved, not verified") : "not connected")")
        lines.append("  Local activity: \(localSourceText)")
        if previewModeEnabled == false, let usageHistoryFailure {
            lines.append("  History: \(CodexDiagnosticsReport.unavailable). \(CodexSensitiveRedactor.redacted(usageHistoryFailure))")
        } else {
            lines.append("  History readings: \(usageHistory.count)")
        }

        lines.append("Allowance")
        lines.append(contentsOf: allowanceLines(now: now, formatter: iso))

        lines.append("Forecast")
        lines.append("  Weekly: \(forecastText)")

        lines.append("Local activity")
        lines.append(contentsOf: localActivityLines)

        return lines.joined(separator: "\n")
    }

    private var subscriptionSourceText: String {
        if previewModeEnabled { return "sample data" }
        if isSignedIn { return snapshot == nil ? "connected, no reading yet" : "connected" }
        return hasResolvedAuthState ? "not connected" : "checking"
    }

    private func observationText(_ freshness: CodexQuotaFreshness, now: Date, formatter: ISO8601DateFormatter) -> String {
        switch freshness.observation(at: now) {
        case .never:
            return "none yet"
        case .fresh(let age):
            return "\(formatter.string(from: now.addingTimeInterval(-age))), \(CodexTimeText.relativeDuration(from: now, to: now.addingTimeInterval(-age))), within the freshness limit"
        case .aged(let age):
            return "\(formatter.string(from: now.addingTimeInterval(-age))), \(CodexTimeText.relativeDuration(from: now, to: now.addingTimeInterval(-age))), older than the freshness limit"
        case .implausiblyFuture:
            return "later than this device's clock"
        }
    }

    /// Used and remaining are both named. An absent window is unavailable, never zero; an absent
    /// reset is unknown, never a date.
    private func allowanceLines(now: Date, formatter: ISO8601DateFormatter) -> [String] {
        guard let limit = snapshot?.codexLimit else {
            return ["  No allowance reading \(CodexDiagnosticsReport.unavailable)"]
        }
        let periods = limit.resolvedPeriods
        let otherName = periods.unknown.flatMap { $0.windowDurationMinutes == nil ? nil : $0.windowText }
            ?? "Unknown period"
        let sample = previewModeEnabled ? " (sample)" : ""
        return [
            ("5-hour", periods.fiveHour),
            ("Weekly", periods.weekly),
            (otherName, periods.unknown),
        ].compactMap { name, window -> String? in
            if window == nil, name == otherName { return nil }
            guard let window else { return "  \(name): \(CodexDiagnosticsReport.unavailable)" }
            return "  \(name): \(window.percentText(.used)) used, \(window.percentText(.left)) left, "
                + "reset \(resetText(window.resetsAt, now: now, formatter: formatter))\(sample)"
        }
    }

    private func resetText(_ date: Date?, now: Date, formatter: ISO8601DateFormatter) -> String {
        switch CodexResetStatus(resetAt: date, now: now) {
        case .unavailable: CodexDiagnosticsReport.unknown
        case .passed: "passed, check again"
        case .upcoming(let date): formatter.string(from: date)
        }
    }

    private var forecastText: String {
        guard let forecast = usageInsights?.weeklyPace else { return CodexDiagnosticsReport.unavailable }
        let current = CodexQuotaPercentFormatter.text(usedPercent: forecast.currentPercent, direction: .used)
        let projected = CodexQuotaPercentFormatter.projectedText(projectedUsedPercent: forecast.projectedPercentAtReset)
        return "\(forecast.confidence.label), \(current) used so far, \(projected) used at reset"
    }

    private var localSourceText: String {
        if previewModeEnabled { return "sample data" }
        let presentation = CodexLocalUsagePresentation.resolve(
            summary: localUsageSummary, loadState: localUsageLoadState)
        switch presentation.state {
        case .notChecked: return "not checked"
        case .loading: return "indexing"
        case .recent: return "recent sessions indexed"
        case .complete: return "all sessions indexed"
        case .noSessions(let filesFound): return filesFound ? "no token usage found" : "no sessions found"
        case .unavailable: return CodexDiagnosticsReport.unavailable
        }
    }

    /// Counts only. A measured zero reads as 0; no reading reads as unavailable.
    private var localActivityLines: [String] {
        guard previewModeEnabled == false, let summary = localUsageSummary else {
            return ["  Counts: \(CodexDiagnosticsReport.unavailable)"]
        }
        return [
            "  Sessions: \(summary.sessions.count)",
            "  Folders: \(summary.projects.count)",
            "  Indexed tokens: \(summary.total.totalTokens)",
            "  Coverage: \(summary.coverage.label)",
            "  Attribution: \(summary.attributionConfidence.level.rawValue)",
        ]
    }
}
#endif
