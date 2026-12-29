import XCTest
import CodexMeterCore
@testable import Codexex

final class CodexiOSMatrixGeometryTests: XCTestCase {
    private let size = CGSize(width: 400, height: 800)

    private func boundary(fill: Double, time: TimeInterval = 1.7, tilt: Double = 1, reduceMotion: Bool = false) -> MatrixWaveBoundary {
        MatrixWaveBoundary(
            size: size,
            baseSurface: matrixBaseSurface(height: size.height, fillPercent: fill),
            time: time,
            horizontalTilt: tilt,
            verticalTilt: tilt,
            reduceMotion: reduceMotion
        )
    }

    // MARK: Fill endpoints

    func testEmptyAndFullStayAtTheirEndpointsWithWaveAndMaximumTilt() {
        for time in stride(from: 0.0, to: 10.0, by: 0.37) {
            let empty = boundary(fill: 0, time: time)
            XCTAssertEqual(empty.minY, size.height, accuracy: 0.0001)
            XCTAssertEqual(empty.maxY, size.height, accuracy: 0.0001)
            let full = boundary(fill: 100, time: time)
            XCTAssertEqual(full.minY, 0, accuracy: 0.0001)
            XCTAssertEqual(full.maxY, 0, accuracy: 0.0001)
        }
    }

    func testOutOfRangeFillIsClampedToTheEndpoints() {
        XCTAssertEqual(matrixBaseSurface(height: 800, fillPercent: -5), 800)
        XCTAssertEqual(matrixBaseSurface(height: 800, fillPercent: 140), 0)
    }

    func testBoundaryNeverLeavesTheCanvas() {
        for fill in stride(from: 0.0, through: 100.0, by: 2.5) {
            let b = boundary(fill: fill, tilt: 1)
            XCTAssertGreaterThanOrEqual(b.minY, 0)
            XCTAssertLessThanOrEqual(b.maxY, size.height)
        }
    }

    // MARK: Taper

    func testTaperIsZeroAtEndsOneInTheMiddleAndMonotonic() {
        XCTAssertEqual(matrixWaveTaper(baseSurface: 0, height: 800), 0)
        XCTAssertEqual(matrixWaveTaper(baseSurface: 800, height: 800), 0)
        XCTAssertEqual(matrixWaveTaper(baseSurface: 400, height: 800), 1)
        var previous = -1.0
        for surface in stride(from: 0.0, through: 400.0, by: 4) {
            let value = matrixWaveTaper(baseSurface: surface, height: 800)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
        XCTAssertEqual(
            matrixWaveTaper(baseSurface: 10, height: 800),
            matrixWaveTaper(baseSurface: 790, height: 800),
            accuracy: 0.0001
        )
    }

    func testTaperIsSmoothAtTheBandEdge() {
        let band = matrixWaveTaperBand
        XCTAssertEqual(matrixWaveTaper(baseSurface: band, height: 800), 1, accuracy: 0.0001)
        // Slope is flat where the taper meets full amplitude (smoothstep).
        let slope = matrixWaveTaper(baseSurface: band, height: 800) - matrixWaveTaper(baseSurface: band - 0.5, height: 800)
        XCTAssertLessThan(slope, 0.001 * 10)
    }

    // MARK: Boundary reuse

    func testBoundaryHasOneSamplePerStepAcrossTheFullWidth() {
        let b = boundary(fill: 50)
        XCTAssertEqual(b.points.count, matrixWaveSampleCount + 1)
        XCTAssertEqual(b.points.first?.x, 0)
        XCTAssertEqual(b.points.last?.x ?? 0, size.width, accuracy: 0.0001)
        XCTAssertEqual(b.minY, b.points.map(\.y).min())
        XCTAssertEqual(b.maxY, b.points.map(\.y).max())
    }

    func testBoundaryExtremaUseOnlyDrawnPointsEvenWhenBothAreAboveTheBase() {
        // Halfway through the taper band the vertical offset is halved.
        let wave = MatrixWaveBoundary(
            size: size, baseSurface: 24, time: 0, horizontalTilt: 0,
            verticalTilt: -1, reduceMotion: true, sampleCount: 0
        )
        XCTAssertEqual(wave.points, [CGPoint(x: 0, y: 20), CGPoint(x: size.width, y: 20)])
        XCTAssertEqual(wave.minY, 20)
        XCTAssertEqual(wave.maxY, 20)
    }

    // MARK: Row skipping

    func testRowsFullyAboveTheWaveAreSkippedWithAGlyphMargin() throws {
        let rows = try XCTUnwrap(matrixVisibleRows(
            surfaceTop: 700, canvasHeight: 800, lineHeight: 20, rowOffset: 5, margin: 17, candidateRows: -1...42
        ))
        XCTAssertEqual(rows.upperBound, 42)
        // The last skipped row ends above the margin; the first kept row reaches into it.
        let firstKeptBottom = CGFloat(rows.lowerBound) * 20 + 5 + 20
        let lastSkippedBottom = CGFloat(rows.lowerBound - 1) * 20 + 5 + 20
        XCTAssertGreaterThanOrEqual(firstKeptBottom, 700 - 17)
        XCTAssertLessThan(lastSkippedBottom, 700 - 17)
    }

    func testLowFillVisitsFarFewerRowsThanHighFill() throws {
        func visited(_ surfaceTop: CGFloat) -> Int {
            matrixVisibleRows(surfaceTop: surfaceTop, canvasHeight: 800, lineHeight: 20, rowOffset: 0, margin: 17, candidateRows: -1...42)?.count ?? 0
        }
        XCTAssertLessThanOrEqual(visited(760), 6)
        XCTAssertEqual(visited(0), 44)
        XCTAssertLessThan(visited(700), visited(400))
    }

    func testEmptyFillVisitsNoRowsAndFullFillVisitsAll() {
        let empty = boundary(fill: 0)
        XCTAssertNil(matrixVisibleRows(surfaceTop: empty.minY, canvasHeight: 800, lineHeight: 20, rowOffset: 3, margin: 17, candidateRows: -1...42))
        let full = boundary(fill: 100)
        XCTAssertEqual(
            matrixVisibleRows(surfaceTop: full.minY, canvasHeight: 800, lineHeight: 20, rowOffset: 3, margin: 17, candidateRows: -1...42),
            -1...42
        )
    }

    func testAnEmptyOrMissingLevelHasNothingToAnimate() {
        XCTAssertFalse(matrixHasMovingPicture(fillPercent: nil))
        XCTAssertFalse(matrixHasMovingPicture(fillPercent: 0))
        XCTAssertTrue(matrixHasMovingPicture(fillPercent: 0.4))
        XCTAssertTrue(matrixHasMovingPicture(fillPercent: 100))
    }

    // MARK: Phase, gesture, tilt, cache

    func testSpeedChangeKeepsThePatternPhase() {
        let anchor = MatrixPhaseAnchor(time: 100, basePhase: 0, speed: 1)
        let before = anchor.phase(at: 130)
        let changed = anchor.changingSpeed(to: 0.5, at: 130)
        XCTAssertEqual(changed.phase(at: 130), before, accuracy: 0.0001)
        XCTAssertEqual(changed.phase(at: 131) - before, 0.5 / matrixGIFDropInterval, accuracy: 0.0001)
    }

    func testDragAxisIsTheOneWithTheLargerMovement() {
        XCTAssertEqual(MatrixDragAxis.dominant(for: CGSize(width: 6, height: 2)), .horizontal)
        XCTAssertEqual(MatrixDragAxis.dominant(for: CGSize(width: 2, height: 6)), .vertical)
        XCTAssertEqual(MatrixDragAxis.dominant(for: CGSize(width: 4, height: 4)), .vertical)
    }

    func testADragKeepsItsFirstAxisAcrossTheDiagonalUntilRelease() {
        var lock = MatrixDragAxisLock()
        // One gesture: it starts sideways, crosses the diagonal and ends mostly downwards.
        for translation in [
            CGSize(width: 6, height: 2), CGSize(width: 20, height: 20),
            CGSize(width: 24, height: 90), CGSize(width: 0, height: 140)
        ] {
            XCTAssertEqual(lock.axis(for: translation), .horizontal, "\(translation)")
        }
        lock.release()

        // The next gesture chooses again, and keeps its own axis the other way round.
        for translation in [
            CGSize(width: 2, height: 6), CGSize(width: -20, height: 20),
            CGSize(width: -90, height: 24), CGSize(width: -140, height: 0)
        ] {
            XCTAssertEqual(lock.axis(for: translation), .vertical, "\(translation)")
        }
        lock.release()
        XCTAssertEqual(lock.axis(for: CGSize(width: -6, height: 2)), .horizontal)
    }

    func testTiltFollowsInterfaceOrientation() {
        // Device right side down (gravity +x in device axes).
        XCTAssertEqual(matrixScreenGravity(x: 1, y: 0, orientation: .portrait).x, 1)
        XCTAssertEqual(matrixScreenGravity(x: 1, y: 0, orientation: .portraitUpsideDown).x, -1)
        // Landscape: the device's long axis is the screen's horizontal axis.
        let right = matrixScreenGravity(x: 0, y: -1, orientation: .landscapeRight)
        XCTAssertEqual(right.x, 1)
        XCTAssertEqual(right.y, 0)
        let left = matrixScreenGravity(x: 0, y: -1, orientation: .landscapeLeft)
        XCTAssertEqual(left.x, -1)
        XCTAssertEqual(left.y, 0)
    }

    func testBoundedCacheNeverExceedsCapacityAndCountsHits() {
        var cache = MatrixBoundedCache<Int, Int>(capacity: 4)
        var made = 0
        for round in 0..<3 {
            for key in 0..<4 { _ = cache.value(for: key) { made += 1; return key * round } }
        }
        XCTAssertEqual(made, 4)
        XCTAssertEqual(cache.hits, 8)
        for key in 100..<200 { _ = cache.value(for: key) { key } }
        XCTAssertLessThanOrEqual(cache.count, 4)
    }

    // MARK: Label and presentation

    /// Synthetic fixture. `weeklyUsed: nil` leaves only a 5-hour window, so the week is missing.
    private func snapshot(weeklyUsed: Double?, capturedAt: Date, resetsAt: Date?) -> CodexSnapshot {
        let window = CodexQuotaWindow(
            usedPercent: weeklyUsed ?? 80,
            windowDurationMinutes: weeklyUsed == nil ? 300 : 10_080,
            resetsAt: resetsAt
        )
        let limit = CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex, primary: window, secondary: nil)
        return CodexSnapshot(
            capturedAt: capturedAt,
            executablePath: "/synthetic",
            account: CodexAccount(authType: "chatgpt", email: nil, planType: "plus"),
            limits: [limit]
        )
    }

    func testUsedLeftAndUnavailableStatesAreDistinct() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snap = snapshot(weeklyUsed: 28, capturedAt: now, resetsAt: now.addingTimeInterval(3600))
        let left = CodexiOSMatrixReading.resolve(snapshot: snap, showUsedQuota: false, error: nil, isSample: false)
        let used = CodexiOSMatrixReading.resolve(snapshot: snap, showUsedQuota: true, error: nil, isSample: false)
        let missing = CodexiOSMatrixReading.resolve(snapshot: snapshot(weeklyUsed: nil, capturedAt: now, resetsAt: nil), showUsedQuota: false, error: nil, isSample: false)
        XCTAssertEqual(left.state, .left)
        XCTAssertEqual(used.state, .used)
        XCTAssertEqual(missing.state, .unavailable)
        XCTAssertEqual(left.displayPercent, 72)
        XCTAssertEqual(used.displayPercent, 28)
        XCTAssertNil(missing.displayPercent)
        XCTAssertEqual(CodexiOSMatrixLabel.make(left, now: now).amount, "72% left")
        XCTAssertEqual(CodexiOSMatrixLabel.make(used, now: now).amount, "28% used")
        let missingLabel = CodexiOSMatrixLabel.make(missing, now: now)
        XCTAssertNil(missingLabel.amount)
        XCTAssertTrue(missingLabel.unavailableExplanation?.contains("Return to dashboard") == true)
    }

    func testSampleAndStaleAreFlagged() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = snapshot(weeklyUsed: 10, capturedAt: now, resetsAt: now.addingTimeInterval(3600))
        let sample = CodexiOSMatrixLabel.make(.resolve(snapshot: fresh, showUsedQuota: false, error: nil, isSample: true), now: now)
        XCTAssertEqual(sample.badges, ["Sample"])
        let failed = CodexiOSMatrixLabel.make(.resolve(snapshot: fresh, showUsedQuota: false, error: "offline", isSample: false), now: now)
        XCTAssertEqual(failed.badges, ["Stale"])
        let old = snapshot(weeklyUsed: 10, capturedAt: now.addingTimeInterval(-3 * 3600), resetsAt: now.addingTimeInterval(3600))
        XCTAssertTrue(CodexiOSMatrixLabel.make(.resolve(snapshot: old, showUsedQuota: false, error: nil, isSample: false), now: now).isStale)
        let passed = snapshot(weeklyUsed: 10, capturedAt: now, resetsAt: now.addingTimeInterval(-60))
        XCTAssertTrue(CodexiOSMatrixLabel.make(.resolve(snapshot: passed, showUsedQuota: false, error: nil, isSample: false), now: now).isStale)
        XCTAssertTrue(CodexiOSMatrixLabel.make(.resolve(snapshot: fresh, showUsedQuota: false, error: nil, isSample: false), now: now).badges.isEmpty)
    }

    func testMissingReadingShowsTheStatusAndAMissingWeekDoesNot() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let status = "Sign-in expired. Sign in again."
        func explanation(_ snapshot: CodexSnapshot?) -> String? {
            CodexiOSMatrixLabel.make(
                .resolve(snapshot: snapshot, showUsedQuota: false, error: nil, isSample: false, statusMessage: status), now: now
            ).unavailableExplanation
        }
        XCTAssertEqual(explanation(nil), status)
        XCTAssertTrue(explanation(snapshot(weeklyUsed: nil, capturedAt: now, resetsAt: nil))?.contains("No weekly reading") == true)
    }

    func testLabelAgeLimitFollowsTheRefreshInterval() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hourOld = snapshot(weeklyUsed: 10, capturedAt: now.addingTimeInterval(-3_600), resetsAt: now.addingTimeInterval(3_600))
        let reading = CodexiOSMatrixReading.resolve(snapshot: hourOld, showUsedQuota: false, error: nil, isSample: false)
        XCTAssertFalse(CodexiOSMatrixLabel.make(reading, now: now, ageLimit: MonitoringWidgetSnapshot.ageLimit(refreshInterval: 3_600)).isStale)
        XCTAssertTrue(CodexiOSMatrixLabel.make(reading, now: now, ageLimit: MonitoringWidgetSnapshot.ageLimit(refreshInterval: 300)).isStale)
    }

    func testOnlyLinksToAnotherScreenLeaveTheTheme() {
        XCTAssertEqual(
            MonitoringWidgetLink.allCases.filter(CodexiOSMatrixClosePolicy.leavesTheme(for:)),
            [.api, .connectSubscription, .connectAPI]
        )
    }

    func testClosingAlwaysTurnsTheThemeOff() {
        XCTAssertTrue(CodexiOSMatrixClosePolicy.closeAccessibilityHint.contains("turns the Matrix theme off"))
    }

    // MARK: Dashboard layout and copy

    func testTwoColumnsNeedRegularWidthAndRoom() {
        XCTAssertTrue(CodexiOSDashboardLayout.usesTwoColumns(isRegularWidth: true, availableWidth: 1024))
        XCTAssertFalse(CodexiOSDashboardLayout.usesTwoColumns(isRegularWidth: true, availableWidth: 700))
        XCTAssertFalse(CodexiOSDashboardLayout.usesTwoColumns(isRegularWidth: false, availableWidth: 1200))
    }

    @MainActor func testUnsupportedPeriodIsNamedByItsLength() {
        let month = CodexQuotaWindow(usedPercent: 40, windowDurationMinutes: 43_200, resetsAt: nil)
        let untagged = CodexQuotaWindow(usedPercent: 40, windowDurationMinutes: nil, resetsAt: nil)
        XCTAssertEqual(
            CodexiOSResetDashboardView.periodTitle(CodexiOSResetDashboardView.unknownPeriodName(for: month)),
            "Monthly allowance"
        )
        XCTAssertEqual(
            CodexiOSResetDashboardView.periodTitle(CodexiOSResetDashboardView.unknownPeriodName(for: untagged)),
            "Allowance"
        )
    }

    @MainActor func testDashboardAgeLimitFollowsTheRefreshInterval() {
        let captured = Date(timeIntervalSince1970: 1_800_000_000)
        func message(after age: TimeInterval, interval: TimeInterval) -> String? {
            CodexiOSResetDashboardView.staleMessage(
                capturedAt: captured, resetDates: [nil], error: nil, retryAvailableAt: nil,
                now: captured.addingTimeInterval(age),
                ageLimit: MonitoringWidgetSnapshot.ageLimit(refreshInterval: interval)
            )
        }
        XCTAssertNil(message(after: 3_600, interval: 3_600))
        XCTAssertNotNil(message(after: 7_200, interval: 3_600))
        XCTAssertNotNil(message(after: 1_800, interval: 300))
    }
}
