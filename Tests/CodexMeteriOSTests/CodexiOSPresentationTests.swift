import XCTest
import CodexMeterCore
@testable import Codexex

final class CodexiOSPresentationTests: XCTestCase {
    @MainActor func testMissingWeeklyIsNotReplacedByFiveHour() {
        let limit = CodexLimit(
            id: "codex",
            rawLimitName: "Codex",
            bucket: .codex,
            primary: CodexQuotaWindow(
                usedPercent: 80,
                windowDurationMinutes: 300,
                resetsAt: nil
            ),
            secondary: nil
        )

        let periods = CodexiOSResetDashboardView.periods(for: limit)
        XCTAssertNil(periods.weekly)
        XCTAssertEqual(periods.fiveHour?.usedPercent, 80)
    }

    @MainActor func testMissingLimitAndMonthlyOnlyReadingAreDistinct() {
        XCTAssertTrue(CodexiOSResetDashboardView.periods(for: nil).isEmpty)
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let month = CodexQuotaWindow(usedPercent: 0, windowDurationMinutes: 43_200, resetsAt: reset)
        let limit = CodexLimit(id: "codex", rawLimitName: nil, bucket: .codex, primary: month, secondary: nil)
        let periods = CodexiOSResetDashboardView.periods(for: limit)
        XCTAssertFalse(periods.isEmpty)
        XCTAssertNil(periods.fiveHour)
        XCTAssertNil(periods.weekly)
        XCTAssertEqual(periods.unknown, month)
    }

    @MainActor func testAllowanceSummaryKeepsPeriodAmountAndResetInOrder() {
        XCTAssertEqual(
            CodexiOSResetDashboardView.periodSummary(
                name: "5-hour", percentage: "4% left", reset: "Reset time unavailable"
            ),
            "5-hour allowance, 4% left, Reset time unavailable"
        )
        XCTAssertEqual(
            CodexiOSResetDashboardView.periodSummary(
                name: "Weekly", percentage: "28% used", reset: "Resets Friday at 10:00 · in 2 days"
            ),
            "Weekly allowance, 28% used, Resets Friday at 10:00 · in 2 days"
        )
    }

    @MainActor func testAllowancePercentageRespectsUsedPreferenceForEachWindow() throws {
        let limit = makeLimit(fiveHourUsed: 96, weeklyUsed: 28)
        let periods = CodexiOSResetDashboardView.periods(for: limit)
        let fiveHour = try XCTUnwrap(periods.fiveHour)
        let weekly = try XCTUnwrap(periods.weekly)
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: fiveHour, showUsed: false), "4% left")
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: weekly, showUsed: false), "72% left")
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: fiveHour, showUsed: true), "96% used")
        XCTAssertEqual(CodexiOSResetDashboardView.percentageText(for: weekly, showUsed: true), "28% used")
    }

    @MainActor func testUnknownResetHasExplicitText() {
        XCTAssertEqual(
            CodexiOSResetDashboardView.resetText(for: nil, now: Date()),
            "Reset time unavailable"
        )
    }

    @MainActor func testExpiredResetKeepsLastCheckAndSaysCheckAgain() throws {
        let captured = Date(timeIntervalSince1970: 1_700_000_000)
        let reset = captured.addingTimeInterval(3600)
        let now = reset.addingTimeInterval(60)
        let message = try XCTUnwrap(CodexiOSResetDashboardView.staleMessage(
            capturedAt: captured, resetDates: [nil, reset], error: nil, retryAvailableAt: nil, now: now
        ))
        XCTAssertTrue(message.contains("last check"))
        XCTAssertTrue(message.contains("Checked"))
        XCTAssertTrue(message.contains("Refresh"))
        XCTAssertEqual(CodexiOSResetDashboardView.resetText(for: reset, now: now), "Reset passed · check again")
    }

    /// Ten minutes after the check its age says nothing yet, so only the reset can make it old.
    @MainActor func testAResetMakesARecentReadingStaleFromItsExactTimeOn() {
        let captured = Date(timeIntervalSince1970: 1_700_000_000)
        let reset = captured.addingTimeInterval(600)
        let later = reset.addingTimeInterval(86_400)
        func isStale(_ resetDates: [Date?], at now: Date) -> Bool {
            CodexiOSResetDashboardView.staleMessage(
                capturedAt: captured, resetDates: resetDates, error: nil, retryAvailableAt: nil, now: now
            ) != nil
        }
        for (offset, passed) in [(-1.0, false), (0, true), (1, true)] {
            let now = reset.addingTimeInterval(offset)
            XCTAssertEqual(isStale([reset, later], at: now), passed, "5-hour reset, \(offset) s")
            XCTAssertEqual(isStale([later, reset], at: now), passed, "Weekly reset, \(offset) s")
            XCTAssertEqual(isStale([nil, reset], at: now), passed, "Only one reset known, \(offset) s")
            XCTAssertEqual(CodexiOSResetDashboardView.resetText(for: reset, now: now) == CodexTimeText.resetPassed, passed)
            XCTAssertFalse(isStale([nil, nil], at: now), "No reset, \(offset) s")
            XCTAssertFalse(isStale([later], at: now), "Reset still ahead, \(offset) s")
        }
    }

    @MainActor func testAgeAloneMakesAReadingStaleAtTheLimit() {
        let captured = Date(timeIntervalSince1970: 1_700_000_000)
        for resets in [[nil], [captured.addingTimeInterval(86_400)]] as [[Date?]] {
            for (age, isOld) in [(1_799.0, false), (1_800, true)] {
                let message = CodexiOSResetDashboardView.staleMessage(
                    capturedAt: captured, resetDates: resets, error: nil, retryAvailableAt: nil,
                    now: captured.addingTimeInterval(age), ageLimit: 1_800
                )
                XCTAssertEqual(message != nil, isOld, "\(age) s")
            }
        }
    }

    @MainActor func testFreshAndUnknownResetDoNotInventStaleness() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let future = now.addingTimeInterval(3600)
        for reset in [future, nil] {
            XCTAssertNil(CodexiOSResetDashboardView.staleMessage(
                capturedAt: now, resetDates: [reset], error: nil, retryAvailableAt: nil, now: now
            ))
        }
        XCTAssertTrue(CodexiOSResetDashboardView.resetText(for: future, now: now).hasSuffix("in 1 h"))
    }

    @MainActor func testOldObservationIsStaleEvenWithoutErrorOrPassedReset() {
        let captured = Date(timeIntervalSince1970: 1_700_000_000)
        let now = captured.addingTimeInterval(3 * 3600)
        XCTAssertNotNil(CodexiOSResetDashboardView.staleMessage(
            capturedAt: captured, resetDates: [now.addingTimeInterval(86_400)], error: nil, retryAvailableAt: nil, now: now
        ))
    }

    @MainActor func testStaleRateLimitShowsReasonAndRetryTimeUntilCooldownEnds() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let retry = now.addingTimeInterval(90)
        XCTAssertTrue(CodexiOSResetDashboardView.isRetryCoolingDown(until: retry, now: now))
        let message = try XCTUnwrap(CodexiOSResetDashboardView.staleMessage(
            capturedAt: now, resetDates: [], error: "Rate limited.", retryAvailableAt: retry, now: now
        ))
        XCTAssertTrue(message.contains("Rate limited."))
        XCTAssertTrue(message.contains(retry.formatted(date: .abbreviated, time: .standard)))
        XCTAssertFalse(message.contains("Use Refresh"))
        let summary = CodexiOSResetDashboardView.staleSummary(capturedAt: now, now: now)
        XCTAssertTrue(summary.hasPrefix("Checked"))
        XCTAssertFalse(summary.contains("Rate limited"))
        let details = CodexiOSResetDashboardView.staleDetails(error: "Rate limited.", retryAvailableAt: retry, now: now)
        XCTAssertTrue(details.contains("Rate limited."))
        XCTAssertTrue(details.contains(retry.formatted(date: .abbreviated, time: .standard)))
        XCTAssertFalse(details.contains("Use Refresh"))
        XCTAssertFalse(CodexiOSResetDashboardView.isRetryCoolingDown(until: retry, now: retry))
        let ready = try XCTUnwrap(CodexiOSResetDashboardView.staleMessage(
            capturedAt: now, resetDates: [], error: "Rate limited.", retryAvailableAt: retry, now: retry
        ))
        XCTAssertTrue(ready.contains("Use Refresh"))
        XCTAssertTrue(CodexiOSResetDashboardView.staleDetails(error: "Rate limited.", retryAvailableAt: retry, now: retry).contains("Use Refresh"))
    }

    func testLiveActivityTextStaysTrueAfterMidnightAndDatesAnOldReading() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let locale = Locale(identifier: "en_GB")
        let evening = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-19T22:00:00Z"))
        let state = CodexLiveActivityAttributes.ContentState(
            weeklyPercentLeft: 68, weeklyUsedFraction: 0.32, weeklyResetAt: evening.addingTimeInterval(12 * 3_600),
            fiveHourPercentLeft: nil, fiveHourResetAt: nil, isStale: false, lastUpdatedAt: evening
        )
        func display(at now: Date, isStale: Bool = false) -> CodexLiveActivityDisplay {
            CodexLiveActivityDisplay(state: state, isStale: isStale, now: now, timeZone: utc, locale: locale)
        }

        let before = try XCTUnwrap(display(at: evening).rows.first?.resetText)
        XCTAssertEqual(before, display(at: evening.addingTimeInterval(3 * 3_600)).rows.first?.resetText)
        XCTAssertTrue(before.contains("20"), before)
        XCTAssertNil(display(at: evening).staleText)
        XCTAssertEqual(display(at: evening, isStale: true).staleText, "Update needed · Checked 22:00")
    }

    func testRedrawnActivityKeepsItsReadingAndOnlyALaterFailureMakesItStale() {
        let checked = Date(timeIntervalSince1970: 1_800_000_000)
        let state = CodexLiveActivityAttributes.ContentState(
            weeklyPercentLeft: 68, weeklyUsedFraction: 0.32, weeklyResetAt: checked.addingTimeInterval(86_400),
            fiveHourPercentLeft: 90, fiveHourResetAt: checked.addingTimeInterval(3_600), isStale: false,
            lastUpdatedAt: checked, fiveHourUsedFraction: 0.1
        )

        XCTAssertEqual(state.redrawn(showsUsedQuota: false, discreet: false), state)
        let discreet = state.redrawn(showsUsedQuota: true, discreet: true)
        XCTAssertTrue(discreet.discreetEnabled && discreet.displaysUsedQuota)
        XCTAssertFalse(discreet.isStale)
        for (offset, isStale) in [(-5.0, false), (5.0, true)] {
            let redrawn = state.redrawn(
                showsUsedQuota: false, discreet: false, failedCheckStartedAt: checked.addingTimeInterval(offset)
            )
            XCTAssertEqual(redrawn.isStale, isStale)
            XCTAssertEqual(redrawn.lastUpdatedAt, checked)
        }
    }

    func testImpossibleRelativeResetIsUnknownAndKeepsTheReading() throws {
        let captured = Date(timeIntervalSince1970: 1_800_000_000)
        // With and without an absolute time that is itself out of range.
        for absoluteReset in ["", "\"reset_at\": 1000000000000000,"] {
            let payload = """
            {"rate_limit": {
                "primary_window": {"used_percent": 20, "limit_window_seconds": 18000, "reset_after_seconds": 3600},
                "secondary_window": {"used_percent": 40, "limit_window_seconds": 604800, \(absoluteReset)
                    "reset_after_seconds": 1000000000000000000}
            }}
            """
            let snapshot = try CodexRateLimitPayloadMapper.snapshot(
                from: Data(payload.utf8),
                capturedAt: captured,
                account: CodexAccount(authType: "chatgpt", email: nil, planType: "PRO")
            )

            let weekly = try XCTUnwrap(snapshot.codexLimit?.weeklyWindow)
            XCTAssertEqual(weekly.usedPercent, 40)
            XCTAssertNil(weekly.resetsAt)
            XCTAssertEqual(snapshot.codexLimit?.fiveHourWindow?.resetsAt, captured.addingTimeInterval(3_600))
        }
    }

    func testHistoryFailureExplainsAnEmptySelectionThatStillHoldsOtherReadings() {
        let now = Date()
        let fiveHourOnly = CodexUsageHistorySample(
            capturedAt: now, fiveHour: .init(usedPercent: 15, windowDurationMinutes: 300, resetsAt: nil), weekly: nil
        )
        let old = historySample(at: now.addingTimeInterval(-31 * 86_400), used: 30)
        for mode in CodexiOSHistoryMode.allCases {
            for samples in [[], [fiveHourOnly], [old]] {
                let failed = emptyMessage(samples: samples, mode: mode, showFiveHour: false, now: now, failure: "disk")
                XCTAssertTrue(failed?.contains("could not be read or saved") == true, "\(mode), \(samples.count)")

                let recovered = emptyMessage(samples: samples, mode: mode, showFiveHour: false, now: now)
                XCTAssertNotNil(recovered)
                XCTAssertFalse(recovered?.contains("could not be read or saved") == true, "\(mode), \(samples.count)")
            }
            // A measured zero is a reading, so its chart stays.
            let zero = historySample(at: now, used: 0)
            XCTAssertNil(emptyMessage(samples: [zero], mode: mode, showFiveHour: false, now: now, failure: "disk"))
        }
        XCTAssertNil(emptyMessage(samples: [fiveHourOnly], mode: .dailyPeaks, showFiveHour: true, now: now, failure: "disk"))
    }

    func testHistoryNamesARealFailedReadAndSaveUntilTheyWorkAgain() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-message-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("usage-history.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        try Data("not json".utf8).write(to: file)
        let store = CodexUsageHistoryStore(fileURL: file)
        let start = Date()
        func check(minute: Double, email: String = "a@example.test") async -> [String?] {
            let now = start.addingTimeInterval(minute * 60)
            let snapshot = CodexSnapshot(
                capturedAt: now, executablePath: "test",
                account: CodexAccount(authType: "chatgpt", email: email, planType: "PRO"),
                limits: [
                    CodexLimit(
                        id: "codex", rawLimitName: nil, bucket: .codex,
                        primary: CodexQuotaWindow(usedPercent: 15, windowDurationMinutes: 300, resetsAt: nil),
                        secondary: nil
                    )
                ]
            )
            let result = await store.appendResult(snapshot: snapshot, now: now)
            XCTAssertFalse(result.samples.isEmpty)
            return CodexiOSHistoryMode.allCases.map {
                emptyMessage(samples: result.samples, mode: $0, showFiveHour: false, now: now, failure: result.failure)
            }
        }
        func namesFailure(_ messages: [String?]) -> [Bool] {
            messages.map { $0?.contains("could not be read or saved") == true }
        }

        let failedRead = await check(minute: 0)
        XCTAssertEqual(namesFailure(failedRead), [true, true])
        let afterRead = await check(minute: 20)
        XCTAssertEqual(namesFailure(afterRead), [false, false])

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let failedSave = await check(minute: 40)
        XCTAssertEqual(namesFailure(failedSave), [true, true])
        let otherAccount = await check(minute: 41, email: "b@example.test")
        XCTAssertEqual(namesFailure(otherAccount), [true, true])

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let afterSave = await check(minute: 60)
        XCTAssertEqual(namesFailure(afterSave), [false, false])
    }

    func testHistoryEmptyStatesExplainObservationsAndRefresh() {
        for mode in CodexiOSHistoryMode.allCases {
            let message = emptyMessage(samples: [], mode: mode, showFiveHour: true)
            XCTAssertNotNil(message)
            XCTAssertTrue(message?.contains("observations") == true)
            XCTAssertTrue(message?.contains("Refresh") == true)
        }
    }

    func testHistoryKeepsOneAndMultipleRealWeeklySamples() throws {
        let now = Date()
        let samples = [historySample(at: now.addingTimeInterval(-86_400), used: 23), historySample(at: now, used: 47)]
        for history in [Array(samples.suffix(1)), samples] {
            for mode in CodexiOSHistoryMode.allCases {
                XCTAssertNil(emptyMessage(samples: history, mode: mode, showFiveHour: false, now: now))
            }
            let month = try XCTUnwrap(CodexUsageHistoryAnalytics.monthlyHistory(from: history, series: .weekly, now: now))
            XCTAssertEqual(month.peakPercent, 47)
            XCTAssertEqual(month.sampleCount, history.count)
            XCTAssertEqual(CodexUsageHistoryAnalytics.points(from: history, series: .weekly).last?.usedPercent, 47)
        }
    }

    func testMonthlyHistoryDistinguishesZeroFromMissingWeeklyUsage() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let zero = historySample(at: date, used: 0)
        XCTAssertNil(emptyMessage(samples: [zero], mode: .monthly, showFiveHour: true, now: date))
        XCTAssertNotNil(emptyMessage(samples: [], mode: .monthly, showFiveHour: true, now: date))
    }

    func testHistoryEmptyStateMatchesVisibleSeriesAndMonthWindow() {
        let now = Date()
        let fiveHourOnly = CodexUsageHistorySample(
            capturedAt: now, fiveHour: .init(usedPercent: 15, windowDurationMinutes: 300, resetsAt: nil), weekly: nil
        )
        XCTAssertNil(emptyMessage(samples: [fiveHourOnly], mode: .dailyPeaks, showFiveHour: true, now: now))
        XCTAssertEqual(
            emptyMessage(samples: [fiveHourOnly], mode: .dailyPeaks, showFiveHour: false, now: now),
            "No weekly observations in the last 30 days. History builds as quota is checked. Return to quota and tap Refresh to check now."
        )
        XCTAssertNotNil(emptyMessage(samples: [fiveHourOnly], mode: .monthly, showFiveHour: true, now: now))
        let old = historySample(at: now.addingTimeInterval(-31 * 86_400), used: 30)
        XCTAssertNotNil(emptyMessage(samples: [old], mode: .monthly, showFiveHour: false, now: now))
    }

    @MainActor func testHistoryGraphSpeechKeepsTheLimitsOfTheLegend() {
        let noon = Calendar.autoupdatingCurrent.startOfDay(for: Date()).addingTimeInterval(12 * 3_600)
        let dayBefore = noon.addingTimeInterval(-86_400)
        func point(_ percent: Double, _ date: Date) -> CodexUsageHistoryPoint {
            CodexUsageHistoryPoint(id: "\(percent)", date: date, usedPercent: percent, resetsAt: nil, windowDurationMinutes: nil)
        }
        func speech(latest: Double?, peak: Double) -> String {
            CodexiOSHistoryGraph(chart: CodexHistoryChart(
                domain: CodexUsageHistoryAnalytics.trailingDomain(now: noon, calendar: .autoupdatingCurrent),
                fiveHourPoints: [],
                weeklyPoints: [point(peak, dayBefore)],
                latestFiveHour: nil,
                latestWeekly: latest.map { point($0, noon) }
            )).accessibilitySummary
        }
        let range = [dayBefore, noon].map { $0.formatted(date: .abbreviated, time: .omitted) }.joined(separator: " to ")

        XCTAssertEqual(speech(latest: 0, peak: 0), "Weekly latest 0 percent, peak 0 percent, \(range)")
        XCTAssertEqual(
            speech(latest: 0.4, peak: 99.6),
            "Weekly latest less than 1 percent, peak more than 99 percent, \(range)")
        XCTAssertEqual(speech(latest: 12, peak: 100), "Weekly latest 12 percent, peak 100 percent, \(range)")
        XCTAssertEqual(speech(latest: nil, peak: 40), "Weekly data unavailable")
    }

    private func emptyMessage(
        samples: [CodexUsageHistorySample], mode: CodexiOSHistoryMode, showFiveHour: Bool, now: Date = Date(),
        failure: String? = nil
    ) -> String? {
        let view = CodexHistoryViewCache().view(
            CodexHistoryViewCache.Inputs(
                samples: samples,
                mode: CodexiOSHistoryPresentation.analyticsMode(for: mode),
                showFiveHour: showFiveHour,
                now: now
            )
        )
        return CodexiOSHistoryPresentation.emptyMessage(view: view, mode: mode, showFiveHour: showFiveHour, failure: failure)
    }

    private func historySample(at date: Date, used: Double) -> CodexUsageHistorySample {
        CodexUsageHistorySample(
            capturedAt: date, fiveHour: nil,
            weekly: .init(usedPercent: used, windowDurationMinutes: 10_080, resetsAt: nil)
        )
    }

    private func makeLimit(fiveHourUsed: Double, weeklyUsed: Double) -> CodexLimit {
        CodexLimit(
            id: "codex",
            rawLimitName: "Codex",
            bucket: .codex,
            primary: CodexQuotaWindow(
                usedPercent: fiveHourUsed,
                windowDurationMinutes: 300,
                resetsAt: nil
            ),
            secondary: CodexQuotaWindow(
                usedPercent: weeklyUsed,
                windowDurationMinutes: 10_080,
                resetsAt: nil
            )
        )
    }
}
