import XCTest
import CodexMeterCore
@testable import CodexMeterApp

/// The stored history where compaction starts and where it is read back from disk.
final class CodexUsageHistoryBoundaryTests: XCTestCase {
    /// The start of a half-hour bucket.
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var folder: URL!
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexHistoryBoundary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testCompactionKeepsTheNewestReadingOfEachAccountAfterAReset() async throws {
        let fileURL = folder.appendingPathComponent("usage-history.json")
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        // Both windows of both accounts reset ten minutes into the bucket.
        let reset = start.addingTimeInterval(600)
        let accounts: [(email: String, before: Double, after: Double)] = [
            ("a@example.test", 92, 5), ("b@example.test", 70, 0)
        ]
        var original: [CodexUsageHistorySample] = []
        let earlier = accounts.map {
            snapshot(email: $0.email, at: start.addingTimeInterval(300), used: $0.before, fiveHourReset: reset, weeklyReset: reset)
        }
        let later = accounts.map {
            snapshot(
                email: $0.email, at: start.addingTimeInterval(1_200), used: $0.after,
                fiveHourReset: reset.addingTimeInterval(5 * 3_600), weeklyReset: reset.addingTimeInterval(7 * 86_400)
            )
        }
        for reading in earlier + later {
            original += await store.append(snapshot: reading, now: reading.capturedAt).suffix(1)
        }

        // Eight days without a check: every reading is old enough to be compacted.
        let now = start.addingTimeInterval(8 * 86_400)
        for (account, reading) in zip(accounts, later) {
            let scope = try XCTUnwrap(reading.accountScope)
            _ = await store.load(now: now, scope: scope)
            let compacted = await CodexUsageHistoryStore(fileURL: fileURL).load(now: now, scope: scope)
            let control = original.filter { $0.accountScope == scope.rawValue }
            for mode in [CodexHistoryViewMode.dailyPeaks, .monthly] {
                let chart = chart(of: compacted, mode: mode, now: now)
                let expected = self.chart(of: control, mode: mode, now: now)
                XCTAssertEqual(chart.latestWeekly, expected.latestWeekly, "label, \(mode)")
                XCTAssertEqual(chart.latestFiveHour, expected.latestFiveHour, "label, \(mode)")
                XCTAssertEqual(chart.latestWeekly?.usedPercent, account.after)
                XCTAssertEqual(chart.latestWeekly?.date, start.addingTimeInterval(1_200))
                XCTAssertEqual(chart.weeklyPoints, expected.weeklyPoints, "graph, \(mode)")
                XCTAssertEqual(chart.fiveHourPoints, expected.fiveHourPoints, "graph, \(mode)")
                XCTAssertEqual(chart.weeklyPeak, account.before)
            }
        }
    }

    func testCompactionKeepsTheNewestReadingOfEachWindow() async throws {
        let store = CodexUsageHistoryStore(fileURL: folder.appendingPathComponent("usage-history.json"))
        let reset = start.addingTimeInterval(7 * 86_400)
        let readings = [
            snapshot(at: start, used: 60, fiveHourReset: reset, weeklyReset: reset),
            snapshot(at: start.addingTimeInterval(300), used: 40, fiveHourReset: reset, weeklyReset: reset),
            // The provider named no 5-hour window in the last two readings.
            snapshot(at: start.addingTimeInterval(600), used: 30, fiveHourReset: nil, weeklyReset: reset),
            snapshot(at: start.addingTimeInterval(900), used: 20, fiveHourReset: nil, weeklyReset: reset)
        ]
        for reading in readings { _ = await store.append(snapshot: reading, now: reading.capturedAt) }

        let now = start.addingTimeInterval(8 * 86_400)
        let compacted = await store.load(now: now, scope: readings[0].accountScope)

        XCTAssertEqual(compacted.map { $0.weekly?.usedPercent }, [60, 40, 20])
        let chart = chart(of: compacted, mode: .dailyPeaks, now: now)
        XCTAssertEqual(chart.latestFiveHour?.usedPercent, 40)
        XCTAssertEqual(chart.latestWeekly?.usedPercent, 20)
        XCTAssertEqual(chart.fiveHourPeak, 60)

        // Once a newer reading is the latest one, the bucket holds its peak only.
        let newer = snapshot(at: now, used: 10, fiveHourReset: now, weeklyReset: now)
        let later = await store.append(snapshot: newer, now: now)
        XCTAssertEqual(later.map { $0.weekly?.usedPercent }, [60, 10])
    }

    func testCompactionKeepsTheNewestReadingOnceWhenReadingsShareAnID() async throws {
        let fileURL = folder.appendingPathComponent("usage-history.json")
        let id = UUID()
        // One peak each, then the newest reading, all with one ID.
        let samples = [(0.0, 95.0, 10.0), (60, 20, 90), (120, 30, 15)].map { offset, fiveHour, weekly in
            CodexUsageHistorySample(
                id: id,
                capturedAt: start.addingTimeInterval(offset),
                fiveHour: .init(usedPercent: fiveHour, windowDurationMinutes: 300, resetsAt: nil),
                weekly: .init(usedPercent: weekly, windowDurationMinutes: 10_080, resetsAt: nil)
            )
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(samples).write(to: fileURL)

        let now = start.addingTimeInterval(8 * 86_400)
        let compacted = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: now)
        let again = await CodexUsageHistoryStore(fileURL: fileURL).loadAll(now: now)

        XCTAssertEqual(compacted.map { $0.weekly?.usedPercent }, [10, 90, 15])
        XCTAssertEqual(Set(compacted.map(\.id)).count, 3)
        XCTAssertEqual(again, compacted, "a second pass changes nothing")
    }

    func testDuplicatesAreDecidedAlikeInMemoryAndAfterReopening() async throws {
        // Stored dates have whole seconds, so each fraction below is lost when the file is read again.
        for fraction in [0.0, 0.25, 0.5, 0.999] {
            for gap in [898.0, 899.0, 899.5, 899.999, 900.0, 900.001, 900.5, 901.0] {
                for resetFraction in [0.0, 0.5] {
                    let first = start.addingTimeInterval(fraction)
                    let second = first.addingTimeInterval(gap)
                    let reset = start.addingTimeInterval(3_600 + resetFraction)
                    var counts: [Int] = []
                    for reopens in [false, true] {
                        let fileURL = folder.appendingPathComponent("\(UUID().uuidString).json")
                        var store = CodexUsageHistoryStore(fileURL: fileURL)
                        _ = await store.append(
                            snapshot: snapshot(at: first, used: 10, fiveHourReset: reset, weeklyReset: reset), now: first
                        )
                        if reopens { store = CodexUsageHistoryStore(fileURL: fileURL) }
                        let samples = await store.append(
                            snapshot: snapshot(at: second, used: 10, fiveHourReset: reset, weeklyReset: reset), now: second
                        )
                        counts.append(samples.count)
                    }
                    let label = "fraction \(fraction), gap \(gap), reset fraction \(resetFraction)"
                    XCTAssertEqual(counts[0], counts[1], label)
                    if gap <= 899 { XCTAssertEqual(counts, [1, 1], label) }
                    if gap >= 901 { XCTAssertEqual(counts, [2, 2], label) }
                    if fraction == 0, gap == 900 { XCTAssertEqual(counts, [2, 2], label) }
                }
            }
        }
    }

    private func chart(
        of samples: [CodexUsageHistorySample], mode: CodexHistoryViewMode, now: Date
    ) -> CodexHistoryChart {
        CodexHistoryViewCache()
            .view(.init(samples: samples, mode: mode, showFiveHour: true, now: now, calendar: calendar)).chart
    }

    private func snapshot(
        email: String = "a@example.test",
        at date: Date,
        used: Double,
        fiveHourReset: Date?,
        weeklyReset: Date
    ) -> CodexSnapshot {
        CodexSnapshot(
            capturedAt: date,
            executablePath: "test",
            account: CodexAccount(authType: "chatGPT", email: email, planType: nil),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: nil,
                    bucket: .codex,
                    primary: fiveHourReset.map {
                        CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 300, resetsAt: $0)
                    },
                    secondary: CodexQuotaWindow(usedPercent: used, windowDurationMinutes: 10_080, resetsAt: weeklyReset)
                )
            ]
        )
    }
}
