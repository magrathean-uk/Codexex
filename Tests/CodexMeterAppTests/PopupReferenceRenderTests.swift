import AppKit
import SwiftUI
import XCTest
@testable import CodexMeterApp
@testable import CodexMeterCore

@MainActor
final class PopupReferenceRenderTests: XCTestCase {
    func testStateBadgeSymbolsExist() {
        for kind in [
            CodexStateBadgeKind.live,
            .preview,
            .waiting,
            .signedOut,
            .stale,
            .error,
        ] {
            XCTAssertNotNil(
                NSImage(systemSymbolName: kind.systemImage, accessibilityDescription: nil),
                "Missing SF Symbol for \(kind.title): \(kind.systemImage)"
            )
        }
    }

    func testPopupAppKitButtonsParticipateInKeyTraversalAndActivateWithKeyboard() throws {
        var activations: [String] = []
        let first = PopupAppKitButtonControl(frame: NSRect(x: 0, y: 0, width: 120, height: 36))
        first.controlTitle = "Settings"
        first.actionHandler = { activations.append("settings") }
        let second = PopupAppKitButtonControl(frame: NSRect(x: 130, y: 0, width: 120, height: 36))
        second.controlTitle = "Refresh"
        second.actionHandler = { activations.append("refresh") }
        first.nextKeyView = second
        second.nextKeyView = first

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        container.addSubview(first)
        container.addSubview(second)
        let window = NSWindow(
            contentRect: container.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = container
        window.initialFirstResponder = first

        XCTAssertTrue(first.acceptsFirstResponder)
        XCTAssertTrue(window.makeFirstResponder(first))
        window.selectNextKeyView(nil)
        XCTAssertTrue(window.firstResponder === second)

        let space = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        ))
        second.keyDown(with: space)
        XCTAssertEqual(activations, ["refresh"])
    }

    func testFailurePopupRendersReadablePrimaryAction() async throws {
        let model = makeIsolatedModel(
            service: RenderFailingService.interruptedXPC,
            provider: RenderLocalUsageProvider()
        )

        await model.refreshNow(manual: true)

        XCTAssertEqual(model.statusCardTitle, "Couldn’t load quota")
        XCTAssertEqual(model.statusCardMessage, "Couldn’t communicate with a helper application.")

        let view = PopupRootView(
            model: model,
            previewReferenceDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let bitmap = try windowRenderedBitmap(for: view, width: GlassTokens.popupWidth, height: 260)
        let sample = try PixelSample(bitmap: bitmap)

        if let outputPath = ProcessInfo.processInfo.environment["CODEXEX_FAILURE_RENDER_OUTPUT"] {
            let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }

        XCTAssertLessThan(
            sample.accentBluePixels,
            50,
            "failure popup recovery actions should stay monochrome"
        )
        XCTAssertLessThan(
            sample.chromaticPixels,
            100,
            "failure popup should use only theme-neutral recovery colors"
        )

        let buttons = hostedButtonSnapshots(
            for: view,
            width: GlassTokens.popupWidth,
            height: 260
        )
        XCTAssertEqual(buttons.map(\.title).sorted(), ["Refresh", "Settings"])
        XCTAssertEqual(buttons.filter { $0.title == "Refresh" }.count, 1)
        XCTAssertEqual(
            try XCTUnwrap(buttons.map(\.width).max()),
            try XCTUnwrap(buttons.map(\.width).min()),
            accuracy: 0.5
        )
    }

    func testSignedOutPopupUsesOneRefreshAndEqualActionWidths() async throws {
        let model = makeIsolatedModel(
            service: RenderSignedOutService(),
            provider: RenderLocalUsageProvider()
        )

        await model.refreshNow(manual: true)

        let view = PopupRootView(
            model: model,
            previewReferenceDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let hostingController = NSHostingController(rootView: view)
        let fittingSize = hostingController.sizeThatFits(
            in: NSSize(width: GlassTokens.popupWidth, height: GlassTokens.popupMaxHeight)
        )
        let buttons = hostedButtonSnapshots(
            for: view,
            width: GlassTokens.popupWidth,
            height: fittingSize.height
        )
        let bitmap = try windowRenderedBitmap(
            for: view,
            width: GlassTokens.popupWidth,
            height: fittingSize.height
        )
        let sample = try PixelSample(bitmap: bitmap)

        if let outputPath = ProcessInfo.processInfo.environment["CODEXEX_SIGNED_OUT_RENDER_OUTPUT"] {
            let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }

        XCTAssertEqual(buttons.map(\.title).sorted(), ["Refresh", "Sample Data", "Settings", "Sign In"])
        XCTAssertEqual(buttons.filter { $0.title == "Refresh" }.count, 1)
        XCTAssertLessThan(sample.accentBluePixels, 50)
        XCTAssertLessThan(sample.chromaticPixels, 100)

        let widths = buttons.map(\.width)
        XCTAssertEqual(widths.count, 4)
        XCTAssertEqual(
            try XCTUnwrap(widths.max()),
            try XCTUnwrap(widths.min()),
            accuracy: 0.5
        )
    }

    func testStaleSnapshotErrorPopupRendersResetDashboard() async throws {
        let snapshot = CodexPreviewData.snapshot(now: Date(timeIntervalSince1970: 1_800_000_000))
        let service = RenderSequenceService(responses: [
            CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil),
            CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: nil, errorMessage: "server unavailable 503")
        ])
        let model = makeIsolatedModel(service: service, provider: RenderLocalUsageProvider())
        await model.refreshNow(manual: true)
        await model.refreshNow(manual: true)

        XCTAssertNotNil(model.snapshot)
        XCTAssertNotNil(model.lastError)
        let view = PopupRootView(
            model: model,
            previewReferenceDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let bitmap = try windowRenderedBitmap(
            for: view,
            width: GlassTokens.popupWidth,
            height: GlassTokens.popupMaxHeight
        )
        XCTAssertGreaterThan(try PixelSample(bitmap: bitmap).accentGreenPixels, 300)
    }

    func testPopupFiltersItsHistoryOnceForEachEvaluation() async {
        let model = makeIsolatedModel(
            service: RenderSuccessfulService(now: Date()),
            provider: RenderLocalUsageProvider()
        )
        var view = PopupRootView(model: model)
        let keepAssignedReadings = view.keepAssignedReadings
        var passes = 0
        view.keepAssignedReadings = { samples in
            passes += 1
            return keepAssignedReadings(samples)
        }

        _ = view.body
        XCTAssertEqual(passes, 0, "Without an account there is no history to filter")

        await model.refreshNow(manual: true)
        XCTAssertEqual(model.usageHistory.count, 1)
        _ = view.body
        XCTAssertEqual(passes, 1, "Both layouts share one filtered history")
        _ = view.body
        XCTAssertEqual(passes, 2)

        model.enablePreviewMode()
        _ = view.body
        XCTAssertEqual(passes, 2, "Sample data is shown as it is")

        let unassigned = CodexUsageHistorySample(capturedAt: Date(), fiveHour: nil, weekly: nil)
        let assigned = CodexUsageHistorySample(capturedAt: Date(), fiveHour: nil, weekly: nil, accountScope: "a")
        XCTAssertEqual(keepAssignedReadings([unassigned, assigned]), [assigned])
    }

    func testLivePopupFooterRendersVisibleActionRail() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let suiteName = "PopupReferenceRenderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = makeIsolatedModel(
            service: RenderSuccessfulService(now: now),
            provider: RenderLocalUsageProvider(),
            settingsStore: CodexAppSettingsStore(defaults: defaults)
        )
        model.setAppearanceMode(.dark)

        await model.refreshNow(manual: true)

        let view = PopupRootView(
            model: model,
            previewReferenceDate: now
        )
        let hostingController = NSHostingController(rootView: view)
        let fittingSize = hostingController.sizeThatFits(
            in: NSSize(width: GlassTokens.popupWidth, height: GlassTokens.popupMaxHeight)
        )
        XCTAssertLessThanOrEqual(fittingSize.height, GlassTokens.popupMaxHeight)
        XCTAssertGreaterThan(fittingSize.height, 400)
        let bitmap = try windowRenderedBitmap(for: view, width: GlassTokens.popupWidth, height: fittingSize.height)
        let sample = try PixelSample(bitmap: bitmap)

        // Both names stay available, so an existing capture command keeps working.
        for key in ["CODEXEX_FOOTER_RENDER_OUTPUT", "CODEXEX_WINDOW_FOOTER_RENDER_OUTPUT"] {
            guard let outputPath = ProcessInfo.processInfo.environment[key] else { continue }
            let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }

        XCTAssertGreaterThan(
            sample.accentGreenPixels,
            300,
            "live allowance rows should retain a visible green accent"
        )
        let buttons = hostedButtonSnapshots(for: view, width: GlassTokens.popupWidth, height: fittingSize.height)
        XCTAssertEqual(buttons.filter { $0.title == "Refresh" }.count, 1, "one refresh location")
        XCTAssertGreaterThan(buttons.first { $0.title == "Refresh" }?.width ?? 0, 0)
    }
}

private struct RenderSuccessfulService: CodexServiceClient {
    let now: Date

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(
            authMode: .chatGPT,
            snapshot: CodexPreviewData.snapshot(now: now),
            errorMessage: nil
        )
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        throw NSError(domain: "RenderSuccessfulService", code: 1)
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        throw NSError(domain: "RenderSuccessfulService", code: 2)
    }

    func signOut() async throws {
        throw NSError(domain: "RenderSuccessfulService", code: 3)
    }
}

private struct RenderFailingService: CodexServiceClient {
    /// What `CodexXPCClient` passes on when the service ends before it answers.
    static let interruptedXPC = RenderFailingService(
        domain: NSCocoaErrorDomain,
        code: CocoaError.Code.xpcConnectionInterrupted.rawValue,
        message: "Couldn’t communicate with a helper application."
    )

    let domain: String
    let code: Int
    let message: String

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        throw NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        throw NSError(domain: "RenderFailingService", code: 2)
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        throw NSError(domain: "RenderFailingService", code: 3)
    }

    func signOut() async throws {
        throw NSError(domain: "RenderFailingService", code: 4)
    }
}

private struct RenderSignedOutService: CodexServiceClient {
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(
            authMode: nil,
            snapshot: nil,
            errorMessage: "Not signed in. Use the button below."
        )
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        throw NSError(domain: "RenderSignedOutService", code: 1)
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        throw NSError(domain: "RenderSignedOutService", code: 2)
    }

    func signOut() async throws {
        throw NSError(domain: "RenderSignedOutService", code: 3)
    }
}

private struct RenderLocalUsageProvider: CodexLocalUsageProviding {
    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult {
        .unavailable("Local usage unavailable in render test.")
    }
}

private actor RenderSequenceService: CodexServiceClient {
    private var responses: [CodexServiceSnapshotResponse]

    init(responses: [CodexServiceSnapshotResponse]) {
        self.responses = responses
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        responses.removeFirst()
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw RenderUnusedCall() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw RenderUnusedCall() }
    func signOut() async throws { throw RenderUnusedCall() }
}

private struct RenderUnusedCall: Error {}

@MainActor
private func windowRenderedBitmap<Content: View>(
    for view: Content,
    width: CGFloat,
    height: CGFloat
) throws -> NSBitmapImageRep {
    let hostingView = NSHostingView(
        rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor))
    )
    hostingView.frame = NSRect(x: 0, y: 0, width: width, height: height)

    let panel = NSPanel(
        contentRect: hostingView.frame,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    panel.isReleasedWhenClosed = false
    panel.contentView = hostingView
    panel.orderFrontRegardless()
    defer {
        panel.orderOut(nil)
        panel.contentView = nil
    }

    hostingView.layoutSubtreeIfNeeded()
    panel.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))

    let bitmap = try XCTUnwrap(hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds))
    hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
    return bitmap
}

private struct HostedButtonSnapshot {
    let title: String
    let width: CGFloat
}

@MainActor
private func hostedButtonSnapshots<Content: View>(
    for view: Content,
    width: CGFloat,
    height: CGFloat
) -> [HostedButtonSnapshot] {
    let hostingView = NSHostingView(
        rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor))
    )
    hostingView.frame = NSRect(x: 0, y: 0, width: width, height: height)

    let panel = NSPanel(
        contentRect: hostingView.frame,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    panel.isReleasedWhenClosed = false
    panel.contentView = hostingView
    panel.orderFrontRegardless()
    defer {
        panel.orderOut(nil)
        panel.contentView = nil
    }

    hostingView.layoutSubtreeIfNeeded()
    panel.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))

    return popupButtonControls(in: hostingView).map {
        HostedButtonSnapshot(title: $0.controlTitle, width: $0.bounds.width)
    }
}

@MainActor
private func popupButtonControls(in view: NSView) -> [PopupAppKitButtonControl] {
    let current = (view as? PopupAppKitButtonControl).map { [$0] } ?? []
    return current + view.subviews.flatMap(popupButtonControls(in:))
}

/// Counts the coloured pixels of a picture. It draws the picture once into memory with a known layout,
/// because asking AppKit for the colour of each pixel takes seconds for each million of them.
private struct PixelSample {
    let accentBluePixels: Int
    let accentGreenPixels: Int
    let chromaticPixels: Int

    init(bitmap: NSBitmapImageRep) throws {
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let image = try XCTUnwrap(bitmap.cgImage)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var accentBlue = 0
        var accentGreen = 0
        var chromatic = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let red = Double(bytes[offset]) / 255
            let green = Double(bytes[offset + 1]) / 255
            let blue = Double(bytes[offset + 2]) / 255
            if blue > 0.65 && red < 0.45 && green < 0.78 && blue - red > 0.25 { accentBlue += 1 }
            if green > 0.55 && green - red > 0.15 && green - blue > 0.05 { accentGreen += 1 }
            let highestChannel = max(red, green, blue)
            if highestChannel > 0.20, highestChannel - min(red, green, blue) > 0.12 { chromatic += 1 }
        }
        accentBluePixels = accentBlue
        accentGreenPixels = accentGreen
        chromaticPixels = chromatic
    }
}
