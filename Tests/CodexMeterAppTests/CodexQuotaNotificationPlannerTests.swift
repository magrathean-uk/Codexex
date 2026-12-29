import Foundation
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

final class CodexQuotaNotificationPlannerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let formatting = CodexQuotaNotificationPlanner.Formatting(
        timeZone: TimeZone(identifier: "UTC")!,
        locale: Locale(identifier: "en_US")
    )

    private func clock(_ offset: TimeInterval) -> String {
        CodexTimeText.clock(now.addingTimeInterval(offset), timeZone: formatting.timeZone, locale: formatting.locale)
    }

    func testPlansFiveHourPressureWhenHighUseAndResetNotSoon() {
        let snapshot = makeSnapshot(fiveHourUsed: 92, fiveHourResetOffset: 2 * 60 * 60)

        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: nil,
            preferences: .enabled,
            receipts: .empty,
            now: now
        )

        XCTAssertEqual(plan.notifications.map(\.kind), [.fiveHourPressure])
        XCTAssertEqual(plan.notifications.first?.title, "5-hour allowance running low")
        XCTAssertEqual(plan.notifications.first?.fingerprint, "fiveHourPressure|1800007200")
    }

    func testPlansResetSoonWhenHeavyWindowIsAboutToReset() {
        let snapshot = makeSnapshot(fiveHourUsed: 76, fiveHourResetOffset: 12 * 60)

        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: nil,
            preferences: .enabled,
            receipts: .empty,
            now: now
        )

        XCTAssertEqual(plan.notifications.map(\.kind), [.fiveHourResetSoon])
        XCTAssertEqual(plan.notifications.first?.title, "5-hour window resets soon")
    }

    func testPlansWeeklyForecastRiskWhenProjectionWillHitLimit() {
        let snapshot = makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 81, email: "a@example.test")
        let insights = makeInsights(projectedWeeklyPercent: 116)

        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: insights,
            preferences: .enabled,
            receipts: .empty,
            now: now
        )

        XCTAssertEqual(plan.notifications.map(\.kind), [.weeklyForecastRisk])
        XCTAssertEqual(plan.notifications.first?.fingerprint, "weeklyForecastRisk|1800345600")
        XCTAssertTrue(plan.notifications.first?.body.hasPrefix("Estimate: ") == true)
    }

    func testSuppressesAlreadyDeliveredFingerprint() {
        let snapshot = makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 81, email: "a@example.test")
        let insights = makeInsights(projectedWeeklyPercent: 116)
        let firstPlan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: insights,
            preferences: .enabled,
            receipts: .empty,
            now: now
        )
        let notification = try! XCTUnwrap(firstPlan.notifications.first)
        let receipts = CodexQuotaNotificationReceipts(deliveredFingerprints: [
            notification.kind: notification.fingerprint
        ])

        let secondPlan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: insights,
            preferences: .enabled,
            receipts: receipts,
            now: now
        )

        XCTAssertTrue(secondPlan.notifications.isEmpty)
    }

    func testPercentChangesDoNotRepeatWithinSameResetCycle() throws {
        let first = CodexQuotaNotificationPlanner.plan(
            snapshot: makeSnapshot(fiveHourUsed: 90, fiveHourResetOffset: 2 * 60 * 60),
            insights: nil,
            preferences: .enabled,
            receipts: .empty,
            now: now
        )
        let notification = try XCTUnwrap(first.notifications.first)
        let receipts = CodexQuotaNotificationReceipts.empty.recording(notification)

        let changedPercent = CodexQuotaNotificationPlanner.plan(
            snapshot: makeSnapshot(fiveHourUsed: 97, fiveHourResetOffset: 2 * 60 * 60),
            insights: nil,
            preferences: .enabled,
            receipts: receipts,
            now: now
        )
        let nextCycle = CodexQuotaNotificationPlanner.plan(
            snapshot: makeSnapshot(fiveHourUsed: 97, fiveHourResetOffset: 3 * 60 * 60),
            insights: nil,
            preferences: .enabled,
            receipts: receipts,
            now: now
        )

        XCTAssertTrue(changedPercent.notifications.isEmpty)
        XCTAssertEqual(nextCycle.notifications.map(\.kind), [.fiveHourPressure])
    }

    func testASmallShiftOfTheResetTimeIsTheSameWindow() throws {
        func plan(resetOffset: TimeInterval, receipts: CodexQuotaNotificationReceipts) -> [CodexQuotaNotification] {
            CodexQuotaNotificationPlanner.plan(
                snapshot: makeSnapshot(fiveHourUsed: 92, fiveHourResetOffset: resetOffset),
                insights: nil, preferences: .enabled, receipts: receipts, now: now
            ).notifications
        }
        // An earlier version wrote the percentage behind the reset.
        for stored in ["fiveHourPressure|1800007200", "fiveHourPressure|1800007200|92"] {
            let receipts = CodexQuotaNotificationReceipts(deliveredFingerprints: [.fiveHourPressure: stored])
            XCTAssertTrue(plan(resetOffset: 2 * 60 * 60 + 1, receipts: receipts).isEmpty)
            XCTAssertTrue(plan(resetOffset: 2 * 60 * 60 - 5 * 60, receipts: receipts).isEmpty)
            XCTAssertEqual(plan(resetOffset: 2 * 60 * 60 + 6 * 60, receipts: receipts).map(\.kind), [.fiveHourPressure])
        }

        let snapshot = makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60)
        let reminder = try XCTUnwrap(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: snapshot, preferences: .enabled, now: now)).notification
        XCTAssertTrue(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60 + 1),
            preferences: .enabled, receipts: .empty.recording(reminder), now: now
        ))
    }

    func testReceiptsMarkedWithTheAddressAlonePassToTheFirstWorkspace() throws {
        func scope(_ workspace: String?) throws -> CodexAccountScope {
            try XCTUnwrap(CodexAccountScope(account: CodexAccount(
                authType: "chatGPT", email: "a@example.invalid", planType: "PLUS", workspaceHash: workspace)))
        }
        let first = try scope("synthetic-1"), second = try scope("synthetic-2")
        let earlier = CodexQuotaNotificationReceipts(
            deliveredFingerprints: [.fiveHourPressure: "fiveHourPressure|1800007200"],
            accountScope: try scope(nil).rawValue)

        XCTAssertFalse(earlier.belongsToOtherAccount(than: first))
        let kept = earlier.scoped(to: first)
        XCTAssertEqual(kept.deliveredFingerprints, earlier.deliveredFingerprints)
        XCTAssertEqual(kept.accountScope, first.rawValue)
        XCTAssertTrue(kept.belongsToOtherAccount(than: second))
        XCTAssertTrue(kept.scoped(to: second).deliveredFingerprints.isEmpty)
    }

    func testEachNoticeCanBeTurnedOffAlone() throws {
        let suite = "CodexQuotaNotificationPlannerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(CodexQuotaNotificationPreferences(choicesIn: defaults, discreet: false), .enabled)

        let snapshot = makeSnapshot(
            fiveHourUsed: 92, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 100, email: "a@example.invalid")
        for kind in CodexQuotaNotificationKind.allCases {
            defaults.set(false, forKey: kind.enabledKey)
            let preferences = CodexQuotaNotificationPreferences(choicesIn: defaults, discreet: false)
            defaults.removeObject(forKey: kind.enabledKey)
            let planned = CodexQuotaNotificationPlanner.plan(
                snapshot: snapshot, insights: nil, preferences: preferences, receipts: .empty, now: now
            ).notifications.map(\.kind) + [CodexQuotaNotificationPlanner.scheduledResetSoon(
                snapshot: snapshot, preferences: preferences, now: now
            )?.notification.kind].compactMap { $0 }
            XCTAssertEqual(Set(planned), Set(CodexQuotaNotificationKind.allCases).subtracting([kind]))
        }
    }

    func testTurningNoticesOnHoursLaterAnnouncesNothingAboutAPastWindow() {
        let snapshot = makeSnapshot(fiveHourUsed: 92, fiveHourResetOffset: 2 * 60 * 60, email: "a@example.invalid")
        let later = now.addingTimeInterval(4 * 60 * 60)
        XCTAssertTrue(CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot, insights: makeInsights(projectedWeeklyPercent: 116),
            preferences: .enabled, receipts: .empty, now: later
        ).notifications.isEmpty)
        XCTAssertNil(CodexQuotaNotificationPlanner.scheduledResetSoon(snapshot: snapshot, preferences: .enabled, now: later))
    }

    func testANoticeIsPlannedAndHandedOverOnlyWhileItIsTrue() throws {
        func planned(_ secondsBeforeReset: TimeInterval) -> [CodexQuotaNotification] {
            let decision = now.addingTimeInterval(2 * 60 * 60 - secondsBeforeReset)
            return CodexQuotaNotificationPlanner.plan(
                snapshot: makeSnapshot(
                    fiveHourUsed: 92, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 100, email: "a@example.invalid",
                    capturedAt: decision, weeklyResetOffset: 2 * 60 * 60 + 60),
                insights: nil, preferences: .enabled, receipts: .empty, now: decision
            ).notifications
        }
        XCTAssertEqual(planned(30 * 60 + 1).map(\.kind), [.fiveHourPressure, .weeklyForecastRisk])
        XCTAssertFalse(planned(30 * 60).contains { $0.kind == .fiveHourPressure })
        XCTAssertTrue(planned(1).contains { $0.kind == .fiveHourResetSoon })
        XCTAssertFalse(planned(0).contains { $0.kind == .fiveHourResetSoon })
        XCTAssertFalse(planned(-1).contains { $0.kind == .fiveHourResetSoon })

        // The same limits hold for a notice that waits after it was planned.
        let reset = now.addingTimeInterval(2 * 60 * 60)
        let limits: [CodexQuotaNotificationKind: Date] = [
            .fiveHourPressure: reset.addingTimeInterval(-30 * 60), .fiveHourResetSoon: reset,
            .weeklyForecastRisk: reset.addingTimeInterval(60)
        ]
        let notices = planned(30 * 60 + 1) + planned(1).filter { $0.kind == .fiveHourResetSoon }
        XCTAssertEqual(notices.count, limits.count)
        for notice in notices {
            let limit = try XCTUnwrap(limits[notice.kind])
            XCTAssertTrue(notice.isTimely(at: limit.addingTimeInterval(-1)), notice.fingerprint)
            XCTAssertFalse(notice.isTimely(at: limit), notice.fingerprint)
        }
    }

    func testANoticeIsOutdatedOnceItsWindowIsOverOrNoLongerReported() {
        let snapshot = makeSnapshot(fiveHourUsed: 5, fiveHourResetOffset: 5 * 60 * 60)
        func isOutdated(_ fingerprint: String) -> Bool {
            CodexQuotaNotificationPlanner.isOutdated(fingerprint: fingerprint, snapshot: snapshot, now: now)
        }
        XCTAssertTrue(isOutdated("fiveHourPressure|1799999000"))
        XCTAssertTrue(isOutdated("fiveHourResetSoon|1800007200"))
        XCTAssertFalse(isOutdated("fiveHourPressure|1800018060"), "The same window, one minute off")
        XCTAssertFalse(isOutdated("weeklyForecastRisk|1800345600"))
        XCTAssertFalse(isOutdated("fiveHourPressure|unknown"))
        XCTAssertFalse(isOutdated("another-notice"))
    }

    func testDoesNotPlanWhenDisabledOrMissingSnapshot() {
        let snapshot = makeSnapshot(fiveHourUsed: 98, fiveHourResetOffset: 3 * 60 * 60)

        XCTAssertTrue(CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: nil,
            preferences: .disabled,
            receipts: .empty,
            now: now
        ).notifications.isEmpty)
        XCTAssertTrue(CodexQuotaNotificationPlanner.plan(
            snapshot: nil,
            insights: nil,
            preferences: .enabled,
            receipts: .empty,
            now: now
        ).notifications.isEmpty)
    }

    func testPlansFiveHourNotificationsForProWhenWindowIsReported() {
        let snapshot = makeSnapshot(
            fiveHourUsed: 98,
            fiveHourResetOffset: 3 * 60 * 60,
            planType: "PRO"
        )

        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: nil,
            preferences: .enabled,
            receipts: .empty,
            now: now
        )

        XCTAssertEqual(plan.notifications.map(\.kind), [.fiveHourPressure])
    }

    func testSchedulesResetReminderAheadAtResetMinusLeadTime() throws {
        let snapshot = makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60)

        let scheduled = try XCTUnwrap(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: snapshot,
            preferences: .enabled,
            now: now,
            formatting: formatting
        ))

        XCTAssertEqual(scheduled.fireDate, now.addingTimeInterval(2 * 60 * 60 - 15 * 60))
        XCTAssertEqual(scheduled.notification.kind, .fiveHourResetSoon)
        // Composed for the fire date: the reset is named by clock, never as time remaining.
        XCTAssertEqual(
            scheduled.notification.body,
            "Resets \(clock(2 * 60 * 60)). Was 80% used at last check (\(clock(0)))."
        )
        XCTAssertEqual(scheduled.notification.fingerprint, "fiveHourResetSoon|1800007200")
    }

    func testDoesNotScheduleResetReminderInsideLeadTimeOrBelowThreshold() {
        XCTAssertNil(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 10 * 60),
            preferences: .enabled,
            now: now
        ))
        XCTAssertNil(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: makeSnapshot(fiveHourUsed: 40, fiveHourResetOffset: 2 * 60 * 60),
            preferences: .enabled,
            now: now
        ))
        XCTAssertNil(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60),
            preferences: .disabled,
            now: now
        ))
    }

    // MARK: Wording (#37)

    private func pressurePlan(resetOffset: TimeInterval, preferences: CodexQuotaNotificationPreferences = .enabled) -> CodexQuotaNotification? {
        CodexQuotaNotificationPlanner.plan(
            snapshot: makeSnapshot(fiveHourUsed: 92, fiveHourResetOffset: resetOffset),
            insights: nil, preferences: preferences, receipts: .empty, now: now, formatting: formatting
        ).notifications.first { $0.kind == .fiveHourPressure }
    }

    func testPressureNamesPeriodAbsoluteResetAndQualifiesMeasuredFigure() throws {
        let body = try XCTUnwrap(pressurePlan(resetOffset: 2 * 60 * 60)).body
        XCTAssertEqual(body, "5-hour window was 92% used at last check (\(clock(0))). Resets \(clock(2 * 60 * 60)).")
        XCTAssertFalse(body.contains(" in "))
        XCTAssertFalse(body.lowercased().contains("left"))
    }

    func testResetOnAnotherDayNamesTheDay() throws {
        let body = try XCTUnwrap(pressurePlan(resetOffset: 20 * 60 * 60)).body
        // Read after midnight, "Tomorrow" would name the wrong day.
        XCTAssertTrue(body.hasSuffix("Resets Sat, Jan 16 \(clock(20 * 60 * 60))."), body)
    }

    func testUsedUpAllowancesAreNamedWithoutAForecast() {
        func plan(discreet: Bool) -> [CodexQuotaNotification] {
            CodexQuotaNotificationPlanner.plan(
                snapshot: makeSnapshot(fiveHourUsed: 100, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 100, email: "a@example.test"),
                insights: nil,
                preferences: CodexQuotaNotificationPreferences(isEnabled: true, discreet: discreet),
                receipts: .empty, now: now, formatting: formatting
            ).notifications
        }

        XCTAssertEqual(plan(discreet: false).map(\.title), ["5-hour allowance used up", "Weekly allowance used up"])
        XCTAssertEqual(
            plan(discreet: false).last?.body,
            "Weekly window was 100% used at last check (\(clock(0))). Resets Tue, Jan 19 \(clock(4 * 24 * 60 * 60))."
        )
        XCTAssertEqual(plan(discreet: true).map(\.kind), [.fiveHourPressure, .weeklyForecastRisk])
        for notification in plan(discreet: true) {
            XCTAssertFalse((notification.title + notification.body).lowercased().contains("used"), notification.body)
        }
    }

    func testDiscreetUsedUpWeekIsNotCalledAnEstimate() throws {
        func weekly(used: Double, insights: CodexUsageInsights?) throws -> CodexQuotaNotification {
            try XCTUnwrap(CodexQuotaNotificationPlanner.plan(
                snapshot: makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: used, email: "a@example.test"),
                insights: insights,
                preferences: CodexQuotaNotificationPreferences(isEnabled: true, discreet: true),
                receipts: .empty, now: now, formatting: formatting
            ).notifications.first { $0.kind == .weeklyForecastRisk })
        }
        let forecast = try weekly(used: 81, insights: makeInsights(projectedWeeklyPercent: 116))
        XCTAssertEqual(forecast.title, "Codexex: Weekly check suggested")
        XCTAssertTrue(forecast.body.hasPrefix("Estimate: "), forecast.body)

        for insights in [nil, makeInsights(projectedWeeklyPercent: 116)] {
            let usedUp = try weekly(used: 100, insights: insights)
            XCTAssertEqual(usedUp.title, "Codexex: Running low")
            XCTAssertEqual(
                usedUp.body,
                "Weekly allowance is running low. Resets Tue, Jan 19 \(clock(4 * 24 * 60 * 60))."
            )
        }
    }

    func testEstimateFromEarlierWeeksDoesNotUseUpTheWeeklyNotice() {
        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: makeSnapshot(fiveHourUsed: 0, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 0, email: "a@example.test"),
            insights: makeInsights(projectedWeeklyPercent: 100, confidence: .estimatedFromHistory),
            preferences: .enabled, receipts: .empty, now: now, formatting: formatting
        )
        XCTAssertTrue(plan.notifications.isEmpty)
    }

    func testWeeklyRiskLeavesOutARangeWithoutWidth() throws {
        func body(_ likely: ClosedRange<Double>) throws -> String {
            try XCTUnwrap(CodexQuotaNotificationPlanner.plan(
                snapshot: makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 81, email: "a@example.test"),
                insights: makeInsights(projectedWeeklyPercent: 176, likely: likely),
                preferences: .enabled, receipts: .empty, now: now, formatting: formatting
            ).notifications.first).body
        }
        XCTAssertTrue(try body(168 ... 184).contains(", likely 168-184%."))
        XCTAssertFalse(try body(175.6 ... 176.4).contains("likely"))
    }

    func testReminderReadLateNeverClaimsMinutesRemaining() throws {
        let scheduled = try XCTUnwrap(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60),
            preferences: .enabled, now: now, formatting: formatting
        ))
        for word in ["15", "minutes", "min ", "left", "in 15"] {
            XCTAssertFalse(scheduled.notification.body.contains(word), scheduled.notification.body)
        }
        XCTAssertTrue(scheduled.notification.body.contains(clock(2 * 60 * 60)))
    }

    func testUnknownResetNeverFabricatesATime() throws {
        let snapshot = CodexSnapshot(
            capturedAt: now, executablePath: "/x",
            account: CodexAccount(authType: "chatGPT", email: nil, planType: "PLUS"),
            limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex,
                                primary: CodexQuotaWindow(usedPercent: 95, windowDurationMinutes: 300, resetsAt: nil),
                                secondary: nil)]
        )
        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot, insights: nil, preferences: .enabled, receipts: .empty, now: now, formatting: formatting
        )
        let notification = try XCTUnwrap(plan.notifications.first)
        XCTAssertTrue(notification.body.hasSuffix("Reset time unknown."), notification.body)
        XCTAssertEqual(notification.fingerprint, "fiveHourPressure|unknown")
    }

    func testWeeklyRiskIsLabelledAnEstimateWithLastCheck() throws {
        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 81, email: "a@example.test"),
            insights: makeInsights(projectedWeeklyPercent: 116),
            preferences: .enabled, receipts: .empty, now: now, formatting: formatting
        )
        let notification = try XCTUnwrap(plan.notifications.first)
        XCTAssertEqual(notification.title, "Weekly pace estimate: may run out")
        XCTAssertTrue(notification.body.hasPrefix("Estimate: weekly use could reach about 116% before it resets "), notification.body)
        XCTAssertTrue(notification.body.contains("81% used at last check"), notification.body)
        XCTAssertFalse(notification.body.contains("Projected"))
    }

    func testWeeklyRiskNeedsCurrentAccountCycleAndObservation() {
        func kinds(
            snapshot: CodexSnapshot, insights: CodexUsageInsights, at moment: Date? = nil
        ) -> [CodexQuotaNotificationKind] {
            CodexQuotaNotificationPlanner.plan(
                snapshot: snapshot, insights: insights, preferences: .enabled,
                receipts: .empty, now: moment ?? now, formatting: formatting
            ).notifications.map(\.kind).filter { $0 == .weeklyForecastRisk }
        }
        let good = makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 81, email: "a@example.test")
        XCTAssertEqual(kinds(snapshot: good, insights: makeInsights(projectedWeeklyPercent: 116)), [.weeklyForecastRisk])
        // No weekly window in the latest reading.
        XCTAssertTrue(kinds(
            snapshot: makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, email: "a@example.test", includeWeekly: false),
            insights: makeInsights(projectedWeeklyPercent: 116)
        ).isEmpty)
        // Forecast built from an older cycle, or without a reset.
        XCTAssertTrue(kinds(snapshot: good, insights: makeInsights(projectedWeeklyPercent: 116, evidence: .noCurrentCycle)).isEmpty)
        XCTAssertTrue(kinds(snapshot: good, insights: makeInsights(projectedWeeklyPercent: 116, resetOffset: 2 * 24 * 60 * 60)).isEmpty)
        XCTAssertTrue(kinds(snapshot: good, insights: makeInsights(projectedWeeklyPercent: 116, resetOffset: nil)).isEmpty)
        // No stable account identity: legacy unassigned history never drives an estimate.
        XCTAssertTrue(kinds(
            snapshot: makeSnapshot(fiveHourUsed: 24, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 81),
            insights: makeInsights(projectedWeeklyPercent: 116)
        ).isEmpty)
        // An old observation is not current evidence.
        XCTAssertTrue(kinds(snapshot: good, insights: makeInsights(projectedWeeklyPercent: 116), at: now.addingTimeInterval(31 * 60)).isEmpty)
    }

    // MARK: Discreet (#38)

    func testDiscreetBodiesCarryNoFiguresAndNeverImplyExhaustion() throws {
        let discreet = CodexQuotaNotificationPreferences(isEnabled: true, discreet: true)
        let snapshot = makeSnapshot(fiveHourUsed: 92, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 81, email: "a@example.test")
        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot, insights: makeInsights(projectedWeeklyPercent: 116),
            preferences: discreet, receipts: .empty, now: now, formatting: formatting
        )
        XCTAssertEqual(Set(plan.notifications.map(\.kind)), [.fiveHourPressure, .weeklyForecastRisk])
        let scheduled = try XCTUnwrap(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: snapshot, preferences: discreet, now: now, formatting: formatting
        ))
        for notification in plan.notifications + [scheduled.notification] {
            let text = notification.title + " " + notification.body
            XCTAssertFalse(text.contains("%"), text)
            XCTAssertFalse(text.lowercased().contains("exhaust"), text)
            XCTAssertFalse(text.lowercased().contains("used"), text)
        }
        let pressure = try XCTUnwrap(plan.notifications.first { $0.kind == .fiveHourPressure })
        XCTAssertEqual(pressure.title, "Codexex: Running low")
        XCTAssertTrue(pressure.body.contains("Resets \(clock(2 * 60 * 60))"))
    }

    func testDiscreetPreferenceDefaultsOffAndFollowsTheStoredValue() {
        let defaults = UserDefaults(suiteName: "b5.discreet.\(UUID().uuidString)")!
        XCTAssertFalse(CodexDiscreetPreference.isEnabled(defaults))
        CodexDiscreetPreference.set(true, in: defaults)
        XCTAssertTrue(CodexDiscreetPreference.isEnabled(defaults))
    }

    // MARK: Delayed delivery and refresh inside the lead interval

    func testRefreshInsideLeadIntervalNeitherDuplicatesNorDropsTheScheduledReminder() throws {
        let snapshot = makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60)
        let scheduled = try XCTUnwrap(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: snapshot, preferences: .enabled, now: now, formatting: formatting
        ))
        let receipts = CodexQuotaNotificationReceipts.empty.recording(scheduled.notification)

        // Refresh five minutes into the lead interval, same reset.
        let later = scheduled.fireDate.addingTimeInterval(5 * 60)
        let refreshed = makeSnapshot(fiveHourUsed: 85, fiveHourResetOffset: 2 * 60 * 60)
        let rebased = CodexSnapshot(
            capturedAt: later, executablePath: refreshed.executablePath, account: refreshed.account, limits: refreshed.limits
        )
        XCTAssertNil(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: rebased, preferences: .enabled, now: later, formatting: formatting
        ))
        // The receipt stops a second delivery...
        XCTAssertTrue(CodexQuotaNotificationPlanner.plan(
            snapshot: rebased, insights: nil, preferences: .enabled, receipts: receipts, now: later, formatting: formatting
        ).notifications.isEmpty)
        // ...and the pending reminder is kept, not removed.
        XCTAssertTrue(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: rebased, preferences: .enabled, receipts: receipts, now: later
        ))
    }

    func testPendingReminderIsObsoleteForMovedResetOtherAccountOrDisabledReminder() throws {
        let snapshot = makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60, email: "a@example.test")
        let scheduled = try XCTUnwrap(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: snapshot, preferences: .enabled, now: now, formatting: formatting
        ))
        let scope = try XCTUnwrap(snapshot.accountScope)
        let receipts = CodexQuotaNotificationReceipts.empty.scoped(to: scope).recording(scheduled.notification)
        XCTAssertTrue(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: snapshot, preferences: .enabled, receipts: receipts, now: now
        ))
        // The reset moved to another cycle.
        XCTAssertFalse(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 3 * 60 * 60, email: "a@example.test"),
            preferences: .enabled, receipts: receipts, now: now
        ))
        // Another account signed in.
        let other = makeSnapshot(fiveHourUsed: 80, fiveHourResetOffset: 2 * 60 * 60, email: "b@example.test")
        XCTAssertTrue(receipts.belongsToOtherAccount(than: other.accountScope))
        XCTAssertFalse(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: other, preferences: .enabled, receipts: receipts, now: now
        ))
        XCTAssertFalse(receipts.belongsToOtherAccount(than: scope))
        // The reminder was turned off.
        XCTAssertFalse(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: snapshot,
            preferences: CodexQuotaNotificationPreferences(isEnabled: true, resetReminderEnabled: false, discreet: false),
            receipts: receipts, now: now
        ))
        // The reset has passed.
        XCTAssertFalse(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: snapshot, preferences: .enabled, receipts: receipts, now: now.addingTimeInterval(3 * 60 * 60)
        ))
        XCTAssertNil(receipts.removing(.fiveHourResetSoon).deliveredFingerprints[.fiveHourResetSoon])
    }

    // MARK: Weekly-only plans and moved resets

    func testAWeeklyOnlyAccountGetsNoFiveHourNotice() {
        let snapshot = makeSnapshot(
            fiveHourUsed: 95, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 100,
            email: "a@example.invalid", includeFiveHour: false)

        XCTAssertEqual(CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot, insights: nil, preferences: .enabled, receipts: .empty, now: now
        ).notifications.map(\.kind), [.weeklyForecastRisk])
        XCTAssertNil(CodexQuotaNotificationPlanner.scheduledResetSoon(snapshot: snapshot, preferences: .enabled, now: now))
    }

    /// Includes one of an earlier version, with the percentage, and one without a reset time.
    private let fiveHourNotices = [
        "fiveHourPressure|1800007200", "fiveHourPressure|1800007200|92", "fiveHourPressure|unknown",
        "fiveHourResetSoon|1800007200"
    ]

    private func outdated(_ fingerprints: [String], after rateLimit: String, plan: String = "plus") throws -> [String] {
        let snapshot = try CodexRateLimitPayloadMapper.snapshot(
            from: Data("{\"plan_type\":\"\(plan)\",\"credits\":{\"has_credits\":true},\"rate_limit\":\(rateLimit)}".utf8),
            capturedAt: now,
            account: CodexAccount(authType: "chatGPT", email: "a@example.invalid", planType: "PLUS"))
        return fingerprints.filter {
            CodexQuotaNotificationPlanner.isOutdated(fingerprint: $0, snapshot: snapshot, now: now)
        }
    }

    private let fiveHours = #"{"used_percent":95,"limit_window_seconds":18000,"reset_at":1800007200}"#
    private let week = #"{"used_percent":40,"limit_window_seconds":604800,"reset_at":1800345600}"#

    func testANoticeIsOutdatedOnceACompleteReadingNoLongerHasItsPeriod() throws {
        let weekNotice = "weeklyForecastRisk|1800345600"
        for reply in [#"{"primary_window":\#(week)}"#, #"{"primary_window":\#(week),"secondary_window":null}"#] {
            // With the plan unchanged and with an explicit change of plan.
            for plan in ["plus", "pro"] {
                XCTAssertEqual(try outdated(fiveHourNotices + [weekNotice], after: reply, plan: plan), fiveHourNotices)
            }
        }
        XCTAssertEqual(
            try outdated(fiveHourNotices + [weekNotice], after: #"{"primary_window":\#(fiveHours)}"#), [weekNotice])
        // The Go plan has a month alone.
        XCTAssertEqual(
            try outdated(fiveHourNotices + [weekNotice], after: #"{"primary_window":{"used_percent":3,"limit_window_seconds":2592000}}"#),
            fiveHourNotices + [weekNotice])
        XCTAssertEqual(
            try outdated(["another-notice", "another-notice|1800007200", ""], after: #"{"primary_window":\#(week)}"#), [])
    }

    func testANoticeStaysWhileItsPeriodIsReportedOrTheReadingIsIncomplete() throws {
        let notices = fiveHourNotices + ["weeklyForecastRisk|1800345600", "weeklyForecastRisk|unknown"]
        let replies = [
            // Both periods, also after a change of plan, and both without a reset time.
            #"{"primary_window":\#(fiveHours),"secondary_window":\#(week)}"#,
            #"{"primary_window":{"used_percent":95,"limit_window_seconds":18000},"secondary_window":{"used_percent":40,"limit_window_seconds":604800}}"#,
            // Credits alone.
            "null", "{}",
            // A window without a percentage, one that cannot be read, and an empty first place.
            #"{"primary_window":{"limit_window_seconds":18000},"secondary_window":\#(week)}"#,
            #"{"primary_window":\#(fiveHours),"secondary_window":{"limit_window_seconds":604800}}"#,
            #"{"primary_window":[],"secondary_window":\#(week)}"#,
            #"{"primary_window":null,"secondary_window":\#(week)}"#,
            // Rejected windows that state no length, one of them with the reset of the weekly notice.
            #"{"primary_window":\#(week),"secondary_window":{}}"#,
            #"{"primary_window":\#(week),"secondary_window":{"used_percent":null}}"#,
            #"{"primary_window":\#(fiveHours),"secondary_window":{"reset_at":1800345600}}"#,
            #"{"primary_window":\#(fiveHours),"secondary_window":[]}"#,
            // A window of unknown length can be the missing period.
            #"{"primary_window":{"used_percent":95}}"#,
            #"{"primary_window":{"used_percent":95},"secondary_window":\#(week)}"#
        ]
        for reply in replies {
            for plan in ["plus", "pro"] {
                XCTAssertEqual(try outdated(notices, after: reply, plan: plan), [], reply)
            }
        }
        // Whatever the reading lacks, a reset that has passed ends its notice.
        XCTAssertEqual(try outdated(["fiveHourPressure|1800000000"], after: "null"), ["fiveHourPressure|1800000000"])
    }

    func testAPeriodThatReturnsWithTheSameResetIsNotAnnouncedAgain() {
        let receipts = CodexQuotaNotificationReceipts(deliveredFingerprints: [
            .fiveHourPressure: "fiveHourPressure|1800007200", .fiveHourResetSoon: "fiveHourResetSoon|1800007200"
        ])
        let weeklyOnly = makeSnapshot(fiveHourUsed: 95, fiveHourResetOffset: 2 * 60 * 60, includeFiveHour: false)
        XCTAssertFalse(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: weeklyOnly, preferences: .enabled, receipts: receipts, now: now))
        func kinds(resetOffset: TimeInterval) -> [CodexQuotaNotificationKind] {
            CodexQuotaNotificationPlanner.plan(
                snapshot: makeSnapshot(fiveHourUsed: 95, fiveHourResetOffset: resetOffset),
                insights: nil, preferences: .enabled, receipts: receipts, now: now
            ).notifications.map(\.kind)
        }
        XCTAssertEqual(kinds(resetOffset: 2 * 60 * 60), [])
        XCTAssertEqual(kinds(resetOffset: 4 * 60 * 60), [.fiveHourPressure])
    }

    func testABankedResetRetiresTheNoticesOfTheMovedWindows() throws {
        let before = makeSnapshot(
            fiveHourUsed: 95, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 100, email: "a@example.invalid")
        func plan(_ snapshot: CodexSnapshot, _ receipts: CodexQuotaNotificationReceipts) -> [CodexQuotaNotification] {
            CodexQuotaNotificationPlanner.plan(
                snapshot: snapshot, insights: nil, preferences: .enabled,
                receipts: receipts.scoped(to: snapshot.accountScope), now: now
            ).notifications
        }
        let announced = plan(before, .empty)
        XCTAssertEqual(announced.map(\.kind), [.fiveHourPressure, .weeklyForecastRisk])
        let reminder = try XCTUnwrap(CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: before, preferences: .enabled, now: now)).notification
        let receipts = (announced + [reminder]).reduce(
            CodexQuotaNotificationReceipts.empty.scoped(to: before.accountScope)) { $0.recording($1) }

        let after = makeSnapshot(
            fiveHourUsed: 0, fiveHourResetOffset: 5 * 60 * 60, weeklyUsed: 0,
            email: "a@example.invalid", weeklyResetOffset: 7 * 24 * 60 * 60)
        XCTAssertTrue(plan(after, receipts).isEmpty)
        XCTAssertNil(CodexQuotaNotificationPlanner.scheduledResetSoon(snapshot: after, preferences: .enabled, now: now))
        for notice in announced + [reminder] {
            XCTAssertTrue(CodexQuotaNotificationPlanner.isOutdated(
                fingerprint: notice.fingerprint, snapshot: after, now: now), notice.fingerprint)
        }
        XCTAssertFalse(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: after, preferences: .enabled, receipts: receipts, now: now))

        let weekMoved = makeSnapshot(
            fiveHourUsed: 95, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 0,
            email: "a@example.invalid", weeklyResetOffset: 7 * 24 * 60 * 60)
        XCTAssertTrue(plan(weekMoved, receipts).isEmpty)
        XCTAssertEqual(announced.map {
            CodexQuotaNotificationPlanner.isOutdated(fingerprint: $0.fingerprint, snapshot: weekMoved, now: now)
        }, [false, true])
        XCTAssertTrue(CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: weekMoved, preferences: .enabled, receipts: receipts, now: now))

        // The same figures and reset times on another account are announced afresh.
        let other = makeSnapshot(
            fiveHourUsed: 95, fiveHourResetOffset: 2 * 60 * 60, weeklyUsed: 100, email: "b@example.invalid")
        XCTAssertEqual(plan(other, receipts).map(\.kind), [.fiveHourPressure, .weeklyForecastRisk])
    }

    private func makeSnapshot(
        fiveHourUsed: Double,
        fiveHourResetOffset: TimeInterval,
        weeklyUsed: Double = 44,
        planType: String = "PLUS",
        email: String? = nil,
        capturedAt: Date? = nil,
        includeWeekly: Bool = true,
        includeFiveHour: Bool = true,
        weeklyResetOffset: TimeInterval = 4 * 24 * 60 * 60
    ) -> CodexSnapshot {
        let fiveHour = includeFiveHour ? CodexQuotaWindow(
            usedPercent: fiveHourUsed,
            windowDurationMinutes: 300,
            resetsAt: now.addingTimeInterval(fiveHourResetOffset)
        ) : nil
        let weekly = includeWeekly ? CodexQuotaWindow(
            usedPercent: weeklyUsed,
            windowDurationMinutes: 10_080,
            resetsAt: now.addingTimeInterval(weeklyResetOffset)
        ) : nil
        return CodexSnapshot(
            capturedAt: capturedAt ?? now,
            executablePath: "/Applications/Codexex.app/Contents/Helpers/codexex-helper",
            account: CodexAccount(authType: "chatGPT", email: email, planType: planType),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    // A weekly-only reply carries its week in the first place.
                    primary: fiveHour ?? weekly,
                    secondary: fiveHour == nil ? nil : weekly
                )
            ]
        )
    }

    private func makeInsights(
        projectedWeeklyPercent: Double,
        evidence: CodexForecastEvidence = .currentCycle,
        resetOffset: TimeInterval? = 4 * 24 * 60 * 60,
        confidence: CodexForecastConfidence = .stable,
        likely: ClosedRange<Double>? = nil
    ) -> CodexUsageInsights {
        CodexUsageInsights(
            weeklyPace: CodexUsageForecast(
                message: "Projected \(Int(projectedWeeklyPercent.rounded()))% by reset",
                tone: .danger,
                confidence: confidence,
                currentPercent: 81,
                projectedPercentAtReset: projectedWeeklyPercent,
                paceVariancePercent: 16,
                sampleCount: 6,
                resetAt: resetOffset.map { now.addingTimeInterval($0) },
                detail: "16% over pace",
                likelyLowerPercent: likely?.lowerBound,
                likelyUpperPercent: likely?.upperBound,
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
                message: "5H 24% · W 81%",
                detail: "Last 24h / 7d",
                tone: .danger
            )
        )
    }
}
