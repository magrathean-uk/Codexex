import Combine
import CoreMotion
import SwiftUI
import UIKit
import CodexMeterCore

@MainActor
final class CodexiOSMatrixMotion {
    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, manager.isDeviceMotionActive == false else { return }

        manager.deviceMotionUpdateInterval = matrixMotionSamplingInterval
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }

    /// Tilt in the axes of the screen being looked at, so landscape and iPad windows follow the display.
    func currentTilt() -> (horizontal: Double, vertical: Double) {
        guard let gravity = manager.deviceMotion?.gravity else { return (0, 0) }
        let screen = matrixScreenGravity(x: gravity.x, y: gravity.y, orientation: Self.interfaceOrientation())
        return (
            matrixHorizontalTilt(for: screen.x),
            clamp((screen.y + 0.35) * 1.35, lower: -1, upper: 1)
        )
    }

    private static func interfaceOrientation() -> MatrixInterfaceOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        switch scene?.effectiveGeometry.interfaceOrientation {
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .portrait
        }
    }
}

struct CodexiOSMatrixQuotaView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var model: CodexiOSModel
    /// Close always turns the Matrix theme off (see `CodexiOSMatrixClosePolicy`).
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    @State private var motion = CodexiOSMatrixMotion()
    @AppStorage(CodexiOSSettingsKeys.showUsedQuota) private var showUsedQuota = false
    @AppStorage(CodexiOSSettingsKeys.refreshIntervalSeconds) private var refreshIntervalSeconds = 300
    @State private var speedMultiplier = matrixDefaultSpeedMultiplier
    @State private var dragStartSpeed = matrixDefaultSpeedMultiplier
    @State private var density = matrixDefaultDensity
    @State private var dragStartDensity = matrixDefaultDensity
    @State private var dragAxisLock = MatrixDragAxisLock()
    @GestureState private var isDragging = false
    @State private var phaseAnchor = MatrixPhaseAnchor(
        time: Date().timeIntervalSinceReferenceDate,
        basePhase: 0,
        speed: matrixDefaultSpeedMultiplier
    )
    /// False once this view is closed or covered (for example by Settings).
    @State private var isVisible = false
    @State private var isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var currentReading: CodexiOSMatrixReading {
        CodexiOSMatrixReading.resolve(
            snapshot: model.snapshot,
            showUsedQuota: showUsedQuota,
            error: model.errorMessage,
            isSample: model.previewModeEnabled,
            statusMessage: model.statusMessage
        )
    }

    /// Nothing animates for an unavailable reading, an empty level, a hidden view, a background scene or Reduce Motion.
    private func isAnimating(_ reading: CodexiOSMatrixReading) -> Bool {
        matrixHasMovingPicture(fillPercent: reading.displayPercent) && reduceMotion == false && scenePhase == .active && isVisible
    }

    private var activeRenderInterval: TimeInterval {
        matrixRenderInterval(lowPowerMode: isLowPowerModeEnabled)
    }

    var body: some View {
        let reading = currentReading
        let animating = isAnimating(reading)
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                art(reading: reading, animating: animating)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    HStack {
                        Button(role: .close) {
                            onClose()
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .accessibilityLabel(CodexiOSMatrixClosePolicy.closeAccessibilityLabel)
                        .accessibilityHint(CodexiOSMatrixClosePolicy.closeAccessibilityHint)

                        Spacer()

                        Button {
                            onOpenSettings()
                        } label: {
                            Label("Matrix theme settings", systemImage: "gearshape")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)

                    if model.previewModeEnabled {
                        CodexiOSSampleDataBanner {
                            model.disablePreviewMode()
                            onClose()
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 10)
                    }

                    TimelineView(.everyMinute) { timeline in
                        label(
                            CodexiOSMatrixLabel.make(
                                reading,
                                now: timeline.date,
                                ageLimit: MonitoringWidgetSnapshot.ageLimit(refreshInterval: Double(refreshIntervalSeconds))
                            ),
                            width: proxy.size.width
                        )
                    }
                    .padding(.top, 16)

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.dark)
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            motion.stop()
        }
        .task(id: animating) {
            if animating {
                motion.start()
            } else {
                motion.stop()
            }
        }
        // SwiftUI resets the flag also when a drag is cancelled or its canvas goes away, which `onEnded` misses.
        .onChange(of: isDragging) { _, nowDragging in
            guard nowDragging == false else { return }
            dragAxisLock.release()
            dragStartSpeed = speedMultiplier
            dragStartDensity = density
        }
        .onChange(of: speedMultiplier) { _, newSpeed in
            phaseAnchor = phaseAnchor.changingSpeed(to: newSpeed, at: Date().timeIntervalSinceReferenceDate)
        }
        .onChange(of: animating) { _, nowAnimating in
            // Freeze the pattern while paused and resume from the same phase.
            let now = Date().timeIntervalSinceReferenceDate
            if nowAnimating {
                phaseAnchor.time = now
            } else {
                phaseAnchor = phaseAnchor.changingSpeed(to: speedMultiplier, at: now)
            }
        }
        // iOS posts this notification on a background queue.
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    @ViewBuilder
    private func art(reading: CodexiOSMatrixReading, animating: Bool) -> some View {
        if let fillPercent = reading.displayPercent {
            // The timeline is paused (not removed) whenever nothing should move, so it draws once and stops.
            TimelineView(.animation(minimumInterval: activeRenderInterval, paused: animating == false)) { timeline in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let phase = reduceMotion ? phaseAnchor.basePhase : phaseAnchor.phase(at: timeline.date.timeIntervalSinceReferenceDate)
                let tilt = animating ? motion.currentTilt() : (horizontal: 0.0, vertical: 0.0)
                Canvas(opaque: true, colorMode: .nonLinear, rendersAsynchronously: true) { context, size in
                    drawMatrix(
                        context: &context,
                        size: size,
                        time: time,
                        rowPhase: phase,
                        fillPercent: fillPercent,
                        horizontalTilt: tilt.horizontal,
                        verticalTilt: tilt.vertical,
                        density: density,
                        reduceMotion: reduceMotion
                    )
                }
                .accessibilityHidden(true)
                .contentShape(Rectangle())
                .gesture(dragGesture)
            }
        } else {
            // No weekly reading: a static black field, no canvas, timeline or motion.
            Color.black
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                switch dragAxisLock.axis(for: value.translation) {
                case .horizontal:
                    density = matrixDensity(from: dragStartDensity, horizontalTranslation: value.translation.width)
                case .vertical:
                    speedMultiplier = matrixSpeedMultiplier(from: dragStartSpeed, verticalTranslation: value.translation.height)
                }
            }
    }

    private let matrixGreen = Color(red: 0.64, green: 1, blue: 0.68)

    @ViewBuilder
    private func label(_ label: CodexiOSMatrixLabel, width: CGFloat) -> some View {
        VStack(spacing: 6) {
            if let amount = label.amount {
                Text("Weekly allowance")
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(matrixGreen.opacity(0.85))
                Text(amount)
                    .font(.system(size: min(width * 0.17, 84), weight: .light, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(matrixGreen)
                    .shadow(color: .green.opacity(0.35), radius: 8)
                Text(label.reset)
                    .font(.subheadline)
                    .foregroundStyle(matrixGreen.opacity(0.9))
                Text(label.freshness)
                    .font(.footnote)
                    .foregroundStyle(matrixGreen.opacity(0.7))
                if label.badges.isEmpty == false {
                    Text(label.badges.joined(separator: " · "))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .overlay(Capsule().stroke(matrixGreen.opacity(0.7), lineWidth: 1))
                        .foregroundStyle(matrixGreen)
                }
            } else {
                Text(label.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(matrixGreen)
                if let explanation = label.unavailableExplanation {
                    Text(explanation)
                        .font(.subheadline)
                        .foregroundStyle(matrixGreen.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Return to dashboard") { onClose() }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: 560)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.accessibilitySummary)
    }
}

private func drawMatrix(
    context: inout GraphicsContext,
    size: CGSize,
    time: TimeInterval,
    rowPhase: Double,
    fillPercent: Double,
    horizontalTilt: Double,
    verticalTilt: Double,
    density: Double,
    reduceMotion: Bool
) {
    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))

    let baseSurface = matrixBaseSurface(height: size.height, fillPercent: fillPercent)
    let fontSize = max(13, min(17, size.width / 26))
    let lineHeight = fontSize * 1.4
    let maximumColumnCount = max(1, Int(size.width / (fontSize * 1.2)))
    let columnCount = matrixColumnCount(maximum: maximumColumnCount, density: density)
    let columnWidth = columnCount > 0 ? size.width / CGFloat(columnCount) : 0
    let rowCount = Int(ceil(size.height / lineHeight)) + 2

    // One sampled boundary serves the stroke, the clip and the row culling.
    let boundary = MatrixWaveBoundary(
        size: size,
        baseSurface: baseSurface,
        time: time,
        horizontalTilt: horizontalTilt,
        verticalTilt: verticalTilt,
        reduceMotion: reduceMotion
    )
    var wave = Path()
    wave.addLines(boundary.points)
    var waterClip = wave
    waterClip.addLine(to: CGPoint(x: size.width, y: size.height))
    waterClip.addLine(to: CGPoint(x: 0, y: size.height))
    waterClip.closeSubpath()

    var glyphContext = context
    glyphContext.clip(to: waterClip)

    // The glyph palette is fixed (glyph x lead/body), so the cache is bounded by construction.
    var glyphCache = MatrixBoundedCache<Int, GraphicsContext.ResolvedText>(capacity: matrixGlyphs.count * 2)
    let font = matrixGlyphFont(size: fontSize)
    let leadColor = Color(red: 0.9, green: 1, blue: 0.92)
    let bodyColor = Color(red: 0.03, green: 0.94, blue: 0.16)

    for column in 0..<columnCount {
        let x = (CGFloat(column) + 0.5) * columnWidth
        let trackLength = 8 + Int(seeded(Double(column) * 1.7) * 8)
        let trackGap = matrixTrackGapRows(trackLength: trackLength, density: density)
        let patternLength = trackLength + trackGap
        let rowsTravelled = rowPhase + seeded(Double(column) * 0.7) * Double(patternLength)
        let completedRows = Int(rowsTravelled.rounded(.down))
        let rowOffset = CGFloat(rowsTravelled - floor(rowsTravelled)) * lineHeight

        guard let rows = matrixVisibleRows(
            surfaceTop: boundary.minY,
            canvasHeight: size.height,
            lineHeight: lineHeight,
            rowOffset: rowOffset,
            margin: fontSize,
            candidateRows: -1...rowCount
        ) else { continue }

        for row in rows {
            let patternRow = positiveModulo(row - completedRows, by: patternLength)
            guard patternRow >= trackGap else { continue }

            let trackRow = patternRow - trackGap
            let y = CGFloat(row) * lineHeight + rowOffset
            let distance = Double(trackRow) / Double(max(1, trackLength - 1))
            let isLead = trackRow == trackLength - 1
            let isGlow = trackRow >= trackLength - 3
            let opacity = min(0.98, max(0.10, (0.28 + distance * 0.70) * (isGlow ? 1 : 0.78)))
            let glyphIndex = positiveModulo(column * 31 + (row - completedRows) * 17, by: matrixGlyphs.count)

            let resolved = glyphCache.value(for: glyphIndex * 2 + (isLead ? 1 : 0)) {
                glyphContext.resolve(
                    Text(matrixGlyphs[glyphIndex]).font(font).foregroundStyle(isLead ? leadColor : bodyColor)
                )
            }
            glyphContext.opacity = opacity
            // Centred on the track so the glyph sits inside its column.
            glyphContext.draw(resolved, at: CGPoint(x: x, y: y), anchor: .top)
        }
    }

    context.stroke(
        wave,
        with: .color(Color.green.opacity(0.16)),
        style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
    )
    context.stroke(
        wave,
        with: .color(Color.green.opacity(0.78)),
        style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
    )
    context.stroke(
        wave,
        with: .color(Color(red: 0.8, green: 1, blue: 0.8).opacity(0.74)),
        style: StrokeStyle(lineWidth: 0.7, lineCap: .round, lineJoin: .round)
    )
}

private func seeded(_ value: Double) -> Double {
    let raw = sin(value * 12.9898 + 78.233) * 43758.5453
    return raw - floor(raw)
}

private func matrixGlyphFont(size: CGFloat) -> Font {
    .system(size: size, weight: .medium, design: .monospaced)
}

func matrixSpeedMultiplier(from start: Double, verticalTranslation: CGFloat) -> Double {
    clamp(start - Double(verticalTranslation / 240) * 0.5, lower: 0.5, upper: 1)
}

func matrixDensity(from start: Double, horizontalTranslation: CGFloat) -> Double {
    clamp(start + Double(horizontalTranslation / 260), lower: 0, upper: 1)
}

func matrixHorizontalTilt(for gravityX: Double) -> Double {
    clamp(-gravityX * 1.55, lower: -1, upper: 1)
}

func matrixColumnCount(maximum: Int, density: Double) -> Int {
    guard density > 0 else { return 0 }
    return max(1, Int((Double(maximum) * clamp(density, lower: 0, upper: 1)).rounded(.up)))
}

func matrixTrackGapRows(trackLength: Int, density: Double) -> Int {
    Int((Double(max(0, trackLength - 2)) * (1 - clamp(density, lower: 0, upper: 1))).rounded())
}

private func positiveModulo(_ value: Int, by modulus: Int) -> Int {
    let remainder = value % modulus
    return remainder >= 0 ? remainder : remainder + modulus
}

private let matrixGlyphs = Array("アカサタナハマヤラワ0123456789ABCDEF<>[]{}").map(String.init)
let matrixDefaultSpeedMultiplier = 1.0
let matrixDefaultDensity = 0.5
let matrixDisplayFPS = 60.0
let matrixLowPowerDisplayFPS = 30.0
let matrixMotionSamplingInterval = 1.0 / 30.0

func matrixRenderInterval(lowPowerMode: Bool) -> TimeInterval {
    1.0 / (lowPowerMode ? matrixLowPowerDisplayFPS : matrixDisplayFPS)
}
let matrixGIFDropInterval = 0.15
let matrixWaveAmplitude = 6.5

private func clamp(_ value: Double, lower: Double, upper: Double) -> Double {
    min(upper, max(lower, value))
}
