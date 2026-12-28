import CoreGraphics
import Foundation

// Pure geometry for the Matrix theme. Nothing here draws, so the same numbers feed the wave
// line, the clip and the row culling, and tests can pin the endpoints.

private func matrixClamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
    min(upper, max(lower, value))
}

/// Distance in points from either end over which the wave eases to nothing.
let matrixWaveTaperBand: CGFloat = 48
/// Samples along the surface; the line, the clip and the row culling all use these.
let matrixWaveSampleCount = 36

/// Whether the rain has anything to draw. An empty level leaves a flat line on black that never changes.
func matrixHasMovingPicture(fillPercent: Double?) -> Bool {
    (fillPercent ?? 0) > 0
}

/// Surface height for a fill level. Exactly `height` at 0% and exactly 0 at 100%.
func matrixBaseSurface(height: CGFloat, fillPercent: Double) -> CGFloat {
    height * CGFloat(1 - matrixClamp(fillPercent, 0, 100) / 100)
}

/// 0 at either endpoint, easing smoothly to 1 once the surface is `band` points from the edge.
func matrixWaveTaper(baseSurface: CGFloat, height: CGFloat, band: CGFloat = matrixWaveTaperBand) -> Double {
    guard band > 0, height > 0 else { return 0 }
    let distance = min(max(0, baseSurface), max(0, height - baseSurface))
    let t = matrixClamp(Double(distance / band), 0, 1)
    return t * t * (3 - 2 * t)
}

/// Waveform plus tilt offset at one position, before tapering.
func matrixWaveOffset(
    xRatio: CGFloat,
    width: CGFloat,
    time: TimeInterval,
    horizontalTilt: Double,
    verticalTilt: Double,
    reduceMotion: Bool
) -> CGFloat {
    (reduceMotion ? 0 : CGFloat(sin(time * 1.35 + Double(xRatio) * 8)) * CGFloat(matrixWaveAmplitude))
        + CGFloat(horizontalTilt) * (xRatio - 0.5) * width * 0.115
        + CGFloat(verticalTilt) * 8
}

/// One surface sample, tapered and clamped to the canvas so a full or empty reading never leaves it.
func matrixSurfaceY(
    xRatio: CGFloat,
    size: CGSize,
    baseSurface: CGFloat,
    time: TimeInterval,
    horizontalTilt: Double,
    verticalTilt: Double,
    reduceMotion: Bool
) -> CGFloat {
    let offset = matrixWaveOffset(
        xRatio: xRatio,
        width: size.width,
        time: time,
        horizontalTilt: horizontalTilt,
        verticalTilt: verticalTilt,
        reduceMotion: reduceMotion
    )
    let taper = CGFloat(matrixWaveTaper(baseSurface: baseSurface, height: size.height))
    return min(size.height, max(0, baseSurface + offset * taper))
}

/// The sampled boundary, computed once per frame and shared by the stroke, the clip and the culling.
struct MatrixWaveBoundary: Equatable {
    let points: [CGPoint]
    let minY: CGFloat
    let maxY: CGFloat

    init(
        size: CGSize,
        baseSurface: CGFloat,
        time: TimeInterval,
        horizontalTilt: Double,
        verticalTilt: Double,
        reduceMotion: Bool,
        sampleCount: Int = matrixWaveSampleCount
    ) {
        let samples = max(1, sampleCount)
        var points: [CGPoint] = []
        points.reserveCapacity(samples + 1)
        for sample in 0...samples {
            let xRatio = CGFloat(sample) / CGFloat(samples)
            points.append(CGPoint(
                x: xRatio * size.width,
                y: matrixSurfaceY(
                    xRatio: xRatio,
                    size: size,
                    baseSurface: baseSurface,
                    time: time,
                    horizontalTilt: horizontalTilt,
                    verticalTilt: verticalTilt,
                    reduceMotion: reduceMotion
                )
            ))
        }
        self.points = points
        self.minY = points.map(\.y).min() ?? baseSurface
        self.maxY = points.map(\.y).max() ?? baseSurface
    }
}

/// The inclusive row range that can show glyphs below the wave, with `margin` points of slack.
/// Rows sit at `row * lineHeight + rowOffset` and are `lineHeight` tall. Empty when nothing is visible.
func matrixVisibleRows(
    surfaceTop: CGFloat,
    canvasHeight: CGFloat,
    lineHeight: CGFloat,
    rowOffset: CGFloat,
    margin: CGFloat,
    candidateRows: ClosedRange<Int>
) -> ClosedRange<Int>? {
    guard lineHeight > 0, surfaceTop < canvasHeight else { return nil }
    // A row whose bottom edge is above `surfaceTop - margin` is fully dry.
    let first = Int(ceil((surfaceTop - margin - lineHeight - rowOffset) / lineHeight))
    let lower = max(candidateRows.lowerBound, first)
    guard lower <= candidateRows.upperBound else { return nil }
    return lower...candidateRows.upperBound
}

// MARK: - Phase

/// Keeps the rain pattern continuous when the speed changes: phase is re-anchored at the change.
struct MatrixPhaseAnchor: Equatable {
    var time: TimeInterval
    var basePhase: Double
    var speed: Double

    func phase(at date: TimeInterval) -> Double {
        basePhase + (date - time) / matrixGIFDropInterval * speed
    }

    func changingSpeed(to newSpeed: Double, at date: TimeInterval) -> MatrixPhaseAnchor {
        MatrixPhaseAnchor(time: date, basePhase: phase(at: date), speed: newSpeed)
    }
}

// MARK: - Gesture

enum MatrixDragAxis: Equatable {
    case horizontal // density
    case vertical // speed

    /// The axis with the larger movement; `MatrixDragAxisLock` asks for it once per gesture.
    static func dominant(for translation: CGSize) -> MatrixDragAxis {
        abs(translation.width) > abs(translation.height) ? .horizontal : .vertical
    }
}

/// One parameter per gesture: the first movement picks the axis and the drag keeps it until release.
struct MatrixDragAxisLock: Equatable {
    private var current: MatrixDragAxis?

    mutating func axis(for translation: CGSize) -> MatrixDragAxis {
        let axis = current ?? .dominant(for: translation)
        current = axis
        return axis
    }

    /// Release: the next gesture chooses again.
    mutating func release() {
        current = nil
    }
}

// MARK: - Tilt

enum MatrixInterfaceOrientation: Equatable {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight
}

/// Gravity in device axes rotated into the axes of the screen the user is looking at.
func matrixScreenGravity(
    x: Double, y: Double, orientation: MatrixInterfaceOrientation
) -> (x: Double, y: Double) {
    switch orientation {
    case .portrait: (x, y)
    case .portraitUpsideDown: (-x, -y)
    case .landscapeRight: (-y, x)
    case .landscapeLeft: (y, -x)
    }
}

// MARK: - Bounded cache

/// A fixed-capacity memo. When full it starts over, so the footprint never exceeds `capacity`.
struct MatrixBoundedCache<Key: Hashable, Value> {
    let capacity: Int
    private(set) var storage: [Key: Value] = [:]
    private(set) var hits = 0
    private(set) var misses = 0

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { storage.count }

    mutating func value(for key: Key, make: () -> Value) -> Value {
        if let value = storage[key] {
            hits += 1
            return value
        }
        misses += 1
        if storage.count >= capacity { storage.removeAll(keepingCapacity: true) }
        let value = make()
        storage[key] = value
        return value
    }
}
