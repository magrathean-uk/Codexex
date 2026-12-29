import Foundation
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

final class CodexUsageInsightsTests: XCTestCase {
    func testInsightsAreNilWithoutCodexLimit() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(
            now: now,
            limits: [
                CodexLimit(
                    id: "other",
                    rawLimitName: "Other",
                    bucket: .other,
                    primary: CodexQuotaWindow(
                        usedPercent: 22,
                        windowDurationMinutes: 300,
                        resetsAt: now.addingTimeInterval(60 * 60)
                    ),
                    secondary: nil
                )
            ]
        )

        XCTAssertNil(
            CodexUsageHistoryAnalytics.insights(
                snapshot: snapshot,
                samples: [],
                now: now
            )
        )
    }

    func testFiveHourPressureUsesFixedThresholds() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cases: [(Double, TimeInterval, CodexUsageInsightTone)] = [
            (90, 31 * 60, .danger),
            (80, 121 * 60, .danger),
            (70, 31 * 60, .caution),
            (50, 121 * 60, .caution),
            (69, 31 * 60, .safe),
            (99, 25 * 60, .safe),
            (100, 25 * 60, .danger),
            (95, 30 * 60, .safe),
            (100, 30 * 60, .danger),
            (100, 60, .danger),
        ]

        for (usedPercent, secondsToReset, expectedTone) in cases {
            let insights = CodexUsageHistoryAnalytics.insights(
                snapshot: makeSnapshot(
                    now: now,
                    fiveHourUsed: usedPercent,
                    fiveHourReset: now.addingTimeInterval(secondsToReset),
                    weeklyUsed: 40,
                    weeklyReset: now.addingTimeInterval(3 * 24 * 60 * 60)
                ),
                samples: [],
                now: now
            )

            XCTAssertEqual(insights?.fiveHourPressure.tone, expectedTone)
            XCTAssertEqual(insights?.fiveHourPressure.message, "\(Int(usedPercent.rounded()))% used")
        }
    }

    func testFiveHourPressureUsesCautionWhenResetIsUnknown() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let insights = CodexUsageHistoryAnalytics.insights(
            snapshot: makeSnapshot(
                now: now,
                fiveHourUsed: 24,
                fiveHourReset: nil,
                weeklyUsed: 40,
                weeklyReset: now.addingTimeInterval(3 * 24 * 60 * 60),
                includeFiveHourReset: false
            ),
            samples: [],
            now: now
        )

        XCTAssertEqual(insights?.fiveHourPressure.tone, .caution)
        XCTAssertEqual(insights?.fiveHourPressure.detail, "Reset unknown")
    }

    func testWeeklyPaceUsesElapsedFractionProjectionForSafeForecast() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval(24 * 60 * 60)
        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 20, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 20, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 20, weeklyReset: resetAt, now: now),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.tone, .safe)
        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.message, "Projected 23% by reset")
        XCTAssertEqual(forecast.currentPercent, 20)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 23.333333333333336, accuracy: 0.001)
        XCTAssertEqual(forecast.detail, "66% under pace · 3 samples")
    }

    func testWeeklyPaceUsesElapsedFractionProjectionForCautionForecast() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval(5 * 24 * 60 * 60)
        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 15, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 20, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 25, weeklyReset: resetAt, now: now),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.tone, .caution)
        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.message, "Projected 88% by reset")
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 87.5, accuracy: 0.001)
        XCTAssertEqual(forecast.detail, "4% under pace · 3 samples")
    }

    func testWeeklyPaceUsesElapsedFractionProjectionForDangerForecast() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval(5 * 24 * 60 * 60)
        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 30, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 35, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 40, weeklyReset: resetAt, now: now),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.tone, .danger)
        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.message, "Projected 140% by reset")
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 140, accuracy: 0.001)
        XCTAssertEqual(forecast.detail, "11% over pace · 3 samples")
    }

    func testWeeklyPaceWaitsUntilCycleHasEnoughCoverage() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval((7 * 24 * 60 * 60) - (60 * 60))
        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 8, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 9, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 10, weeklyReset: resetAt, now: now),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.message, "Learning this cycle")
        XCTAssertEqual(forecast.tone, .caution)
        XCTAssertEqual(forecast.confidence, .learning)
        XCTAssertEqual(forecast.currentPercent, 10)
        XCTAssertNil(forecast.projectedPercentAtReset)
    }

    func testWeeklyPaceUsesPriorCyclesForEarlyEstimate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let currentReset = now.addingTimeInterval((6 * 24 + 12) * 60 * 60)
        let priorResetA = now.addingTimeInterval(-(24 * 60 * 60))
        let priorResetB = now.addingTimeInterval(-(8 * 24 * 60 * 60))

        let samples = [
            makeSample(hoursAgo: 1, fiveHour: 20, weekly: 8, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 0, fiveHour: 21, weekly: 9, weeklyReset: currentReset, now: now),
            makeSample(at: now.addingTimeInterval(-2 * 24 * 60 * 60), fiveHour: 18, weekly: 62, weeklyReset: priorResetA),
            makeSample(at: now.addingTimeInterval(-3 * 24 * 60 * 60), fiveHour: 19, weekly: 74, weeklyReset: priorResetA),
            makeSample(at: now.addingTimeInterval(-9 * 24 * 60 * 60), fiveHour: 16, weekly: 58, weeklyReset: priorResetB),
            makeSample(at: now.addingTimeInterval(-10 * 24 * 60 * 60), fiveHour: 17, weekly: 64, weeklyReset: priorResetB),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.message, "Early estimate 69% by reset")
        XCTAssertEqual(forecast.tone, .safe)
        XCTAssertEqual(forecast.confidence, .estimatedFromHistory)
        XCTAssertEqual(forecast.currentPercent, 9)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 69, accuracy: 0.001)
        XCTAssertEqual(forecast.detail, "From 2 prior cycles")
    }

    func testWeeklyPaceFlagsHotStartBeforeMinimumCoverage() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let currentReset = now.addingTimeInterval((6 * 24 * 60 * 60) + (10 * 60 * 60))
        let priorResetA = currentReset.addingTimeInterval(-(7 * 24 * 60 * 60))
        let priorResetB = currentReset.addingTimeInterval(-(14 * 24 * 60 * 60))

        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 5, weekly: 22, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 1, fiveHour: 6, weekly: 23, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 0, fiveHour: 7, weekly: 24, weeklyReset: currentReset, now: now),
            makeSample(at: priorResetA.addingTimeInterval(-60 * 60), fiveHour: 18, weekly: 24, weeklyReset: priorResetA),
            makeSample(at: priorResetB.addingTimeInterval(-60 * 60), fiveHour: 19, weekly: 24, weeklyReset: priorResetB),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.tone, .danger)
        XCTAssertEqual(forecast.confidence, .volatile)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 116.4, accuracy: 0.001)
        XCTAssertEqual(forecast.paceVariancePercent ?? -1, 15.666_666, accuracy: 0.001)
        XCTAssertEqual(forecast.detail, "Volatile · 16% over pace · 3 samples")
    }

    func testWeeklyPaceMarksVolatileProjectionWhenProjectionSwings() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cycleDuration = 7 * 24 * 60 * 60
        let cycleStart = now.addingTimeInterval(-(2 * 24 * 60 * 60))
        let resetAt = cycleStart.addingTimeInterval(TimeInterval(cycleDuration))

        let samples = [
            makeSample(at: cycleStart.addingTimeInterval(20 * 60 * 60), fiveHour: 12, weekly: 18, weeklyReset: resetAt),
            makeSample(at: cycleStart.addingTimeInterval(28 * 60 * 60), fiveHour: 20, weekly: 30, weeklyReset: resetAt),
            makeSample(at: cycleStart.addingTimeInterval(34 * 60 * 60), fiveHour: 18, weekly: 31, weeklyReset: resetAt),
            makeSample(at: cycleStart.addingTimeInterval(42 * 60 * 60), fiveHour: 19, weekly: 47, weeklyReset: resetAt),
            makeSample(at: cycleStart.addingTimeInterval(48 * 60 * 60), fiveHour: 21, weekly: 49, weeklyReset: resetAt),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .volatile)
        XCTAssertTrue(forecast.detail?.contains("Volatile") ?? false)
    }

    func testWeeklyPaceUsesMatchingLocalPatternWhenHistoryIsStrong() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let currentReset = now.addingTimeInterval(5 * 24 * 60 * 60)
        let firstPriorReset = currentReset.addingTimeInterval(-7 * 24 * 60 * 60)
        let secondPriorReset = currentReset.addingTimeInterval(-14 * 24 * 60 * 60)

        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 20, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 21, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 22, weeklyReset: currentReset, now: now),
            makeSample(at: now.addingTimeInterval(-7 * 24 * 60 * 60), fiveHour: 18, weekly: 24, weeklyReset: firstPriorReset),
            makeSample(at: firstPriorReset.addingTimeInterval(-60 * 60), fiveHour: 19, weekly: 90, weeklyReset: firstPriorReset),
            makeSample(at: now.addingTimeInterval(-14 * 24 * 60 * 60), fiveHour: 17, weekly: 20, weeklyReset: secondPriorReset),
            makeSample(at: secondPriorReset.addingTimeInterval(-60 * 60), fiveHour: 18, weekly: 86, weeklyReset: secondPriorReset),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .patternMatched)
        XCTAssertEqual(forecast.message, "Projected 85% by reset")
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 85.25, accuracy: 0.001)
        XCTAssertEqual(forecast.detail, "Pattern matched · 3 samples")
    }

    func testWeeklyPaceUsesPriorCyclesAsBrakeForHotEarlyProjection() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let currentReset = now.addingTimeInterval(5 * 24 * 60 * 60)
        let firstPriorReset = currentReset.addingTimeInterval(-7 * 24 * 60 * 60)
        let secondPriorReset = currentReset.addingTimeInterval(-14 * 24 * 60 * 60)

        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 30, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 35, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 40, weeklyReset: currentReset, now: now),
            makeSample(at: firstPriorReset.addingTimeInterval(-12 * 60 * 60), fiveHour: 18, weekly: 66, weeklyReset: firstPriorReset),
            makeSample(at: secondPriorReset.addingTimeInterval(-8 * 60 * 60), fiveHour: 17, weekly: 72, weeklyReset: secondPriorReset),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.tone, .caution)
        XCTAssertEqual(forecast.message, "Projected 97% by reset")
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 97.4, accuracy: 0.001)
    }

    func testModelReadinessReportsMlGateProgress() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 24, weeklyReset: now.addingTimeInterval(5 * 24 * 60 * 60), now: now)
        ]

        let readiness = CodexUsageHistoryAnalytics.modelReadiness(from: samples, series: .weekly)

        XCTAssertFalse(readiness.isReady)
        XCTAssertEqual(readiness.historyDays, 0)
        XCTAssertEqual(readiness.sampleCount, 1)
        XCTAssertEqual(readiness.cycleCount, 1)
        XCTAssertEqual(readiness.requiredHistoryDays, 30)
        XCTAssertEqual(readiness.requiredSamples, 40)
        XCTAssertEqual(readiness.requiredCycles, 4)
    }

    func testWeeklyPaceUsesMachineLearningAfterEnoughHistory() {
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)
        let currentStart = resetAt.addingTimeInterval(-(7 * 24 * 60 * 60))
        let priorFinals: [Double] = [68, 72, 70, 74, 69, 73]
        var samples = priorFinals.enumerated().flatMap { offset, finalPercent in
            makeWeeklyCycleSamples(
                resetAt: resetAt.addingTimeInterval(-Double(offset + 1) * 7 * 24 * 60 * 60),
                finalPercent: finalPercent
            )
        }
        samples += [
            makeSample(at: currentStart.addingTimeInterval(36 * 60 * 60), fiveHour: 20, weekly: 24, weeklyReset: resetAt),
            makeSample(at: currentStart.addingTimeInterval(42 * 60 * 60), fiveHour: 21, weekly: 27, weeklyReset: resetAt),
            makeSample(at: currentStart.addingTimeInterval(48 * 60 * 60), fiveHour: 22, weekly: 30, weeklyReset: resetAt),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .machineLearned)
        XCTAssertTrue((forecast.projectedPercentAtReset ?? 0) < 90)
        XCTAssertTrue((forecast.projectedPercentAtReset ?? 0) > 60)
        let lower = forecast.likelyLowerPercent ?? 0
        let upper = forecast.likelyUpperPercent ?? 0
        XCTAssertEqual((lower + upper) / 2, forecast.projectedPercentAtReset ?? -1, accuracy: 0.001)
        XCTAssertTrue(forecast.modelReadiness?.isReady ?? false)
    }

    // MARK: Projections the samples support

    func testQuietWeekIsNotLiftedTowardsEarlierWeeksNearTheReset() {
        // Three weeks reach the pattern only, five alike weeks bring the regression in as well.
        for finals in [[88.0, 95, 100], [88, 89, 90, 91, 92]] {
            let earlier = makeEarlierWeeks(finals: finals) { end, hour in end * hour / 168 }
            for (lastHour, limit) in [(159.5, 10.0), (165.5, 6.5)] {
                let current = makeWeek(through: lastHour) { min(5, 5 * $0 / 24) }

                let forecast = CodexUsageHistoryAnalytics.forecast(from: earlier + current, series: .weekly)

                XCTAssertEqual(forecast.currentPercent, 5)
                XCTAssertLessThan(forecast.projectedPercentAtReset ?? 100, limit)
                XCTAssertLessThan(forecast.likelyUpperPercent ?? 100, 18)
            }
        }
    }

    func testHighWeekAfterVeryDifferentWeeksIsNotCalledSafe() {
        let earlier = makeEarlierWeeks(finals: [30, 40, 50, 80, 95]) { end, hour in end * hour / 168 }
        let current = makeWeek(through: 48) { 110 * $0 / 168 }

        let forecast = CodexUsageHistoryAnalytics.forecast(from: earlier + current, series: .weekly)

        XCTAssertGreaterThan(forecast.projectedPercentAtReset ?? 0, 95)
        XCTAssertNotEqual(forecast.tone, .safe)
    }

    func testOrdinaryWeekBelowEarlierWeeksStaysSafeNearTheReset() {
        let earlier = makeEarlierWeeks(finals: [90, 95, 100]) { end, hour in end * hour / 168 }
        let current = makeWeek(through: 165.5) { 60 * $0 / 168 }

        let forecast = CodexUsageHistoryAnalytics.forecast(from: earlier + current, series: .weekly)

        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 60.2, accuracy: 0.1)
        XCTAssertEqual(forecast.tone, .safe)
    }

    func testEvenUseIsNotVolatile() {
        let samples = makeWeek(through: 84) { 105 * $0 / 168 }

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 105, accuracy: 0.001)
        XCTAssertEqual(forecast.tone, .danger)
    }

    func testWorkingDaysWithQuietNightsAreNotVolatile() {
        let samples = makeWeek(through: 96) { workingDayUse(total: 60, hour: $0) }

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 84, accuracy: 0.001)
    }

    func testHeavyWeekAfterLightWeeksIsNotCalledSafe() {
        let earlier = makeEarlierWeeks(finals: [25, 28, 30, 32, 35]) { end, hour in
            workingDayUse(total: end, hour: hour)
        }
        let current = makeWeek(through: 72) { 140 * $0 / 168 }

        let forecast = CodexUsageHistoryAnalytics.forecast(from: earlier + current, series: .weekly)

        XCTAssertTrue(forecast.modelReadiness?.isReady ?? false)
        XCTAssertEqual(forecast.currentPercent ?? -1, 60, accuracy: 0.001)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 108, accuracy: 0.001)
        XCTAssertEqual(forecast.tone, .danger)
    }

    func testEarlierWeekCountsOnlyWhenItsEndIsKnown() {
        let current = [(46.0, 30.0), (47, 35), (48, 40)].map { hour, used in
            makeSample(at: cycleReset.addingTimeInterval((hour - 168) * 3_600), fiveHour: 10, weekly: used, weeklyReset: cycleReset)
        }
        func projection(earlier: [CodexUsageHistorySample]) -> Double? {
            CodexUsageHistoryAnalytics.forecast(from: earlier + current, series: .weekly).projectedPercentAtReset
        }

        // Seen on their first day only: 10% is not how those weeks ended.
        let dayOneOnly = makeEarlierWeeks(finals: [70, 70], through: 24) { end, hour in end * hour / 168 }
        XCTAssertEqual(projection(earlier: dayOneOnly) ?? -1, 140, accuracy: 0.001)

        // Already full on day two: the end is known, although no later reading exists.
        let fullEarly = makeEarlierWeeks(finals: [100, 100], through: 48) { end, hour in end * hour / 48 }
        XCTAssertEqual(projection(earlier: fullEarly) ?? -1, 116, accuracy: 0.001)
    }

    func testEarlierWeekWithASlightlySkewedResetStaysOneWeek() {
        func earlierWeek(_ weeksAgo: Int, end: Double, skew: (Double) -> TimeInterval) -> [CodexUsageHistorySample] {
            let resetAt = cycleReset.addingTimeInterval(-Double(weeksAgo) * 168 * 3_600)
            return stride(from: 0.0, through: 167.5, by: 0.5).map { hour in
                makeSample(
                    at: resetAt.addingTimeInterval((hour - 168) * 3_600),
                    fiveHour: 10,
                    weekly: end * hour / 168,
                    weeklyReset: resetAt.addingTimeInterval(skew(hour))
                )
            }
        }

        // The reset alternates by 20 seconds: still a single earlier week, too few to slow the pace.
        let single = earlierWeek(1, end: 70) { $0.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 20 }
        let hot = makeWeek(from: 46, through: 48) { 40 * $0 / 48 }
        let hotForecast = CodexUsageHistoryAnalytics.forecast(from: single + hot, series: .weekly)
        XCTAssertEqual(hotForecast.projectedPercentAtReset ?? -1, 140, accuracy: 0.001)
        XCTAssertEqual(hotForecast.modelReadiness?.cycleCount, 2)

        // The reset moves by 20 seconds halfway: the first half still belongs to a finished week.
        let quiet = makeWeek(from: 46, through: 48) { 20 * $0 / 48 }
        func quietForecast(skew: @escaping (Double) -> TimeInterval) -> CodexUsageForecast {
            let earlier = earlierWeek(1, end: 88, skew: skew) + earlierWeek(2, end: 95, skew: skew)
            return CodexUsageHistoryAnalytics.forecast(from: earlier + quiet, series: .weekly)
        }
        let exact = quietForecast { _ in 0 }
        let moved = quietForecast { $0 < 84 ? 0 : 20 }
        XCTAssertEqual(exact.confidence, .patternMatched)
        XCTAssertEqual(moved.confidence, .patternMatched)
        XCTAssertEqual(moved.projectedPercentAtReset ?? -1, exact.projectedPercentAtReset ?? -2, accuracy: 0.001)
    }

    func testWeeksOfAnotherPlanDoNotFeedTheEstimate() {
        func week(_ weeksAgo: Int, plan: String?, end: Double, through lastHour: Double = 167.5) -> [CodexUsageHistorySample] {
            makeWeek(weeksAgo: weeksAgo, through: lastHour) { end * $0 / lastHour }.map {
                CodexUsageHistorySample(capturedAt: $0.capturedAt, fiveHour: $0.fiveHour, weekly: $0.weekly, planType: plan)
            }
        }
        func projection(earlierPlans: [String?]) -> Double? {
            let earlier = earlierPlans.enumerated().flatMap { week($0.offset + 1, plan: $0.element, end: 90) }
            return CodexUsageHistoryAnalytics.forecast(
                from: earlier + week(0, plan: "pro", end: 2, through: 10),
                series: .weekly
            ).projectedPercentAtReset
        }

        XCTAssertEqual(projection(earlierPlans: ["pro", "pro"]) ?? -1, 90, accuracy: 0.001)
        XCTAssertNil(projection(earlierPlans: ["plus", "plus"]))
        // Stored before plans were: they count as the plan of the next reading that names one.
        XCTAssertEqual(projection(earlierPlans: [nil, nil]) ?? -1, 90, accuracy: 0.001)
        XCTAssertNil(projection(earlierPlans: ["plus", nil, nil]))
    }

    func testStoredReadingsOfEitherPlanSpellingFeedTheEstimate() {
        func week(_ weeksAgo: Int, plan: String, end: Double, through lastHour: Double = 167.5) -> [CodexUsageHistorySample] {
            makeWeek(weeksAgo: weeksAgo, through: lastHour) { end * $0 / lastHour }.map {
                CodexUsageHistorySample(capturedAt: $0.capturedAt, fiveHour: $0.fiveHour, weekly: $0.weekly, planType: plan)
            }
        }
        let earlier = week(1, plan: "selfservebusinessusagebased", end: 90)
            + week(2, plan: "self_serve_business_usage_based", end: 90)

        let projection = CodexUsageHistoryAnalytics.forecast(
            from: earlier + week(0, plan: "selfservebusinessusagebased", end: 2, through: 10),
            series: .weekly
        ).projectedPercentAtReset

        XCTAssertEqual(projection ?? -1, 90, accuracy: 0.001)
    }

    func testEarlierWeeksDoNotReplaceTheOwnPaceLateInTheWeek() {
        let earlier = makeEarlierWeeks(finals: [70, 70]) { end, hour in end * hour / 168 }
        let current = makeWeek(from: 71.5, through: 72) { 140 * $0 / 168 }

        let forecast = CodexUsageHistoryAnalytics.forecast(from: earlier + current, series: .weekly)

        XCTAssertEqual(forecast.message, "Learning this cycle")
        XCTAssertNil(forecast.projectedPercentAtReset)
    }

    func testUsedUpAllowanceShowsNoPace() {
        for firstHour in [72.0, 70] {
            let forecast = CodexUsageHistoryAnalytics.forecast(
                from: makeWeek(from: firstHour, through: 72) { _ in 100 },
                series: .weekly
            )

            XCTAssertTrue(forecast.isUsedUp)
            XCTAssertEqual(forecast.message, "Used up until reset")
            XCTAssertEqual(forecast.projectedPercentAtReset, 100)
            XCTAssertEqual(forecast.tone, .danger)
            XCTAssertNil(forecast.likelyUpperPercent)

            let shown = PopupPresentation.historyForecast(forecast, availability: .supportedEstimate, now: cycleReset)
            XCTAssertEqual(shown.headline, "Used up until reset")
            XCTAssertNil(shown.detail)
            XCTAssertFalse(shown.showsProjection)
        }
    }

    func testLikelyRangeFollowsAProjectionFarAboveTheAllowance() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval(0.83 * 7 * 24 * 60 * 60)
        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 28, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 29, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 30, weeklyReset: resetAt, now: now),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 176.47, accuracy: 0.01)
        XCTAssertEqual(forecast.likelyLowerPercent ?? -1, 168.47, accuracy: 0.01)
        XCTAssertEqual(forecast.likelyUpperPercent ?? -1, 184.47, accuracy: 0.01)
    }

    func testLearningDetailNamesEverythingThatIsMissing() {
        func detail(from firstHour: Double, through lastHour: Double) -> String? {
            CodexUsageHistoryAnalytics.forecast(
                from: makeWeek(from: firstHour, through: lastHour) { _ in 4 },
                series: .weekly
            ).detail
        }

        XCTAssertEqual(detail(from: 10, through: 10), "Need 2 more samples and 11h more cycle data")
        XCTAssertEqual(detail(from: 71.5, through: 72), "Need 1 more sample")
        XCTAssertEqual(detail(from: 0, through: 1), "Need 20h more cycle data")
    }

    func testWeeklyPaceIgnoresSingleMatchingPatternCycle() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let currentReset = now.addingTimeInterval(5 * 24 * 60 * 60)
        let priorReset = currentReset.addingTimeInterval(-7 * 24 * 60 * 60)

        let samples = [
            makeSample(hoursAgo: 2, fiveHour: 20, weekly: 20, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 21, weeklyReset: currentReset, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 22, weeklyReset: currentReset, now: now),
            makeSample(at: now.addingTimeInterval(-7 * 24 * 60 * 60), fiveHour: 18, weekly: 24, weeklyReset: priorReset),
            makeSample(at: priorReset.addingTimeInterval(-60 * 60), fiveHour: 19, weekly: 94, weeklyReset: priorReset),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.confidence, .stable)
        XCTAssertEqual(forecast.message, "Projected 77% by reset")
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 77, accuracy: 0.001)
    }

    func testPointsCollapseMultipleSamplesFromSameDayIntoDailyPeak() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        let previousDay = calendar.date(byAdding: .day, value: -1, to: day)!

        let sameDayMorning = makeSample(
            at: day.addingTimeInterval(9 * 60 * 60),
            fiveHour: 18,
            weekly: 42,
            weeklyReset: now.addingTimeInterval(4 * 24 * 60 * 60)
        )
        let sameDayEvening = makeSample(
            at: day.addingTimeInterval(17 * 60 * 60),
            fiveHour: 61,
            weekly: 55,
            weeklyReset: now.addingTimeInterval(4 * 24 * 60 * 60)
        )
        let priorDay = makeSample(
            at: previousDay.addingTimeInterval(10 * 60 * 60),
            fiveHour: 20,
            weekly: 35,
            weeklyReset: now.addingTimeInterval(5 * 24 * 60 * 60)
        )

        let points = CodexUsageHistoryAnalytics.points(
            from: [priorDay, sameDayMorning, sameDayEvening],
            series: .fiveHour,
            limit: 30
        )

        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points.last?.usedPercent, 61)
        XCTAssertEqual(points.last?.windowDurationMinutes, 300)
    }

    func testMonthlyHistoryUsesLastThirtyDailyWeeklyPeaks() {
        // Keep the two recent observations on today's local calendar day.
        // A fixed UTC instant can be midnight in another time zone.
        let day = Calendar.autoupdatingCurrent.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let now = day.addingTimeInterval(12 * 60 * 60)
        let samples = [
            makeSample(at: now.addingTimeInterval(-(31 * 24 * 60 * 60)), fiveHour: 20, weekly: 99),
            makeSample(at: now.addingTimeInterval(-(2 * 60 * 60)), fiveHour: 24, weekly: 32),
            makeSample(at: now.addingTimeInterval(-(60 * 60)), fiveHour: 25, weekly: 40),
            makeSample(at: now.addingTimeInterval(-(24 * 60 * 60)), fiveHour: 26, weekly: 70),
        ]

        let history = CodexUsageHistoryAnalytics.monthlyHistory(
            from: samples,
            series: .weekly,
            now: now
        )

        XCTAssertEqual(history?.peakPercent ?? -1, 70, accuracy: 0.001)
        XCTAssertEqual(history?.averageDailyPeakPercent ?? -1, 55, accuracy: 0.001)
        XCTAssertEqual(history?.dayCount, 2)
        XCTAssertEqual(history?.sampleCount, 3)
        XCTAssertEqual(history?.headline, "Peak 70%")
        XCTAssertEqual(history?.detail, "30d avg 55% · 2 days")
    }

    func testRecentPeaksUse24HourAnd7DayWindows() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [
            makeSample(hoursAgo: 30, fiveHour: 95, weekly: 40, now: now),
            makeSample(hoursAgo: 12, fiveHour: 88, weekly: 62, now: now),
            makeSample(hoursAgo: 2, fiveHour: 91, weekly: 75, now: now),
            makeSample(hoursAgo: 1, fiveHour: 50, weekly: 89, now: now),
            makeSample(hoursAgo: 8 * 24, fiveHour: 30, weekly: 99, now: now),
        ]

        let insights = CodexUsageHistoryAnalytics.insights(
            snapshot: makeSnapshot(now: now),
            samples: samples,
            now: now
        )

        XCTAssertEqual(insights?.recentPeaks.message, "5H 91% · W 89%")
        XCTAssertEqual(insights?.recentPeaks.detail, "Last 24h / 7d")
    }

    func testRecentPeaksFallBackWhenHistoryIsThin() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [
            CodexUsageHistorySample(
                capturedAt: now,
                fiveHour: nil,
                weekly: CodexUsageHistoryWindow(
                    usedPercent: 42,
                    windowDurationMinutes: 10_080,
                    resetsAt: now.addingTimeInterval(24 * 60 * 60)
                )
            )
        ]

        let insights = CodexUsageHistoryAnalytics.insights(
            snapshot: makeSnapshot(now: now),
            samples: samples,
            now: now
        )

        XCTAssertEqual(insights?.recentPeaks.message, "Building history")
    }

    func testPreviewHistoryKeepsTheThirtyReferenceDaysInOrder() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = CodexPreviewData.history(now: now)
        XCTAssertEqual(samples.count, 30)
        for (index, sample) in samples.enumerated() {
            let date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: index - 29, to: now))
            XCTAssertEqual(sample.capturedAt, date)
        }
        XCTAssertEqual(samples.first?.weekly?.usedPercent, 56)
        XCTAssertEqual(samples.first?.fiveHour?.usedPercent, 18)
        XCTAssertEqual(samples.last?.weekly?.usedPercent, 5)
        XCTAssertEqual(samples.last?.fiveHour?.usedPercent, 8)
    }

    func testPreviewDataProducesInsights() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let insights = CodexUsageHistoryAnalytics.insights(
            snapshot: CodexPreviewData.snapshot(now: now),
            samples: CodexPreviewData.history(now: now),
            now: now
        )

        XCTAssertNotNil(insights)
        XCTAssertFalse(insights?.weeklyPace.message.isEmpty ?? true)
        XCTAssertFalse(insights?.fiveHourPressure.message.isEmpty ?? true)
        XCTAssertFalse(insights?.recentPeaks.message.isEmpty ?? true)
    }

    func testPreviewDataMatchesReferenceQuotaCards() throws {
        let snapshot = CodexPreviewData.snapshot(now: Date(timeIntervalSince1970: 1_800_000_000))
        let codex = try XCTUnwrap(snapshot.codexLimit)
        XCTAssertEqual(codex.fiveHourWindow?.percentText(.left), "92%")
        XCTAssertEqual(codex.weeklyWindow?.percentText(.left), "95%")
    }

    func testTheNewestPreviewSampleIsTheReadingOnTheDashboard() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let limit = try XCTUnwrap(CodexPreviewData.snapshot(now: now).codexLimit)
        let history = CodexPreviewData.history(now: now)
        let newest = try XCTUnwrap(history.last)

        XCTAssertEqual(history.count, 30)
        XCTAssertEqual(newest.capturedAt, now)
        XCTAssertEqual(newest.fiveHour, try CodexUsageHistoryWindow(from: XCTUnwrap(limit.fiveHourWindow)))
        XCTAssertEqual(newest.weekly, try CodexUsageHistoryWindow(from: XCTUnwrap(limit.weeklyWindow)))
        XCTAssertEqual(newest.codexCreditsBalance, limit.credits?.balance)

        // The earlier days keep their own figures.
        let dayBefore = history[28]
        XCTAssertEqual(dayBefore.fiveHour?.usedPercent, 29)
        XCTAssertEqual(dayBefore.weekly?.usedPercent, 70)
        XCTAssertEqual(dayBefore.codexCreditsBalance, "14.20")
        XCTAssertEqual(history[0].weekly?.usedPercent, 56)
        XCTAssertEqual(history[0].codexCreditsBalance, "24.00")
    }

    func testPreviewLocalUsageMatchesReferenceEmptyState() {
        let summary = CodexPreviewData.localUsageSummary(now: Date(timeIntervalSince1970: 1_800_000_000))
        let sessionsPath = CodexLocalUsageDirectoryReader.defaultSessionsURL().path

        XCTAssertEqual(summary.sessions.count, 0)
        XCTAssertEqual(summary.projects.count, 0)
        XCTAssertEqual(summary.total.totalTokens, 0)
        XCTAssertEqual(summary.total.cachedInputTokens, 0)
        XCTAssertEqual(summary.total.outputTokens, 0)
        XCTAssertEqual(summary.configReport.issues.first?.title, "No local sessions")
        XCTAssertEqual(summary.dataPath, sessionsPath)
        XCTAssertEqual(
            summary.configReport.issues.first?.detail,
            "No Codex JSONL session data found at \(sessionsPath)."
        )
    }

    func testUsageHistoryStoreSkipsDuplicateSamplesAndUsesInjectedFileURL() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }

        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(now: now)

        let first = await store.append(snapshot: snapshot, now: now)
        let second = await store.append(snapshot: snapshot, now: now.addingTimeInterval(30))
        let loaded = await store.loadAll(now: now.addingTimeInterval(30))

        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertTrue(fileManager.fileExists(atPath: fileURL.path))
    }

    func testUsageHistoryStoreUsesOwnerOnlyFileAndDirectoryPermissions() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = root.appendingPathComponent("Codexex", isDirectory: true)
        let fileURL = directory.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        let store = CodexUsageHistoryStore(
            fileURL: fileURL,
            secureParentDirectory: true
        )
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        _ = await store.append(snapshot: makeSnapshot(now: now), now: now)
        let persistenceFailure = await store.persistenceFailure()

        XCTAssertEqual(try permissions(at: directory), 0o700)
        XCTAssertEqual(try permissions(at: fileURL), 0o600)
        XCTAssertEqual(try permissions(at: directory.appendingPathComponent(".usage-history.json.lock")), 0o600)
        XCTAssertNil(persistenceFailure)
    }

    func testUsageHistoryStoreRecordsPersistenceFailure() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let blockedParent = root.appendingPathComponent("not-a-directory")
        try Data("blocked".utf8).write(to: blockedParent)
        let store = CodexUsageHistoryStore(
            fileURL: blockedParent.appendingPathComponent("usage-history.json"),
            secureParentDirectory: true
        )
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let samples = await store.append(snapshot: makeSnapshot(now: now), now: now)
        let persistenceFailure = await store.persistenceFailure()

        XCTAssertEqual(samples.count, 1)
        XCTAssertFalse((persistenceFailure ?? "").isEmpty)
    }

    func testUsageHistoryStoreAppendsWhenCreditsBalanceChanges() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fiveHourReset = now.addingTimeInterval(2 * 60 * 60)
        let weeklyReset = now.addingTimeInterval(4 * 24 * 60 * 60)
        // Every step is 120 seconds after the one before and differs from it only in what its line names.
        let steps: [(credits: String, fiveHourReset: Date, weeklyReset: Date, count: Int, reason: String)] = [
            ("12.50", fiveHourReset, weeklyReset, 1, "the first reading"),
            ("12.50", fiveHourReset, weeklyReset, 1, "nothing changed"),
            ("11.90", fiveHourReset, weeklyReset, 2, "credits changed"),
            ("11.90", fiveHourReset, weeklyReset, 2, "credits stayed at the new balance"),
            ("11.90", fiveHourReset.addingTimeInterval(600), weeklyReset, 3, "the 5-hour reset changed"),
            ("11.90", fiveHourReset.addingTimeInterval(600), weeklyReset.addingTimeInterval(600), 4, "the weekly reset changed")
        ]

        for reopensBeforeEachStep in [false, true] {
            try? fileManager.removeItem(at: root)
            var store = CodexUsageHistoryStore(fileURL: fileURL)
            for (index, step) in steps.enumerated() {
                if reopensBeforeEachStep { store = CodexUsageHistoryStore(fileURL: fileURL) }
                let date = now.addingTimeInterval(Double(index) * 120)
                let samples = await store.append(
                    snapshot: makeSnapshot(
                        now: date, fiveHourReset: step.fiveHourReset, weeklyReset: step.weeklyReset,
                        creditsBalance: step.credits),
                    now: date
                )
                XCTAssertEqual(samples.count, step.count, "\(step.reason), reopened: \(reopensBeforeEachStep)")
                XCTAssertEqual(samples.last?.codexCreditsBalance, step.credits, step.reason)
            }
            let reloaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: now.addingTimeInterval(600))
            XCTAssertEqual(reloaded.map(\.codexCreditsBalance), ["12.50", "11.90", "11.90", "11.90"])
        }
    }

    func testHistoryRepositoryReturnsSavedSamplesAndInsights() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }

        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let repository = CodexHistoryRepository(store: store)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(now: now)

        let appended = await repository.append(snapshot: snapshot, now: now)
        let loaded = await repository.load(snapshot: snapshot, now: now)

        XCTAssertEqual(appended.samples.count, 1)
        XCTAssertEqual(loaded.samples.count, 1)
        XCTAssertEqual(
            loaded.insights,
            CodexUsageHistoryAnalytics.insights(snapshot: snapshot, samples: loaded.samples, now: now)
        )
        XCTAssertEqual(loaded.insights?.fiveHourPressure.message, "42% used")
    }

    func testUsageHistoryStoreIgnoresClockFutureSamples() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let futureSample = makeSample(
            at: now.addingTimeInterval(60 * 60),
            fiveHour: 64,
            weekly: 64,
            weeklyReset: now.addingTimeInterval(2 * 24 * 60 * 60)
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode([futureSample])
        try data.write(to: fileURL)

        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let loaded = await store.loadAll(now: now)

        XCTAssertTrue(loaded.isEmpty)
    }

    func testUsageHistoryStoreKeepsAtMostNinetyDays() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = [
            makeSample(hoursAgo: 91 * 24, fiveHour: 64, weekly: 64, now: now),
            makeSample(hoursAgo: 89 * 24, fiveHour: 42, weekly: 42, now: now)
        ]
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(samples).write(to: fileURL)

        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let loaded = await store.loadAll(now: now)

        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.weekly?.usedPercent, 42)
    }

    func testHistoryCompactionPreservesIndependentFiveHourAndWeeklyPeaks() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let weekAgo = now.addingTimeInterval(-7 * 24 * 60 * 60)
        let oldBucket = Date(
            timeIntervalSince1970: floor(now.addingTimeInterval(-8 * 24 * 60 * 60).timeIntervalSince1970 / 1_800) * 1_800)
        // Both accounts have readings in the same half hour, and each peak lies between lower readings.
        let accountA = [
            compactionSample(at: oldBucket.addingTimeInterval(60), fiveHour: 5, weekly: 6, scope: "synthetic-a"),
            compactionSample(at: oldBucket.addingTimeInterval(300), fiveHour: 85, weekly: 10, scope: "synthetic-a"),
            compactionSample(at: oldBucket.addingTimeInterval(600), fiveHour: 20, weekly: 21, scope: "synthetic-a"),
            compactionSample(at: oldBucket.addingTimeInterval(900), fiveHour: 15, weekly: 80, scope: "synthetic-a"),
            compactionSample(at: oldBucket.addingTimeInterval(1_500), fiveHour: 7, weekly: 8, scope: "synthetic-a"),
            // The last second that is compacted, and the first readings that keep every detail.
            compactionSample(at: weekAgo.addingTimeInterval(-600), fiveHour: 40, weekly: 41, scope: "synthetic-a"),
            compactionSample(at: weekAgo.addingTimeInterval(-1), fiveHour: 3, weekly: 4, scope: "synthetic-a"),
            compactionSample(at: weekAgo, fiveHour: 50, weekly: 51, scope: "synthetic-a"),
            compactionSample(at: weekAgo.addingTimeInterval(60), fiveHour: 1, weekly: 2, scope: "synthetic-a")
        ]
        let accountB = [
            compactionSample(at: oldBucket.addingTimeInterval(120), fiveHour: 11, weekly: 12, scope: "synthetic-b"),
            compactionSample(at: oldBucket.addingTimeInterval(420), fiveHour: 13, weekly: 90, scope: "synthetic-b"),
            compactionSample(at: oldBucket.addingTimeInterval(1_200), fiveHour: 95, weekly: 14, scope: "synthetic-b"),
            compactionSample(at: oldBucket.addingTimeInterval(1_620), fiveHour: 16, weekly: 17, scope: "synthetic-b"),
            compactionSample(at: now, fiveHour: 18, weekly: 19, scope: "synthetic-b")
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode((accountA + accountB).sorted { $0.capturedAt < $1.capturedAt }).write(to: fileURL)

        let loaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: now)

        // Whole readings are compared, so each keeps its own ID, time and values.
        XCTAssertEqual(
            loaded.filter { $0.accountScope == "synthetic-a" },
            [accountA[1], accountA[3], accountA[5], accountA[7], accountA[8]])
        XCTAssertEqual(
            loaded.filter { $0.accountScope == "synthetic-b" }, [accountB[1], accountB[2], accountB[4]])
        XCTAssertEqual(loaded.map(\.capturedAt), loaded.map(\.capturedAt).sorted())
    }

    func testHistoryCompactionRepairsDuplicateIDsWithoutDroppingDivergentPeaks() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let bucket = floor(now.addingTimeInterval(-8 * 24 * 60 * 60).timeIntervalSince1970 / 1_800) * 1_800
        let duplicateID = UUID()
        let bucketStart = Date(timeIntervalSince1970: bucket)
        let samples = [
            compactionSample(at: bucketStart.addingTimeInterval(30), fiveHour: 5, weekly: 6),
            compactionSample(id: duplicateID, at: bucketStart.addingTimeInterval(60), fiveHour: 95, weekly: 10),
            compactionSample(at: bucketStart.addingTimeInterval(90), fiveHour: 20, weekly: 21),
            compactionSample(id: duplicateID, at: bucketStart.addingTimeInterval(120), fiveHour: 15, weekly: 90),
            compactionSample(at: bucketStart.addingTimeInterval(150), fiveHour: 7, weekly: 8),
            compactionSample(at: now, fiveHour: 30, weekly: 31)
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(samples).write(to: fileURL)

        let loaded = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: now)

        XCTAssertEqual(Set(loaded.map(\.id)).count, 3)
        XCTAssertEqual(loaded.map(\.capturedAt), [1, 3, 5].map { samples[$0].capturedAt })
        XCTAssertEqual(loaded.map { $0.fiveHour?.usedPercent }, [95, 15, 30])
        XCTAssertEqual(loaded.map { $0.weekly?.usedPercent }, [10, 90, 31])
    }

    func testWeeklyForecastIgnoresSamplesMissingWeeklyWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval(5 * 24 * 60 * 60)
        let fiveHourOnlySample = CodexUsageHistorySample(
            capturedAt: now.addingTimeInterval(-2 * 60 * 60),
            fiveHour: CodexUsageHistoryWindow(
                usedPercent: 35,
                windowDurationMinutes: 300,
                resetsAt: now.addingTimeInterval(90 * 60)
            ),
            weekly: nil,
            codexCreditsBalance: nil
        )
        let samples = [
            makeSample(hoursAgo: 3, fiveHour: 20, weekly: 12, weeklyReset: resetAt, now: now),
            fiveHourOnlySample,
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 18, weeklyReset: resetAt, now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 24, weeklyReset: resetAt, now: now),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.sampleCount, 3)
        XCTAssertEqual(forecast.currentPercent, 24)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 84, accuracy: 0.001)
        XCTAssertEqual(forecast.message, "Projected 84% by reset")
    }

    func testWeeklyForecastKeepsCurrentCycleSamplesWhenResetTimeSkewsSlightly() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = now.addingTimeInterval(5 * 24 * 60 * 60)
        let samples = [
            makeSample(hoursAgo: 3, fiveHour: 20, weekly: 12, weeklyReset: resetAt.addingTimeInterval(-30), now: now),
            makeSample(hoursAgo: 1, fiveHour: 21, weekly: 18, weeklyReset: resetAt.addingTimeInterval(20), now: now),
            makeSample(hoursAgo: 0, fiveHour: 22, weekly: 24, weeklyReset: resetAt, now: now),
        ]

        let forecast = CodexUsageHistoryAnalytics.forecast(from: samples, series: .weekly)

        XCTAssertEqual(forecast.sampleCount, 3)
        XCTAssertEqual(forecast.projectedPercentAtReset ?? -1, 84, accuracy: 0.001)
        XCTAssertEqual(forecast.message, "Projected 84% by reset")
    }

    func testInsightsHandleCreditsOnlyCodexLimitAsEmptyQuotaState() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = makeSnapshot(
            now: now,
            limits: [
                CodexLimit(
                    id: "codex-credits",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: nil,
                    secondary: nil,
                    credits: CodexCredits(hasCredits: true, unlimited: false, balance: "12.50")
                )
            ]
        )

        let insights = CodexUsageHistoryAnalytics.insights(
            snapshot: snapshot,
            samples: [],
            now: now
        )

        XCTAssertNotNil(insights)
        XCTAssertEqual(insights?.weeklyPace.message, "Need reset data")
        XCTAssertEqual(insights?.fiveHourPressure.message, "Building history")
        XCTAssertEqual(insights?.recentPeaks.message, "Building history")
    }

    private func makeSnapshot(
        now: Date,
        fiveHourUsed: Double = 42,
        fiveHourReset: Date? = nil,
        weeklyUsed: Double = 28,
        weeklyReset: Date? = nil,
        limits: [CodexLimit]? = nil,
        includeFiveHourReset: Bool = true,
        creditsBalance: String? = nil
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: now,
            executablePath: "/Applications/Codexex.app",
            account: CodexAccount(
                authType: "chatGPT",
                email: "user@example.com",
                planType: "PRO"
            ),
            limits: limits ?? [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: CodexQuotaWindow(
                        usedPercent: fiveHourUsed,
                        windowDurationMinutes: 300,
                        resetsAt: includeFiveHourReset
                            ? (fiveHourReset ?? now.addingTimeInterval(2 * 60 * 60))
                            : nil
                    ),
                    secondary: CodexQuotaWindow(
                        usedPercent: weeklyUsed,
                        windowDurationMinutes: 10_080,
                        resetsAt: weeklyReset ?? now.addingTimeInterval(4 * 24 * 60 * 60)
                    ),
                    credits: creditsBalance.map {
                        CodexCredits(hasCredits: true, unlimited: false, balance: $0)
                    }
                )
            ]
        )
    }

    private func compactionSample(
        id: UUID = UUID(),
        at date: Date,
        fiveHour: Double,
        weekly: Double,
        scope: String? = nil
    ) -> CodexUsageHistorySample {
        CodexUsageHistorySample(
            id: id,
            capturedAt: date,
            fiveHour: CodexUsageHistoryWindow(usedPercent: fiveHour, windowDurationMinutes: 300, resetsAt: nil),
            weekly: CodexUsageHistoryWindow(usedPercent: weekly, windowDurationMinutes: 10_080, resetsAt: nil),
            accountScope: scope
        )
    }

    private func makeSample(
        hoursAgo: Double,
        fiveHour: Double,
        weekly: Double,
        weeklyReset: Date? = nil,
        now: Date
    ) -> CodexUsageHistorySample {
        makeSample(
            at: now.addingTimeInterval(-(hoursAgo * 60 * 60)),
            fiveHour: fiveHour,
            weekly: weekly,
            weeklyReset: weeklyReset
        )
    }

    private func makeSample(
        at date: Date,
        fiveHour: Double,
        weekly: Double,
        weeklyReset: Date? = nil
    ) -> CodexUsageHistorySample {
        CodexUsageHistorySample(
            capturedAt: date,
            fiveHour: CodexUsageHistoryWindow(
                usedPercent: fiveHour,
                windowDurationMinutes: 300,
                resetsAt: date.addingTimeInterval(90 * 60)
            ),
            weekly: CodexUsageHistoryWindow(
                usedPercent: weekly,
                windowDurationMinutes: 10_080,
                resetsAt: weeklyReset ?? date.addingTimeInterval(4 * 24 * 60 * 60)
            ),
            codexCreditsBalance: nil
        )
    }

    /// Reset of the synthetic current week; hours are counted from its start, 168 hours earlier.
    private let cycleReset = Date(timeIntervalSince1970: 1_800_000_000)

    /// One synthetic week with a reading every half hour.
    private func makeWeek(
        weeksAgo: Int = 0,
        from firstHour: Double = 0,
        through lastHour: Double,
        used: (Double) -> Double
    ) -> [CodexUsageHistorySample] {
        let resetAt = cycleReset.addingTimeInterval(-Double(weeksAgo) * 168 * 3_600)
        return stride(from: firstHour, through: lastHour, by: 0.5).map { hour in
            makeSample(
                at: resetAt.addingTimeInterval((hour - 168) * 3_600),
                fiveHour: 10,
                weekly: used(hour),
                weeklyReset: resetAt
            )
        }
    }

    private func makeEarlierWeeks(
        finals: [Double],
        through lastHour: Double = 167.5,
        used: (_ end: Double, _ hour: Double) -> Double
    ) -> [CodexUsageHistorySample] {
        finals.enumerated().flatMap { offset, end in
            makeWeek(weeksAgo: offset + 1, through: lastHour) { used(end, $0) }
        }
    }

    /// Even use from 9:00 to 18:00 on the first five days of the week and nothing in between.
    private func workingDayUse(total: Double, hour: Double) -> Double {
        let day = (hour / 24).rounded(.down)
        guard day < 5 else { return total }
        let shareOfDay = min(max((hour - day * 24 - 9) / 9, 0), 1)
        return total / 5 * (day + shareOfDay)
    }

    private func makeWeeklyCycleSamples(
        resetAt: Date,
        finalPercent: Double
    ) -> [CodexUsageHistorySample] {
        let cycleDuration = 7 * 24 * 60 * 60
        let cycleStart = resetAt.addingTimeInterval(-Double(cycleDuration))

        return (1...8).map { index in
            let elapsed = Double(index) / 9
            let date = cycleStart.addingTimeInterval(elapsed * Double(cycleDuration))
            let weekly = min(finalPercent, finalPercent * pow(elapsed, 0.72))
            return makeSample(
                at: date,
                fiveHour: 18 + Double(index),
                weekly: weekly,
                weeklyReset: resetAt
            )
        }
    }

    private func permissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
    }
}
