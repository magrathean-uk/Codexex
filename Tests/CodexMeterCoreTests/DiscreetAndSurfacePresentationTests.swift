import Foundation
import Testing
@testable import CodexMeterCore

/// Widgets (#35), Live Activity (#36) and the discreet preference (#38), with synthetic readings only.
@Suite struct DiscreetAndSurfacePresentationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let utc = TimeZone(identifier: "UTC")!
    private let locale = Locale(identifier: "en_US")

    private func snapshot(
        fiveHour: Double?, weekly: Double?,
        fiveHourReset: TimeInterval? = 3600, weeklyReset: TimeInterval? = 86_400,
        capturedAt: Date? = nil, email: String? = nil
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: capturedAt ?? now, executablePath: "", account: .init(authType: "preview", email: email, planType: nil),
            limits: [.init(
                id: "codex", rawLimitName: nil, bucket: .codex,
                primary: fiveHour.map { .init(usedPercent: $0, windowDurationMinutes: 300, resetsAt: fiveHourReset.map(now.addingTimeInterval)) },
                secondary: weekly.map { .init(usedPercent: $0, windowDurationMinutes: 10_080, resetsAt: weeklyReset.map(now.addingTimeInterval)) },
                credits: nil)]
        )
    }

    private func widget(_ snapshot: CodexSnapshot, discreet: Bool = false) -> MonitoringWidgetSnapshot {
        MonitoringWidgetSnapshot(snapshot: snapshot, discreet: discreet)
    }

    // MARK: Discreet level

    @Test func levelNeverReadsAsExhaustedOrZeroBecauseAFigureIsHidden() {
        #expect(CodexDiscreetLevel.level(usedPercents: [10, 40], isStale: false) == .withinAllowance)
        #expect(CodexDiscreetLevel.level(usedPercents: [10, 85], isStale: false) == .runningLow)
        #expect(CodexDiscreetLevel.level(usedPercents: [10], isStale: true) == .checkNeeded)
        #expect(CodexDiscreetLevel.level(usedPercents: [nil, nil], isStale: false) == .checkNeeded)
        #expect(CodexDiscreetLevel.level(usedPercents: [], isStale: false) == .checkNeeded)
        for level in [CodexDiscreetLevel.withinAllowance, .runningLow, .checkNeeded] {
            let text = (level.title + level.detail).lowercased()
            #expect(!text.contains("exhaust") && !text.contains("zero") && !text.contains("0%") && !text.contains("empty"))
        }
    }

    @Test func preferenceIsOffByDefault() throws {
        let defaults = try #require(UserDefaults(suiteName: "discreet-core-\(UUID().uuidString)"))
        #expect(CodexDiscreetPreference.isEnabled(defaults) == false)
        CodexDiscreetPreference.set(true, in: defaults)
        #expect(CodexDiscreetPreference.isEnabled(defaults))
        #expect(CodexDiscreetPreference.optInExplanation.contains("Within allowance"))
    }

    // MARK: Widget quota presentation (#35)

    @Test func exhaustedShortWindowBeatsHealthyWeeklyOnSmall() throws {
        let value = widget(snapshot(fiveHour: 100, weekly: 20))
        let presentation = value.quotaPresentation(now: now, timeZone: utc, locale: locale)
        let limiting = try #require(presentation.limiting)
        #expect(limiting.period == .fiveHour)
        #expect(limiting.leftText == "0%")
        #expect(limiting.isExhausted)
        #expect(presentation.rows.map(\.period) == [.fiveHour, .weekly])
    }

    @Test func tighterWeeklyStillWinsAndPassedResetLosesToCurrentPeriod() throws {
        let tighter = widget(snapshot(fiveHour: 10, weekly: 95)).quotaPresentation(now: now, timeZone: utc, locale: locale)
        #expect(tighter.limiting?.period == .weekly)
        // The five-hour reset passed after the reading: that reading predates a refill, so weekly leads.
        let passed = widget(snapshot(fiveHour: 100, weekly: 30, fiveHourReset: 60))
            .quotaPresentation(now: now.addingTimeInterval(120), timeZone: utc, locale: locale)
        #expect(passed.limiting?.period == .weekly)
        #expect(passed.rows.first?.resetShortText == "Reset passed")
    }

    @Test func onePeriodMeansOneRowAndNoEmptySecondTrack() {
        let weeklyOnly = widget(snapshot(fiveHour: nil, weekly: 40)).quotaPresentation(now: now, timeZone: utc, locale: locale)
        #expect(weeklyOnly.rows.map(\.period) == [.weekly])
        let fiveHourOnly = widget(snapshot(fiveHour: 40, weekly: nil)).quotaPresentation(now: now, timeZone: utc, locale: locale)
        #expect(fiveHourOnly.rows.map(\.period) == [.fiveHour])
    }

    @Test func mediumRowsCarryResetClocksOrExplicitUnknown() throws {
        let value = widget(snapshot(fiveHour: 12, weekly: 32, fiveHourReset: 3600, weeklyReset: nil))
        let presentation = value.quotaPresentation(now: now, timeZone: utc, locale: locale)
        let five = try #require(presentation.rows.first { $0.period == .fiveHour })
        let week = try #require(presentation.rows.first { $0.period == .weekly })
        #expect(five.resetShortText == "Resets \(CodexTimeText.clock(now.addingTimeInterval(3600), timeZone: utc, locale: locale))")
        #expect(five.resetLongText.hasPrefix("Resets Today "))
        #expect(week.resetShortText == "Reset unknown")
        #expect(week.resetLongText == "Reset unknown")
        #expect(five.leftText == "88%" && week.leftText == "68%")
    }

    @Test func resetOnAnotherDayNamesTheDay() throws {
        let presentation = widget(snapshot(fiveHour: 12, weekly: 32, weeklyReset: 30 * 3600))
            .quotaPresentation(now: now, timeZone: utc, locale: locale)
        let week = try #require(presentation.rows.first { $0.period == .weekly })
        #expect(week.resetShortText.contains("Tomorrow"))
    }

    @Test func yesterdaysCheckNeverLooksLikeTodays() {
        let value = widget(snapshot(fiveHour: 12, weekly: 32, capturedAt: now.addingTimeInterval(-26 * 3600)))
        let presentation = value.quotaPresentation(now: now, timeZone: utc, locale: locale)
        #expect(presentation.checkedText.contains("Yesterday"))
        #expect(presentation.isStale)
        #expect(MonitoringWidgetSnapshot.empty.quotaPresentation(now: now).checkedText == "Not checked yet")
    }

    @Test func timelineEntriesNeverAdvanceTheObservationTime() throws {
        let value = widget(snapshot(fiveHour: 12, weekly: 32))
        let dates = MonitoringWidgetTimeline.entryDates(for: value, now: now)
        #expect(dates.first == now)
        #expect(dates == dates.sorted() && Set(dates).count == dates.count)
        let stale = try #require(value.quotaUpdatedAt).addingTimeInterval(MonitoringWidgetSnapshot.freshnessInterval)
        #expect(dates.contains(stale))
        #expect(dates.contains(now.addingTimeInterval(3600)))
        for date in dates {
            let presentation = value.quotaPresentation(now: date, timeZone: utc, locale: locale)
            #expect(presentation.observedAt == value.quotaUpdatedAt)
        }
        #expect(value.quotaPresentation(now: stale, timeZone: utc, locale: locale).isStale)
        #expect(!value.quotaPresentation(now: now, timeZone: utc, locale: locale).isStale)
    }

    @Test func apiPresentationLeadsWithAmountUnitAndLastCheck() {
        let value = MonitoringWidgetSnapshot(apiRemainingUSD: Decimal(string: "1234567.89"), apiUpdatedAt: now)
        let api = value.apiPresentation(now: now.addingTimeInterval(120), timeZone: utc, locale: locale)
        #expect(api.amountText == "$1,234,567.89")
        #expect(api.unit == "USD")
        #expect(api.checkedText.hasPrefix("Checked Today "))
        #expect(!api.isStale)
        // A balance below one cent is not shown as nothing left.
        for (amount, text) in [("0.0042", "<$0.01"), ("0.01", "$0.01"), ("0", "$0.00")] {
            let small = MonitoringWidgetSnapshot(apiRemainingUSD: Decimal(string: amount), apiUpdatedAt: now)
            #expect(small.apiPresentation(now: now, timeZone: utc, locale: locale).amountText == text)
        }
        let none = MonitoringWidgetSnapshot.empty.apiPresentation(now: now)
        #expect(none.amountText == nil)
        #expect(none.discreetTitle == "Check needed")
    }

    @Test func widgetLinksOpenTheMatchingDashboardOrRecovery() throws {
        let both = MonitoringWidgetSnapshot(snapshot: snapshot(fiveHour: 12, weekly: 32), apiRemainingUSD: 5, apiUpdatedAt: now)
        #expect(both.quotaLink == .subscription)
        #expect(both.apiLink == .api)
        #expect(MonitoringWidgetSnapshot.empty.quotaLink == .connectSubscription)
        #expect(MonitoringWidgetSnapshot.empty.apiLink == .connectAPI)
        for link in MonitoringWidgetLink.allCases {
            #expect(MonitoringWidgetLink(url: link.url) == link)
        }
        #expect(MonitoringWidgetLink(url: try #require(URL(string: "codexex://refresh"))) == nil)
        #expect(MonitoringWidgetLink(url: try #require(URL(string: "https://api"))) == nil)
        #expect(MonitoringWidgetLink.connectAPI.isConnectionRecovery && !MonitoringWidgetLink.api.isConnectionRecovery)
    }

    // MARK: Discreet widgets (#38)

    @Test func discreetFlagReloadsBothKindsAndKeepsReadings() {
        let value = widget(snapshot(fiveHour: 12, weekly: 32))
        let toggled = MonitoringWidgetSnapshot.merged(current: value, update: .init(discreet: true))
        #expect(toggled.isDiscreet)
        #expect(toggled.weeklyPercentLeft == value.weeklyPercentLeft && toggled.quotaUpdatedAt == value.quotaUpdatedAt)
        #expect(MonitoringWidgetSnapshot.changedKinds(from: value, to: toggled)
                == [MonitoringWidgetStore.quotaKind, MonitoringWidgetStore.apiKind])
        // An update that leaves the preference alone keeps it.
        let kept = MonitoringWidgetSnapshot.merged(current: toggled, update: .init(api: .updated(.init(remainingUSD: 3, observedAt: now))))
        #expect(kept.isDiscreet)
        #expect(MonitoringWidgetSnapshot.merged(current: toggled, update: .init(discreet: false)).isDiscreet == false)
        #expect(MonitoringWidgetSnapshot.changedKinds(from: toggled, to: toggled).isEmpty)
    }

    @Test func snapshotsWrittenBeforeThePreferenceDecodeAsFullDetail() throws {
        let value = widget(snapshot(fiveHour: 12, weekly: 32))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        object.removeValue(forKey: "discreet")
        let decoded = try JSONDecoder().decode(MonitoringWidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.isDiscreet == false)
        #expect(decoded.isValid)
    }

    @Test func discreetWidgetLevelsFollowReadingsAndStaleness() {
        func level(_ five: Double?, _ week: Double?, at date: Date) -> CodexDiscreetLevel {
            widget(snapshot(fiveHour: five, weekly: week), discreet: true).quotaPresentation(now: date, timeZone: utc, locale: locale).level
        }
        #expect(level(10, 20, at: now) == .withinAllowance)
        #expect(level(100, 20, at: now) == .runningLow)
        #expect(level(10, 20, at: now.addingTimeInterval(3600 * 5)) == .checkNeeded)
        #expect(MonitoringWidgetSnapshot.empty.quotaPresentation(now: now).level == .checkNeeded)
    }

    // MARK: Live Activity (#36, #38)

    private func state(
        five: Double?, weekly: Double, stale: Bool = false, used: Bool = false, discreet: Bool = false,
        fiveReset: TimeInterval = 3600, weeklyReset: TimeInterval = 86_400
    ) -> CodexLiveActivityAttributes.ContentState {
        .init(
            weeklyPercentLeft: Int(100 - weekly), weeklyUsedFraction: weekly / 100, weeklyResetAt: now.addingTimeInterval(weeklyReset),
            fiveHourPercentLeft: five.map { Int(100 - $0) }, fiveHourResetAt: five == nil ? nil : now.addingTimeInterval(fiveReset),
            isStale: stale, showsUsedQuota: used, lastUpdatedAt: now,
            fiveHourUsedFraction: five.map { $0 / 100 }, isDiscreet: discreet
        )
    }

    private func display(_ state: CodexLiveActivityAttributes.ContentState, stale: Bool = false, at date: Date? = nil) -> CodexLiveActivityDisplay {
        CodexLiveActivityDisplay(state: state, isStale: stale, now: date ?? now, timeZone: utc, locale: locale)
    }

    @Test(arguments: [(0.0, "100%", "0%"), (9.0, "91%", "9%"), (99.0, "1%", "99%"), (100.0, "0%", "100%")])
    func amountDirectionAndPeriodStayClearAtBoundaries(used: Double, left: String, usedText: String) throws {
        let leftRow = try #require(display(state(five: used, weekly: 0)).limiting)
        #expect(leftRow.amountWithDirection == "\(left) left" && leftRow.name == "5-hour")
        let usedRow = try #require(display(state(five: used, weekly: 0, used: true)).limiting)
        #expect(usedRow.amountWithDirection == "\(usedText) used")
    }

    @Test func pairedContentUsesOnlyTheRowsReported() {
        #expect(display(state(five: nil, weekly: 30)).rows.map(\.period) == [.weekly])
        #expect(display(state(five: 20, weekly: 30)).rows.map(\.period) == [.fiveHour, .weekly])
    }

    @Test func staleAndPassedHaveDistinctSingleCues() {
        let live = display(state(five: 20, weekly: 30))
        #expect(live.treatment == .live && live.staleCue == nil && live.checkedText?.hasPrefix("Checked ") == true)
        let stale = display(state(five: 20, weekly: 30), stale: true)
        #expect(stale.treatment == .stale && stale.staleCue == "Update needed")
        #expect(stale.rows.allSatisfy { $0.treatment == .stale })
        let passed = display(state(five: 20, weekly: 30, fiveReset: 60), at: now.addingTimeInterval(120))
        #expect(passed.treatment == .passed && passed.staleCue == "Reset passed")
        #expect(passed.rows.first?.treatment == .passed && passed.rows.last?.treatment == .live)
        #expect(passed.limiting?.period == .weekly)
        #expect(Set([live.glyphName, stale.glyphName]).count == 2)
        #expect(stale.glyphName == passed.glyphName)
    }

    @Test func glyphFollowsTheLimitingPeriodsUse() {
        #expect(display(state(five: nil, weekly: 5)).glyphName == "gauge.with.dots.needle.0percent")
        #expect(display(state(five: nil, weekly: 50)).glyphName == "gauge.with.dots.needle.50percent")
        #expect(display(state(five: 100, weekly: 5)).glyphName == "gauge.with.dots.needle.100percent")
    }

    /// The needle belongs to the reading, so "used" and "left" show the same one, also after a settings redraw (#161).
    @Test(arguments: [(17.0, "0", "33"), (42.0, "33", "50"), (58.0, "50", "67"), (84.0, "67", "100")])
    func glyphIgnoresTheDisplayDirectionAtEveryCutOff(cutOff: Double, below: String, above: String) {
        func check(_ reading: CodexLiveActivityAttributes.ContentState, _ needle: String, _ comment: Comment) {
            #expect(!reading.displaysUsedQuota)
            let used = reading.redrawn(showsUsedQuota: true, discreet: false)
            let back = used.redrawn(showsUsedQuota: false, discreet: false)
            for value in [reading, used, back] {
                #expect(display(value).glyphName == "gauge.with.dots.needle.\(needle)percent", comment)
            }
        }
        for (percent, needle) in [(cutOff - 0.01, below), (cutOff, above), (cutOff + 0.01, above)] {
            check(state(five: nil, weekly: percent), needle, "weekly \(percent)")
            check(state(five: percent, weekly: 0), needle, "5-hour \(percent)")
        }
        // Activities from before the five-hour fraction existed carry only the whole percentage left.
        for (percent, needle) in [(cutOff - 1, below), (cutOff, above), (cutOff + 1, above)] {
            check(.init(
                weeklyPercentLeft: 100, weeklyUsedFraction: 0, weeklyResetAt: nil,
                fiveHourPercentLeft: 100 - Int(percent), fiveHourResetAt: now.addingTimeInterval(3600), isStale: false
            ), needle, "5-hour whole \(percent)")
        }
    }

    @Test func directionChangesOnlyTheAmountsOfAnActivity() {
        for used in [false, true] {
            let live = display(state(five: 58, weekly: 58, used: used))
            #expect(live.limiting?.period == .fiveHour)
            let amount = used ? "58% used" : "42% left"
            #expect(live.accessibilitySummary.hasPrefix("\(amount) of 5-hour quota. Resets "))
            #expect(live.accessibilitySummary.contains(". \(amount) of weekly quota. Resets "))

            #expect(display(state(five: nil, weekly: 58, used: used), stale: true).glyphName == "arrow.triangle.2.circlepath")
            let beforeReset = display(state(five: 90, weekly: 58, used: used), at: now.addingTimeInterval(3599))
            #expect(beforeReset.limiting?.period == .fiveHour && beforeReset.glyphName == "gauge.with.dots.needle.100percent")
            let atReset = display(state(five: 90, weekly: 58, used: used), at: now.addingTimeInterval(3600))
            #expect(atReset.limiting?.period == .weekly && atReset.glyphName == "arrow.triangle.2.circlepath")

            let discreet = display(state(five: 58, weekly: 58, used: used, discreet: true))
            #expect(discreet.glyphName == discreet.level.systemImage)
            #expect(discreet.rows.allSatisfy { $0.fraction == 0 && $0.usedFraction == 0 })
        }
    }

    @Test func glyphFollowsTheReadingOfTheCurrentAccount() throws {
        let first = snapshot(fiveHour: nil, weekly: 58, email: "first@example.com")
        let second = snapshot(fiveHour: nil, weekly: 57, email: "second@example.com")
        #expect(first.account != second.account)
        for used in [false, true] {
            // To the second account and back: each switch shows the needle of the account now in use.
            let glyphs = try [first, second, first].map { reading in
                display(try #require(CodexLiveActivityPresentation.state(
                    snapshot: reading, showFiveHour: true, showUsedQuota: used
                ))).glyphName
            }
            let needles = ["67", "50", "67"].map { "gauge.with.dots.needle.\($0)percent" }
            #expect(glyphs == needles)
        }
    }

    @Test func oneAccountsStaleOrPassedReadingDoesNotCarryOverToTheOther() throws {
        let first = snapshot(fiveHour: nil, weekly: 58, email: "first@example.com")
        let second = snapshot(fiveHour: nil, weekly: 57, weeklyReset: 3600, email: "second@example.com")
        #expect(first.account != second.account)
        func glyph(_ reading: CodexSnapshot, used: Bool, stale: Bool = false, after: TimeInterval = 0) throws -> String {
            let value = try #require(CodexLiveActivityPresentation.state(
                snapshot: reading, showFiveHour: true, showUsedQuota: used, stale: stale
            ))
            return display(value, stale: value.isStale, at: now.addingTimeInterval(after)).glyphName
        }
        let refresh = "arrow.triangle.2.circlepath"
        for used in [false, true] {
            #expect(try glyph(first, used: used, stale: true) == refresh)
            #expect(try glyph(second, used: used) == "gauge.with.dots.needle.50percent")
            #expect(try glyph(first, used: used) == "gauge.with.dots.needle.67percent")
            // Only the second account's weekly window resets after an hour.
            #expect(try glyph(second, used: used, after: 3599) == "gauge.with.dots.needle.50percent")
            #expect(try glyph(second, used: used, after: 3600) == refresh)
            #expect(try glyph(first, used: used, after: 3600) == "gauge.with.dots.needle.67percent")
        }
    }

    @Test func discreetActivityCarriesNoFiguresInAnyPresentation() {
        for stale in [false, true] {
            let value = display(state(five: 100, weekly: 99, discreet: true), stale: stale)
            #expect(value.rows.allSatisfy { $0.amountText == nil && $0.amountWithDirection == nil })
            let text = value.accessibilitySummary + value.level.title + value.level.detail + value.glyphName
            #expect(!text.contains("%"), Comment(rawValue: text))
            #expect(!text.contains("100") && !text.contains("99"))
            #expect(!text.lowercased().contains("exhaust"))
            #expect(value.level == (stale ? .checkNeeded : .runningLow))
        }
        let calm = display(state(five: 5, weekly: 5, discreet: true))
        #expect(calm.level == .withinAllowance && calm.glyphName == "checkmark.circle")
    }

    @Test func fullDetailStillCarriesAmountPeriodAndAge() {
        let value = state(five: 100, weekly: 99)
        #expect(value.discreetEnabled == false)
        let text = display(value).accessibilitySummary
        #expect(text.contains("0% left") && text.contains("1% left") && text.contains("Checked"))
    }

    @Test func discreetFlagSurvivesBuildingStateAndOlderActivitiesDecodeAsFullDetail() throws {
        let built = try #require(CodexLiveActivityPresentation.state(
            snapshot: snapshot(fiveHour: 30, weekly: 40), showFiveHour: true, discreet: true
        ))
        #expect(built.discreetEnabled)
        #expect(try #require(CodexLiveActivityPresentation.state(snapshot: snapshot(fiveHour: 30, weekly: 40), showFiveHour: true)).discreetEnabled == false)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(built)) as? [String: Any])
        object.removeValue(forKey: "isDiscreet")
        let old = try JSONDecoder().decode(CodexLiveActivityAttributes.ContentState.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.discreetEnabled == false)
    }
}
