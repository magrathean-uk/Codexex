import Foundation
import Testing
@testable import CodexMeterCore

@Suite struct CodexQuotaFreshnessTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let utc = TimeZone(identifier: "UTC")!
    private let locale = Locale(identifier: "en_GB")

    @Test func staleDataAgesWithoutAFailureOrReset() {
        let freshness = CodexQuotaFreshness(observedAt: now, ageLimit: 1_800)
        #expect(freshness.observation(at: now.addingTimeInterval(1_799)) == .fresh(age: 1_799))
        #expect(freshness.observation(at: now.addingTimeInterval(1_800)) == .aged(age: 1_800))
        #expect(!freshness.isStale(at: now.addingTimeInterval(60)))
        #expect(freshness.isStale(at: now.addingTimeInterval(1_800)))
        #expect(CodexQuotaFreshness(observedAt: now, refreshFailed: true).isStale(at: now))
    }

    @Test func implausiblyFutureCheckIsRecognisable() {
        let freshness = CodexQuotaFreshness(observedAt: now.addingTimeInterval(3_600))
        #expect(freshness.observation(at: now) == .implausiblyFuture(ahead: 3_600))
        #expect(freshness.isStale(at: now))
        let text = CodexTimeText.checkedText(now.addingTimeInterval(3_600), now: now, timeZone: utc, locale: locale)
        #expect(text.contains("later than this device's clock"))
    }

    /// The Mac marks a reading as old at each `nextDeadline`, so the end of the tolerance must not be one.
    @Test func endOfTheFutureToleranceIsNotADeadline() {
        let ahead = CodexQuotaFreshness(observedAt: now.addingTimeInterval(61), ageLimit: 1_800)
        #expect(ahead.becomesPlausible(after: now) == now.addingTimeInterval(1))
        #expect(ahead.becomesPlausible(after: now.addingTimeInterval(1)) == nil)
        #expect(ahead.nextDeadline(after: now) == now.addingTimeInterval(1_861))
        #expect(CodexQuotaFreshness(observedAt: now.addingTimeInterval(60)).becomesPlausible(after: now) == nil)
        #expect(CodexQuotaFreshness(observedAt: nil).becomesPlausible(after: now) == nil)
    }

    @Test func resetBoundaryCrossedOfflineIsPerPeriodAndNeverARefill() {
        let fiveHourReset = now.addingTimeInterval(3_600)
        let weeklyReset = now.addingTimeInterval(3 * 86_400)
        let later = fiveHourReset.addingTimeInterval(120)
        // Only the 5-hour period has passed; the weekly period is untouched.
        #expect(CodexResetStatus(resetAt: fiveHourReset, now: later) == .passed(fiveHourReset))
        #expect(CodexResetStatus(resetAt: weeklyReset, now: later) == .upcoming(weeklyReset))
        #expect(CodexResetStatus(resetAt: nil, now: later) == .unavailable)
        #expect(CodexTimeText.resetLine(.passed(fiveHourReset), now: later) == "Reset passed · check again")
        #expect(CodexTimeText.resetLine(.unavailable, now: later) == "Reset time unavailable")
        // The observation itself is still fresh; only the external deadline reflects the reset.
        let freshness = CodexQuotaFreshness(observedAt: now, ageLimit: 86_400)
        #expect(!freshness.observationIsExpired(at: later))
        #expect(freshness.isStale(at: later, resetDates: [fiveHourReset, weeklyReset]))
        #expect(!freshness.isStale(at: now, resetDates: [fiveHourReset, weeklyReset]))
    }

    @Test func externalDeadlineIsTheEarliestRelevantOne() {
        let reset = now.addingTimeInterval(600)
        let freshness = CodexQuotaFreshness(observedAt: now, ageLimit: 1_800)
        #expect(freshness.nextDeadline(after: now, resetDates: [reset, nil]) == reset)
        #expect(freshness.nextDeadline(after: now, resetDates: [nil]) == now.addingTimeInterval(1_800))
        #expect(freshness.nextDeadline(after: now.addingTimeInterval(700), resetDates: [reset]) == now.addingTimeInterval(1_800))
        // Live Activity stale date follows the same rule.
        #expect(CodexLiveActivityPresentation.staleDate(capturedAt: now, cadence: 600, resetDates: [reset]) == reset)
        #expect(CodexLiveActivityPresentation.staleDate(capturedAt: now, cadence: 600, resetDates: [now.addingTimeInterval(-5)]) == now.addingTimeInterval(1_800))
    }

    @Test func widgetUsesTheSharedDeadlines() {
        let quota = CodexSnapshot(capturedAt: now, executablePath: "t", account: .init(authType: "chatGPT", email: nil, planType: nil),
            limits: [.init(id: "codex", rawLimitName: nil, bucket: .codex,
                           primary: .init(usedPercent: 10, windowDurationMinutes: 300, resetsAt: now.addingTimeInterval(600)),
                           secondary: .init(usedPercent: 20, windowDurationMinutes: 10_080, resetsAt: now.addingTimeInterval(86_400)), credits: nil)])
        let value = MonitoringWidgetSnapshot(snapshot: quota)
        #expect(!value.quotaIsStale(at: now))
        #expect(value.nextQuotaDeadline(after: now) == now.addingTimeInterval(600))
        #expect(value.quotaIsStale(at: now.addingTimeInterval(600)))
    }

    @Test func relativeDurationKeepsHoursAndNamesElapsedDirection() {
        #expect(CodexTimeText.relativeDuration(from: now, to: now.addingTimeInterval(47 * 3_600)) == "in 47 h")
        #expect(CodexTimeText.relativeDuration(from: now, to: now.addingTimeInterval(49 * 3_600)) == "in 2 d 1 h")
        #expect(CodexTimeText.relativeDuration(from: now, to: now.addingTimeInterval(12 * 60)) == "in 12 min")
        #expect(CodexTimeText.relativeDuration(from: now, to: now.addingTimeInterval(-(3 * 3_600 + 300))) == "3 h 05 m ago")
        #expect(CodexTimeText.relativeDuration(from: now, to: now.addingTimeInterval(-47 * 3_600)) == "47 h ago")
        #expect(CodexFormatting.relativeResetText(now: now, resetAt: now.addingTimeInterval(-300)) == "reset 5m ago")
        #expect(CodexFormatting.relativeResetText(now: now, resetAt: now.addingTimeInterval(300)) == "resets in 5m")
    }

    @Test func previousDayCheckShowsItsDay() {
        // 1_800_000_000 is 2027-01-15 08:00 UTC.
        let yesterdayEvening = now.addingTimeInterval(-10 * 3_600)
        let text = CodexTimeText.checkedText(yesterdayEvening, now: now, timeZone: utc, locale: locale)
        #expect(text == "Checked Yesterday 22:00 · 10 h ago")
        let sameDay = CodexTimeText.checkedText(now.addingTimeInterval(-600), now: now, timeZone: utc, locale: locale)
        #expect(sameDay == "Checked Today 07:50 · 10 min ago")
        #expect(CodexTimeText.checkedText(nil, now: now) == "Not checked yet")
    }

    @Test func timeZoneChangeKeepsTheInstant() {
        let reset = now.addingTimeInterval(47 * 3_600)
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let utcLine = CodexTimeText.resetLine(.upcoming(reset), now: now, timeZone: utc, locale: locale)
        let tokyoLine = CodexTimeText.resetLine(.upcoming(reset), now: now, timeZone: tokyo, locale: locale)
        #expect(utcLine != tokyoLine)
        #expect(utcLine.hasSuffix("· in 47 h"))
        #expect(tokyoLine.hasSuffix("· in 47 h"))
        #expect(CodexResetStatus(resetAt: reset, now: now).date == reset)
        #expect(CodexTimeText.clock(reset, timeZone: tokyo, locale: locale) != CodexTimeText.clock(reset, timeZone: utc, locale: locale))
    }

    @Test func accountScopeIsOpaqueAndStable() throws {
        let a = CodexAccount(authType: "chatGPT", email: "Account-A@example.test", planType: "pro")
        let scopeA = try #require(CodexAccountScope(account: a))
        #expect(!scopeA.rawValue.contains("example"))
        #expect(scopeA == CodexAccountScope(account: .init(authType: "chatGPT", email: " account-a@example.test ", planType: "plus")))
        #expect(scopeA != CodexAccountScope(account: .init(authType: "chatGPT", email: "account-b@example.test", planType: "pro")))
        #expect(CodexAccountScope(account: .init(authType: "chatGPT", email: nil, planType: nil)) == nil)
    }
}
