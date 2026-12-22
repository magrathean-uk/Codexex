import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

final class CodexLocalIntelligenceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testSummaryShowsLikelyRangeForSafeForecast() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: nil
        )

        XCTAssertEqual(summary?.severity, .safe)
        XCTAssertEqual(summary?.title, "Safe")
        XCTAssertEqual(summary?.message, "Likely 42-58% by reset.")
        XCTAssertEqual(summary?.supportingValue, "42-58%")
    }

    func testSummaryDoesNotPromoteZeroProjectionAsLikelyByReset() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .safe, lower: 0, upper: 0, current: 0),
            localUsage: nil
        )

        XCTAssertEqual(summary?.severity, .safe)
        XCTAssertEqual(summary?.title, "Safe")
        XCTAssertEqual(summary?.message, "No weekly pressure yet.")
        XCTAssertEqual(summary?.supportingValue, "Low")
    }

    func testBurnSignalRaisesSafeForecastToWatch() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: makeLocalUsage(signal: .heavySession)
        )

        XCTAssertEqual(summary?.severity, .watch)
        XCTAssertEqual(summary?.title, "Watch")
        XCTAssertEqual(summary?.message, "Likely 42-58% by reset. Heavy session detected.")
        XCTAssertEqual(summary?.supportingDetail, "Codexex used 160K tokens.")
    }

    func testPopupHeaderDoesNotClipLongLocalDetailIntoSummaryLine() {
        let summary = CodexLocalIntelligence.popupSummary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: makeLocalUsage(signal: .heavySession),
            fallback: nil
        )

        XCTAssertEqual(summary?.popupHeaderText.primary, "Likely 42-58% by reset.")
        XCTAssertEqual(summary?.popupHeaderText.secondary, "Heavy session detected.")
        XCTAssertFalse(summary?.popupHeaderText.secondary.contains("AI") ?? true)
        XCTAssertFalse(summary?.popupHeaderText.secondary.contains("tokens") ?? true)
        XCTAssertFalse(summary?.popupHeaderText.secondary.contains("...") ?? true)
    }

    func testDangerForecastKeepsDangerTitle() {
        let summary = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .danger, lower: 92, upper: 108),
            localUsage: makeLocalUsage(signal: .toolLoop)
        )

        XCTAssertEqual(summary?.severity, .risk)
        XCTAssertEqual(summary?.title, "Danger")
        XCTAssertEqual(summary?.message, "Likely 92-108% by reset. Tool loop detected.")
    }

    func testCautionForecastWithoutCurrentCycleEvidenceDoesNotRaiseWatch() {
        let insights = makeInsights(tone: .caution, lower: 60, upper: 90, evidence: .noCurrentCycle)
        let summary = CodexLocalIntelligence.summary(insights: insights, localUsage: nil)

        XCTAssertEqual(summary?.severity, .tooEarly)
        XCTAssertNotEqual(summary?.title, "Watch")
    }

    func testLocalSignalCannotRaiseSeverityWithoutMeasuredPressure() {
        let unmeasured = CodexLocalIntelligence.summary(
            insights: makeInsights(tone: .caution, lower: 60, upper: 90, evidence: .noCurrentCycle),
            localUsage: makeLocalUsage(signal: .heavySession)
        )
        XCTAssertEqual(unmeasured?.severity, .tooEarly)

        let localOnly = CodexLocalIntelligence.summary(insights: nil, localUsage: makeLocalUsage(signal: .heavySession))
        XCTAssertEqual(localOnly?.severity, .tooEarly)
    }

    func testMeasuredFiveHourPressureOutranksCalmerLocalSummary() {
        let fallback = PopupSummaryPresentation(
            severity: .risk, title: "Risk", message: "Short-term pressure is unusually high.",
            supportingLabel: "5-hour pressure", supportingValue: "95% used", supportingDetail: nil
        )
        let summary = CodexLocalIntelligence.popupSummary(
            insights: makeInsights(tone: .safe, lower: 42, upper: 58),
            localUsage: nil,
            fallback: fallback
        )
        XCTAssertEqual(summary?.severity, .risk)
    }

    // MARK: First readings and used-up weeks, from the reading to the popup

    private func popupSummary(
        weeklyUsed: Double,
        fiveHourUsed: Double = 20,
        elapsedHours: Double,
        recorded: Bool = true,
        localUsage: CodexLocalUsageSummary? = nil,
        email: String = "person@example.invalid"
    ) -> PopupSummaryPresentation? {
        let weekly = CodexQuotaWindow(
            usedPercent: weeklyUsed,
            windowDurationMinutes: 10_080,
            resetsAt: now.addingTimeInterval((168 - elapsedHours) * 3_600)
        )
        let snapshot = CodexSnapshot(
            capturedAt: now,
            executablePath: "/Applications/Codexex.app",
            account: CodexAccount(authType: "chatGPT", email: email, planType: "PRO"),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: fiveHourUsed,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(2 * 3_600)
                    ),
                    secondary: weekly
                )
            ]
        )
        let sample = CodexUsageHistorySample(
            capturedAt: now,
            fiveHour: nil,
            weekly: CodexUsageHistoryWindow(from: weekly)
        )
        let insights = CodexUsageHistoryAnalytics.insights(
            snapshot: snapshot,
            samples: recorded ? [sample] : [],
            now: now
        )
        return CodexLocalIntelligence.popupSummary(
            insights: insights,
            localUsage: localUsage,
            fallback: PopupPresentation.summary(
                snapshot: snapshot,
                insights: insights,
                previewModeEnabled: false,
                hasRefreshIssue: false,
                showFiveHour: true
            )
        )
    }

    func testLearningAWeekRaisesNoSeverity() {
        XCTAssertEqual(popupSummary(weeklyUsed: 1, elapsedHours: 1)?.severity, .tooEarly)
        XCTAssertEqual(popupSummary(weeklyUsed: 30, elapsedHours: 72)?.severity, .tooEarly)
        XCTAssertEqual(popupSummary(weeklyUsed: 30, elapsedHours: 72, recorded: false)?.severity, .tooEarly)
        XCTAssertEqual(
            popupSummary(weeklyUsed: 30, elapsedHours: 72, localUsage: makeLocalUsage(signal: .heavySession))?.severity,
            .tooEarly
        )
    }

    func testFiveHourPressureShowsWhileTheWeekIsStillLearning() {
        let summary = popupSummary(weeklyUsed: 1, fiveHourUsed: 95, elapsedHours: 1)

        XCTAssertEqual(summary?.severity, .risk)
        XCTAssertEqual(summary?.kind, .fiveHour)
        XCTAssertEqual(summary?.supportingValue, "95% used")
    }

    func testUsedUpWeekIsNamedInsteadOfForecast() {
        for recorded in [true, false] {
            let summary = popupSummary(weeklyUsed: 100, elapsedHours: 72, recorded: recorded)

            XCTAssertEqual(summary?.severity, .risk)
            XCTAssertEqual(summary?.kind, .weeklyUsedUp)
            XCTAssertEqual(summary?.popupHeaderText, PopupSummaryHeaderText(primary: "Weekly allowance is used up.", secondary: ""))
        }
    }

    // MARK: Snooze

    func testSnoozeLastsWhileTheRangeMovesAndEndsForAnotherWarning() throws {
        func popup(
            _ insights: CodexUsageInsights,
            localUsage: CodexLocalUsageSummary? = nil
        ) throws -> PopupSummaryPresentation {
            try XCTUnwrap(CodexLocalIntelligence.popupSummary(insights: insights, localUsage: localUsage, fallback: nil))
        }
        let snoozed = try popup(makeInsights(tone: .caution, lower: 84, upper: 98))
        let moved = try popup(makeInsights(tone: .caution, lower: 85, upper: 99))
        let activity = try popup(makeInsights(tone: .safe, lower: 42, upper: 58), localUsage: makeLocalUsage(signal: .heavySession))

        XCTAssertNotEqual(snoozed.message, moved.message)
        XCTAssertEqual(CodexSummarySnooze.fingerprint(for: snoozed), CodexSummarySnooze.fingerprint(for: moved))
        XCTAssertEqual(activity.severity, snoozed.severity)
        XCTAssertNotEqual(CodexSummarySnooze.fingerprint(for: activity), CodexSummarySnooze.fingerprint(for: snoozed))
    }

    func testSnoozedActivityDoesNotHideAnotherSignal() throws {
        func popup(_ signal: CodexLocalWasteSignalKind, lower: Double, upper: Double, current: Double = 40) throws -> PopupSummaryPresentation {
            try XCTUnwrap(CodexLocalIntelligence.popupSummary(
                insights: makeInsights(tone: .safe, lower: lower, upper: upper, current: current),
                localUsage: makeLocalUsage(signal: signal),
                fallback: nil
            ))
        }
        let heavy = try popup(.heavySession, lower: 42, upper: 58)
        let spike = try popup(.suddenSpike, lower: 42, upper: 58)
        XCTAssertEqual(heavy.kind, .localActivity)
        XCTAssertEqual(spike.kind, .localActivity)
        XCTAssertEqual(heavy.severity, spike.severity)
        XCTAssertNotEqual(CodexSummarySnooze.fingerprint(for: heavy), CodexSummarySnooze.fingerprint(for: spike))

        // The same signal stays snoozed while the forecast sentence changes.
        let moved = try popup(.heavySession, lower: 45, upper: 61)
        let unused = try popup(.heavySession, lower: 0, upper: 0, current: 0)
        for later in [moved, unused] {
            XCTAssertNotEqual(later.message, heavy.message)
            XCTAssertEqual(CodexSummarySnooze.fingerprint(for: later), CodexSummarySnooze.fingerprint(for: heavy))
        }
    }

    func testSnoozedForecastDoesNotHideAUsedUpWeek() throws {
        func popup(upper: Double, current: Double) throws -> PopupSummaryPresentation {
            let insights = makeInsights(tone: .danger, lower: 100, upper: upper, current: current)
            return try XCTUnwrap(CodexLocalIntelligence.popupSummary(insights: insights, localUsage: nil, fallback: nil))
        }
        let forecast = try popup(upper: 112, current: 80)
        let usedUp = try popup(upper: 100, current: 100)

        XCTAssertEqual(forecast.severity, usedUp.severity)
        XCTAssertNotEqual(CodexSummarySnooze.fingerprint(for: forecast), CodexSummarySnooze.fingerprint(for: usedUp))
    }

    func testSnoozeDoesNotReachAnotherAccount() throws {
        func fingerprint(email: String) throws -> String {
            let summary = popupSummary(weeklyUsed: 1, fiveHourUsed: 95, elapsedHours: 1, email: email)
            return CodexSummarySnooze.fingerprint(for: try XCTUnwrap(summary))
        }

        XCTAssertEqual(try fingerprint(email: "person@example.invalid"), try fingerprint(email: "person@example.invalid"))
        XCTAssertNotEqual(try fingerprint(email: "person@example.invalid"), try fingerprint(email: "other@example.invalid"))
    }

    private func makeInsights(
        tone: CodexUsageForecast.Tone,
        lower: Double,
        upper: Double,
        current: Double = 40,
        evidence: CodexForecastEvidence = .currentCycle
    ) -> CodexUsageInsights {
        CodexUsageInsights(
            weeklyPace: CodexUsageForecast(
                message: "Projected \(Int(upper.rounded()))% by reset",
                tone: tone,
                confidence: .stable,
                currentPercent: current,
                projectedPercentAtReset: upper,
                paceVariancePercent: nil,
                sampleCount: 6,
                resetAt: now.addingTimeInterval(2 * 24 * 60 * 60),
                detail: "6 samples",
                likelyLowerPercent: lower,
                likelyUpperPercent: upper,
                evidence: evidence
            ),
            fiveHourPressure: CodexUsageInsightRow(
                title: "5-hour pressure",
                message: "24% used",
                detail: "resets in 2h",
                tone: .safe
            ),
            recentPeaks: CodexUsageInsightRow(
                title: "Recent peaks",
                message: "5H 24% · W 40%",
                detail: "Last 24h / 7d",
                tone: .safe
            )
        )
    }

    private func makeLocalUsage(signal: CodexLocalWasteSignalKind) -> CodexLocalUsageSummary {
        let tokens = CodexLocalTokenUsage(
            inputTokens: 150_000,
            cachedInputTokens: 90_000,
            outputTokens: 8_000,
            reasoningOutputTokens: 2_000,
            totalTokens: 160_000
        )
        let period = CodexLocalUsagePeriodSummary(entryCount: 1, tokens: tokens)
        let (title, detail): (String, String) = switch signal {
        case .toolLoop:
            ("Tool loop", "12 shell/tool completions in one session.")
        case .suddenSpike:
            ("Sudden spike", "80K tokens in one turn.")
        default:
            ("Heavy session", "Codexex used 160K tokens.")
        }
        let wasteSignal = CodexLocalWasteSignal(id: signal.rawValue, kind: signal, title: title, detail: detail)
        return CodexLocalUsageSummary(
            capturedAt: now,
            dataPath: "/Users/me/.codex/sessions",
            total: period,
            today: period,
            week: period,
            sessions: [],
            projects: [],
            modelSummaries: [],
            fiveHourBlocks: [],
            wasteSignals: [wasteSignal],
            configReport: CodexLocalConfigReport(severity: .ok, issues: []),
            latestProjectName: "Codexex",
            latestModel: "gpt-5.1-codex-max",
            contextWindowPercent: nil
        )
    }
}
