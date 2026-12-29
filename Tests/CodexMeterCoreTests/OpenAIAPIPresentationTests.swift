import Foundation
import Testing
@testable import CodexMeterCore

struct OpenAIAPIPresentationTests {
    private let locale = Locale(identifier: "en_US")

    private func report(usage: OpenAIAPIUsage = OpenAIAPIUsage()) -> OpenAIAPIReport {
        // Synthetic instant: 2026-03-10 05:30 UTC.
        let end = Date(timeIntervalSince1970: 1_773_120_600)
        let usageStart = end.addingTimeInterval(-86_400)
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        return OpenAIAPIReport(fetchedAt: end, usageStart: usageStart, costStart: utc.startOfDay(for: usageStart), end: end, usage: usage, costsByCurrency: [:])
    }

    private func status(hasKey: Bool = true, kind: OpenAIAPIKeyKind = .regular, validated: Bool = true, refreshing: Bool = false,
                        report: Bool = false, balance: Bool = false, enabled: Bool = false, error: Bool = false) -> OpenAIConnectionStatus {
        OpenAIConnectionStatus(.init(hasKey: hasKey, kind: kind, isValidated: validated, isRefreshing: refreshing, hasReport: report, hasBalance: balance,
                                     balanceMonitoringEnabled: enabled, hasError: error, lastSuccessfulCheck: Date(timeIntervalSince1970: 1)))
    }

    // MARK: state model
    @Test func standardAccessSucceedsWithoutBalanceAndBalanceOffIsNotAFailure() {
        let s = status()
        #expect(s.phase == .connected)
        #expect(s.headline == OpenAIConnectionStatus.Capability.standardAccess.label)
        #expect(s.capabilities == [.standardAccess, .balanceOff])
        #expect(!s.capabilities.contains(.balanceUnavailable))
    }
    @Test func enabledButMissingBalanceIsUnavailableNotOff() {
        #expect(status(enabled: true).capabilities == [.standardAccess, .balanceUnavailable])
        #expect(status(enabled: true).headline == OpenAIConnectionStatus.Capability.standardAccess.label)
    }
    @Test func adminLeadsWithReportingAndLabelsAreDistinct() {
        let s = status(kind: .admin, report: true)
        #expect(s.headline == "Admin usage and costs")
        let labels = [OpenAIConnectionStatus.Capability.standardAccess, .adminReporting, .balance, .balanceOff, .balanceUnavailable].map(\.label)
        #expect(Set(labels).count == labels.count)
    }
    @Test func phasesAreDistinct() {
        #expect(status(hasKey: false).phase == .notConnected)
        #expect(status(validated: false).phase == .saved)
        #expect(status(refreshing: true).phase == .checking)
        #expect(status().phase == .connected)
        let retained = status(kind: .admin, validated: false, report: true, error: true)
        #expect(retained.phase == .retained)
        #expect(retained.retainedCheckedAt == Date(timeIntervalSince1970: 1))
        #expect(status(validated: false, error: true).phase == .saved)
    }
    @Test func replacementNamesChangedCapabilities() {
        #expect(OpenAIReplacementImpact.describe(current: nil, new: .admin) == nil)
        let text = OpenAIReplacementImpact.describe(current: .admin, new: .regular)
        #expect(text?.contains("organization usage and cost reports") == true)
        #expect(text?.contains("no usage or cost reports") == true)
        #expect(OpenAIReplacementImpact.retainedNotice(current: .admin).contains("Organization Admin key"))
    }
    @Test func billingOutcomesAreDistinct() {
        let all: [OpenAIBillingSignInOutcome] = [.waitingForSignIn, .cancelled, .validating, .succeeded, .failed("x")]
        #expect(Set(all.map(\.title)).count == all.count)
        #expect(OpenAIBillingSignInOutcome.validating.isFinished == false)
        #expect(OpenAIBillingSignInOutcome.failed("x").detail == "x")
    }

    // MARK: intervals
    @Test func intervalsShowTimesAndDifferAcrossTimeZoneChange() {
        let r = report()
        let tokyo = OpenAIReportIntervals(report: r, timeZone: TimeZone(identifier: "Asia/Tokyo")!, locale: locale)
        let newYork = OpenAIReportIntervals(report: r, timeZone: TimeZone(identifier: "America/New_York")!, locale: locale)
        #expect(tokyo.usage.contains("UTC+9"))
        #expect(newYork.usage.contains("UTC-4") || newYork.usage.contains("UTC-5"))
        #expect(tokyo.usage != newYork.usage)
        #expect(tokyo.costs == newYork.costs)          // cost buckets are always UTC days
        #expect(tokyo.costs.contains("(UTC)"))
        #expect(tokyo.windowsDiffer)
    }
    @Test func usageAndCostWindowsSharingDatesStayDistinguishable() {
        let r = report()
        let i = OpenAIReportIntervals(report: r, timeZone: TimeZone(secondsFromGMT: 0)!, locale: locale)
        // Both start on 9 March in UTC but at 05:30 vs 00:00.
        #expect(i.usage.contains("5:30"))
        #expect(i.costs.contains("12:00"))
        #expect(i.usage != i.costs)
    }
    @Test func zoneLabelFollowsDaylightSavingOffset() {
        let ny = TimeZone(identifier: "America/New_York")!
        let winter = Date(timeIntervalSince1970: 1_768_000_000), summer = Date(timeIntervalSince1970: 1_784_000_000)
        #expect(OpenAIReportIntervals.zoneLabel(ny, at: winter) == "UTC-5")
        #expect(OpenAIReportIntervals.zoneLabel(ny, at: summer) == "UTC-4")
        #expect(OpenAIReportIntervals.zoneLabel(TimeZone(identifier: "Asia/Kolkata")!, at: winter) == "UTC+5:30")
    }

    @Test func aClockChangeWithinTheUsageWindowLabelsBothEnds() {
        let hours: TimeInterval = 3_600
        func usage(endingAt end: Double, in zone: String) -> String {
            let end = Date(timeIntervalSince1970: end)
            let start = end.addingTimeInterval(-24 * hours)
            let report = OpenAIAPIReport(
                fetchedAt: end, usageStart: start, costStart: start, end: end, usage: OpenAIAPIUsage(), costsByCurrency: [:])
            return OpenAIReportIntervals(report: report, timeZone: TimeZone(identifier: zone)!, locale: locale).usage
                .replacingOccurrences(of: "\u{202F}", with: " ")
        }
        // Noon UTC on 8 March, 1 November and 10 March 2026.
        let spring = 1_772_971_200.0, autumn = 1_793_534_400.0, ordinary = 1_773_144_000.0
        // Only the date style belongs to the system; the times and the labels are fixed here.
        for (end, zone, startText, endText) in [
            (spring, "America/New_York", "7:00 AM (UTC-5) – ", "8:00 AM (UTC-4), rolling 24 hours"),
            (autumn, "America/New_York", "8:00 AM (UTC-4) – ", "7:00 AM (UTC-5), rolling 24 hours"),
            // Without a change there is one label, as before.
            (ordinary, "America/New_York", "8:00 AM – ", "8:00 AM (UTC-4), rolling 24 hours"),
            (spring, "Asia/Kolkata", "5:30 PM – ", "5:30 PM (UTC+5:30), rolling 24 hours"),
        ] {
            let text = usage(endingAt: end, in: zone)
            #expect(text.contains(startText), "\(text)")
            #expect(text.hasSuffix(endText), "\(text)")
        }
    }

    // MARK: cached counters
    @Test func missingPartialAndZeroCachedInputAreDistinct() {
        var missing = OpenAIAPIUsage(); missing.resultCount = 3
        var partial = missing; partial.cachedInputResultCount = 1; partial.cachedInputTokens = 1_200
        var zero = missing; zero.cachedInputResultCount = 3
        let empty = OpenAIAPIUsage()
        #expect(missing.cachedInputCoverage == .notReported)
        #expect(partial.cachedInputCoverage == .partial(reported: 1, of: 3))
        #expect(zero.cachedInputCoverage == .complete)
        #expect(empty.cachedInputCoverage == .noUsage)
        let texts = [missing, partial, zero, empty].map { OpenAIAPIFormatting.cachedInputText($0, locale: locale) }
        #expect(Set(texts).count == 4)
        #expect(texts[0] == "Not reported")
        #expect(texts[1].contains("At least 1,200") && texts[1].contains("1 of 3"))
        #expect(texts[2] == "0")
    }
    @Test func clientPreservesMissingCachedCounter() async throws {
        @Sendable func response(_ request: URLRequest, _ json: String) -> (Data, HTTPURLResponse) {
            (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let client = OpenAIAPIClient { request in
            if request.url?.path == "/v1/organization/usage/completions" {
                return response(request, #"{"data":[{"results":[{"input_tokens":10,"output_tokens":2,"num_model_requests":1,"model":"m"},{"input_tokens":5,"output_tokens":1,"num_model_requests":1,"model":"m","input_cached_tokens":0}]}],"has_more":false}"#)
            }
            return response(request, #"{"data":[],"has_more":false}"#)
        }
        let report = try await client.report(key: "sk-test-fixture", now: Date(timeIntervalSince1970: 1_773_120_600))
        #expect(report.usage.cachedInputCoverage == .partial(reported: 1, of: 2))
        #expect(report.usage.cachedInputTokens == 0)
    }

    // MARK: number formatting
    @Test func countsAndCurrencyAreGroupedWithClearUnits() {
        #expect(OpenAIAPIFormatting.count(12_345_678, locale: locale) == "12,345,678")
        #expect(OpenAIAPIFormatting.count(12_345_678, locale: Locale(identifier: "de_DE")) == "12.345.678")
        let usd = OpenAIAPIFormatting.currency(Decimal(string: "1234567.5")!, code: "usd", locale: locale)
        #expect(usd.contains("USD") && usd.contains("1,234,567.50"))
        #expect(OpenAIAPIFormatting.currency(0, code: "EUR", locale: locale).contains("EUR"))
    }
    @Test func amountBelowOneCentIsNotShownAsZero() {
        #expect(OpenAIAPIFormatting.currency(Decimal(string: "0.0042")!, code: "usd", locale: locale)
            == "Less than " + OpenAIAPIFormatting.currency(Decimal(string: "0.01")!, code: "usd", locale: locale))
        #expect(!OpenAIAPIFormatting.currency(0, code: "usd", locale: locale).contains("Less than"))
    }
    @Test func neverGrantedCreditsAreNamedAndUsedUpCreditsStayZero() {
        let never = OpenAICreditBalance(remainingUSD: 0, fetchedAt: .now, grantedUSD: 0)
        #expect(OpenAIAPIFormatting.balance(never, locale: locale) == "No prepaid credits")
        for granted in [nil, 10] as [Decimal?] {
            let usedUp = OpenAICreditBalance(remainingUSD: 0, fetchedAt: .now, grantedUSD: granted)
            #expect(OpenAIAPIFormatting.balance(usedUp, locale: locale) == OpenAIAPIFormatting.currency(0, code: "USD", locale: locale))
        }
    }
    @Test func creditsAreGroupedAndSigned() {
        let large = CodexCredits(hasCredits: true, unlimited: false, balance: "1234567.891")
        #expect(large.displayText(locale: locale) == "1,234,567.89")
        let negative = CodexCredits(hasCredits: true, unlimited: false, balance: "-12500.5")
        #expect(negative.displayText(locale: locale) == "-12,500.50")
        #expect(negative.isNegativeBalance)
    }
}
