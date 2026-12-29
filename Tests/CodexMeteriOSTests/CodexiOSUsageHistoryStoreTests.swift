import Foundation
import XCTest
@testable import Codexex

final class CodexiOSUsageHistoryStoreTests: XCTestCase {
    func testDenseOlderHistoryIsCompactedWithoutLosingLocalPeak() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let retentionStart = now.addingTimeInterval(-90 * 86_400)
        let sampleCount = 8 * 24 * 12
        let recentCount = 7 * 24 * 12
        // The half hour from index 60 to 65 has a peak of its own for each series, neither at its first nor last reading.
        let fiveHourPeak = 62
        let weeklyPeak = 64
        var samples: [CodexUsageHistorySample] = []
        samples.reserveCapacity(sampleCount)
        for index in 0..<sampleCount {
            let date = now.addingTimeInterval(-Double(sampleCount - index) * 5 * 60)
            let used = Double(index % 70)
            samples.append(
                CodexUsageHistorySample(
                    capturedAt: date,
                    fiveHour: .init(
                        usedPercent: index == fiveHourPeak ? 99 : used, windowDurationMinutes: 300, resetsAt: nil),
                    weekly: .init(
                        usedPercent: index == weeklyPeak ? 98 : used, windowDurationMinutes: 10_080, resetsAt: nil)
                )
            )
        }
        let bounds = [retentionStart.addingTimeInterval(-1), retentionStart].map {
            CodexUsageHistorySample(
                capturedAt: $0,
                fiveHour: .init(usedPercent: 97, windowDurationMinutes: 300, resetsAt: nil),
                weekly: .init(usedPercent: 97, windowDurationMinutes: 10_080, resetsAt: nil)
            )
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(bounds + samples).write(to: fileURL, options: .atomic)

        let store = CodexUsageHistoryStore(fileURL: fileURL)
        let loaded = await store.loadAll(now: now)

        // Whole readings are compared, so each peak keeps its own ID and time.
        XCTAssertEqual(loaded.filter { $0.fiveHour?.usedPercent == 99 }, [samples[fiveHourPeak]])
        XCTAssertEqual(loaded.filter { $0.weekly?.usedPercent == 98 }, [samples[weeklyPeak]])
        XCTAssertEqual(loaded.first, bounds[1], "90 days are kept and one second more is not")
        XCTAssertEqual(Array(loaded.suffix(recentCount)), Array(samples.suffix(recentCount)))
        // One reading for each older half hour, one more where the peaks differ, and the one at 90 days.
        XCTAssertEqual(loaded.count, recentCount + 24 * 2 + 1 + 1)
        XCTAssertTrue(zip(loaded, loaded.dropFirst()).allSatisfy { pair in
            pair.0.capturedAt < pair.1.capturedAt
        })
    }

    func testClearDeletesDiskHistoryAndCache() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = root.appendingPathComponent("usage-history.json")
        defer { try? fileManager.removeItem(at: root) }
        let store = CodexUsageHistoryStore(fileURL: fileURL)
        _ = await store.append(snapshot: CodexiOSPreviewData.snapshot(), now: Date())
        XCTAssertTrue(fileManager.fileExists(atPath: fileURL.path))
        let copies = ["usage-history.json.damaged", ".usage-history.json.interrupted.tmp"].map { root.appendingPathComponent($0) }
        for copy in copies { try Data("synthetic".utf8).write(to: copy) }

        try await store.clear()
        let reloaded = await store.loadAll()

        XCTAssertFalse(fileManager.fileExists(atPath: fileURL.path))
        for copy in copies { XCTAssertFalse(fileManager.fileExists(atPath: copy.path)) }
        XCTAssertTrue(reloaded.isEmpty)
    }
}
