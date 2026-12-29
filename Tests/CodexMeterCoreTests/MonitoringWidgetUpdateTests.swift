import Foundation
import Testing
@testable import CodexMeterCore

@Suite struct MonitoringWidgetUpdateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func quota(at date: Date, weeklyUsed: Double = 30) -> CodexSnapshot {
        CodexSnapshot(capturedAt: date, executablePath: "Synthetic",
            account: .init(authType: "chatGPT", email: "sample@example.invalid", planType: "plus"),
            limits: [.init(id: "codex", rawLimitName: nil, bucket: .codex,
                           primary: .init(usedPercent: 10, windowDurationMinutes: 300, resetsAt: date.addingTimeInterval(3_600)),
                           secondary: .init(usedPercent: weeklyUsed, windowDurationMinutes: 10_080, resetsAt: date.addingTimeInterval(86_400)),
                           credits: nil)])
    }

    private func reading(_ date: Date, weeklyUsed: Double = 30, stale: Bool = false) -> MonitoringWidgetQuotaReading {
        .init(snapshot: quota(at: date, weeklyUsed: weeklyUsed), isStale: stale)
    }

    private func api(_ amount: String, at date: Date, stale: Bool = false) -> MonitoringWidgetAPIReading {
        .init(remainingUSD: Decimal(string: amount)!, observedAt: date, isStale: stale)
    }

    private func installed() -> MonitoringWidgetSnapshot {
        MonitoringWidgetSnapshot.merged(current: nil, update: .init(
            quota: .updated(reading(now.addingTimeInterval(-600), weeklyUsed: 30)),
            api: .updated(api("2.37", at: now.addingTimeInterval(-1_200)))))
    }

    @Test func quotaOnlyWakeKeepsAPIAmountAndOriginalTimestamp() {
        let before = installed()
        let after = MonitoringWidgetSnapshot.merged(current: before, update: .init(quota: .updated(reading(now, weeklyUsed: 45))))
        #expect(after.weeklyPercentLeft == 55)
        #expect(after.quotaUpdatedAt == now)
        #expect(after.apiRemainingUSD == Decimal(string: "2.37"))
        #expect(after.apiUpdatedAt == now.addingTimeInterval(-1_200))
        #expect(!after.apiStale)
        #expect(after.isValid)
        #expect(MonitoringWidgetSnapshot.changedKinds(from: before, to: after) == [MonitoringWidgetStore.quotaKind])
    }

    /// Two synthetic accounts with the same value in different periods: a period or mark of the first one
    /// that stayed behind would show on the second one's reading.
    @Test func accountSwitchTakesOverNeitherPeriodNorMarkNorPercentage() throws {
        func account(_ email: String, fiveHour: Double? = nil, weekly: Double? = nil, at date: Date) -> CodexSnapshot {
            CodexSnapshot(capturedAt: date, executablePath: "Synthetic",
                account: .init(authType: "chatGPT", email: email, planType: "plus"),
                limits: [.init(id: "codex", rawLimitName: nil, bucket: .codex,
                    primary: fiveHour.map { .init(usedPercent: $0, windowDurationMinutes: 300, resetsAt: now.addingTimeInterval(3_600)) },
                    secondary: weekly.map { .init(usedPercent: $0, windowDurationMinutes: 10_080, resetsAt: now.addingTimeInterval(86_400)) },
                    credits: nil)])
        }
        let first = MonitoringWidgetSnapshot.merged(current: nil, update: .init(quota: .updated(.init(
            snapshot: account("first@example.invalid", fiveHour: 85.5, at: now.addingTimeInterval(-600)), isStale: true))), now: now)
        #expect(first.quotaPresentation(now: now).circular == .init(periodText: "5h", leftText: "15%", leftFraction: 0.145, mark: "Stale"))
        let signedOut = MonitoringWidgetSnapshot.merged(current: first, update: .init(quota: .cleared), now: now)
        #expect(signedOut.quotaPresentation(now: now).circular == nil)

        let second = account("second@example.invalid", weekly: 85.5, at: now)
        for held in [first, signedOut] {
            let shown = MonitoringWidgetSnapshot.merged(current: held, update: .init(quota: .updated(.init(snapshot: second, isStale: false))), now: now)
                .quotaPresentation(now: now)
            #expect(shown.rows.map(\.period) == [.weekly])
            #expect(shown.circular == .init(periodText: "Wk", leftText: "15%", leftFraction: 0.145, mark: nil))
        }

        // The Live Activity of the second account is built from its own reading alone.
        let earlier = try #require(CodexLiveActivityPresentation.state(
            snapshot: account("first@example.invalid", fiveHour: 14.5, weekly: 28.5, at: now), showFiveHour: true))
        #expect(earlier.fiveHourUsedPercent == 14.5 && earlier.weeklyUsedPercent == 28.5)
        let activity = try #require(CodexLiveActivityPresentation.state(snapshot: second, showFiveHour: true))
        #expect(activity.weeklyUsedPercent == 85.5 && activity.fiveHourUsedPercent == nil)
    }

    @Test func apiOnlySuccessKeepsQuotaAndItsAge() {
        let before = installed()
        let after = MonitoringWidgetSnapshot.merged(current: before, update: .init(api: .updated(api("1.10", at: now))))
        #expect(after.apiRemainingUSD == Decimal(string: "1.10"))
        #expect(after.weeklyPercentLeft == before.weeklyPercentLeft)
        #expect(after.quotaUpdatedAt == before.quotaUpdatedAt)
        #expect(after.weeklyResetAt == before.weeklyResetAt)
        #expect(MonitoringWidgetSnapshot.changedKinds(from: before, to: after) == [MonitoringWidgetStore.apiKind])
    }

    @Test func genuineAPIFailureMarksRetainedBalanceStale() {
        let before = installed()
        let after = MonitoringWidgetSnapshot.merged(current: before, update: .init(api: .markedStale))
        #expect(after.apiRemainingUSD == Decimal(string: "2.37"))
        #expect(after.apiUpdatedAt == before.apiUpdatedAt)
        #expect(after.apiStale)
        #expect(after.quotaUpdatedAt == before.quotaUpdatedAt)
    }

    @Test func olderUpdateCannotReplaceNewerObservation() {
        let before = installed()
        let after = MonitoringWidgetSnapshot.merged(current: before, update: .init(
            quota: .updated(reading(now.addingTimeInterval(-3_000), weeklyUsed: 90)),
            api: .updated(api("9.99", at: now.addingTimeInterval(-3_000)))), now: now)
        #expect(after == before)
        #expect(MonitoringWidgetSnapshot.changedKinds(from: before, to: after).isEmpty)
    }

    @Test func readingFromAWrongClockInTheFutureIsReplaced() {
        func merged(heldAhead: TimeInterval) -> MonitoringWidgetSnapshot {
            let held = MonitoringWidgetSnapshot.merged(current: nil, update: .init(
                quota: .updated(reading(now.addingTimeInterval(heldAhead), weeklyUsed: 30)),
                api: .updated(api("2.37", at: now.addingTimeInterval(heldAhead)))))
            return .merged(current: held, update: .init(
                quota: .updated(reading(now, weeklyUsed: 45)), api: .updated(api("1.10", at: now))), now: now)
        }
        let corrected = merged(heldAhead: 6 * 3_600)
        #expect(corrected.weeklyPercentLeft == 55 && corrected.quotaUpdatedAt == now)
        #expect(corrected.apiRemainingUSD == Decimal(string: "1.10") && corrected.apiUpdatedAt == now)
        // Within the tolerance the later reading still wins.
        #expect(merged(heldAhead: 30).weeklyPercentLeft == 70)
        #expect(merged(heldAhead: 30).apiRemainingUSD == Decimal(string: "2.37"))
    }

    @Test func ageLimitIsKeptAndReloadsBothKindsWhenItChanges() {
        let before = installed()
        let hourly = MonitoringWidgetSnapshot.merged(current: before, update: .init(ageLimit: 7_200))
        #expect(hourly.ageLimit == 7_200)
        #expect(MonitoringWidgetSnapshot.changedKinds(from: before, to: hourly)
                == [MonitoringWidgetStore.quotaKind, MonitoringWidgetStore.apiKind])
        #expect(MonitoringWidgetSnapshot.merged(current: hourly, update: .init(api: .cleared)).ageLimit == 7_200)
        // The standard limit is what a snapshot without one already uses.
        let standard = MonitoringWidgetSnapshot.merged(current: before, update: .init(ageLimit: 1_800))
        #expect(MonitoringWidgetSnapshot.changedKinds(from: before, to: standard).isEmpty)
    }

    @Test func unchangedSourcesRequestNoReload() {
        let before = installed()
        let after = MonitoringWidgetSnapshot.merged(current: before, update: .init())
        #expect(after == before)
        #expect(MonitoringWidgetSnapshot.changedKinds(from: before, to: after).isEmpty)
    }

    @Test func deliberateClearRemovesOnlyThatSource() {
        let before = installed()
        let noAPI = MonitoringWidgetSnapshot.merged(current: before, update: .init(api: .cleared))
        #expect(noAPI.apiRemainingUSD == nil && noAPI.apiUpdatedAt == nil)
        #expect(noAPI.weeklyPercentLeft == before.weeklyPercentLeft)
        let noQuota = MonitoringWidgetSnapshot.merged(current: before, update: .init(quota: .cleared))
        #expect(noQuota.weeklyPercentLeft == nil && noQuota.quotaUpdatedAt == nil)
        #expect(noQuota.apiRemainingUSD == before.apiRemainingUSD)
        #expect(MonitoringWidgetSnapshot.merged(current: before, update: .clearAll) == .empty)
    }

    @Test func previewTransitionsNeverCarryReadingsAcross() {
        let live = installed()
        let sample = MonitoringWidgetSnapshot.merged(current: live, update: .init(
            quota: .updated(reading(now)), api: .unchanged, isPreview: true))
        #expect(sample.isPreview)
        #expect(sample.apiRemainingUSD == nil)
        let back = MonitoringWidgetSnapshot.merged(current: sample, update: .init(api: .unchanged))
        #expect(!back.isPreview)
        #expect(back.weeklyPercentLeft == nil)
        #expect(back.apiRemainingUSD == nil)
    }

    @Test func invalidStoredValueIsTreatedAsEmpty() {
        let invalid = MonitoringWidgetSnapshot(apiRemainingUSD: 5, apiUpdatedAt: nil)
        #expect(!invalid.isValid)
        let after = MonitoringWidgetSnapshot.merged(current: invalid, update: .init(quota: .updated(reading(now))))
        #expect(after.isValid)
        #expect(after.apiRemainingUSD == nil)
    }
}
