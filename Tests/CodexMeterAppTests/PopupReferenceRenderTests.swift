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

    func testReferencePopupRendersNonBlackGlassFrameInLightAndDark() throws {
        setenv("CODEXEX_REFERENCE_RENDER", "1", 1)
        defer { unsetenv("CODEXEX_REFERENCE_RENDER") }

        for appearanceMode in [CodexAppearanceMode.light, .dark] {
            let suiteName = "PopupReferenceRenderTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let model = makeIsolatedModel(
                provider: RenderLocalUsageProvider(), settingsStore: CodexAppSettingsStore(defaults: defaults))
            model.setAppearanceMode(appearanceMode)
            model.enablePreviewMode()

            let view = PopupRootView(
                model: model,
                previewReferenceDate: Date(timeIntervalSince1970: 1_800_000_000)
            )
            let bitmap = try renderedBitmap(
                for: view,
                width: GlassTokens.popupWidth,
                height: GlassTokens.popupMaxHeight
            )

            XCTAssertEqual(bitmap.size.width, GlassTokens.popupWidth, accuracy: 0.5)
            XCTAssertEqual(bitmap.size.height, GlassTokens.popupMaxHeight, accuracy: 0.5)

            let sample = PixelSample(bitmap: bitmap)
            XCTAssertGreaterThan(sample.nonBlackShare, 0.50, "popup should render content in \(appearanceMode.title)")
            XCTAssertGreaterThan(
                sample.brightGlassShare,
                appearanceMode == .light ? 0.20 : 0.01,
                "popup should render readable glass/text highlights in \(appearanceMode.title)"
            )

            let outputDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("codexex-reference-popup-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: outputDirectory) }
            let pngURL = outputDirectory.appendingPathComponent(
                "codexex-reference-popup-\(appearanceMode.rawValue).png"
            )
            let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try pngData.write(to: pngURL, options: .atomic)
            XCTAssertTrue(FileManager.default.fileExists(atPath: pngURL.path))
        }
    }

    func testResetDashboardRendersPlusAndPro() throws {
        let now = Date()
        let plus = CodexPreviewData.snapshot(now: now)
        let weekly = try XCTUnwrap(plus.codexLimit?.weeklyWindow)
        let pro = CodexSnapshot(
            capturedAt: now,
            executablePath: plus.executablePath,
            account: CodexAccount(authType: "preview", email: nil, planType: "PRO"),
            limits: [
                CodexLimit(
                    id: "codex",
                    rawLimitName: "Codex",
                    bucket: .codex,
                    primary: weekly,
                    secondary: nil
                )
            ]
        )

        let proWithFiveHour = CodexSnapshot(
            capturedAt: now,
            executablePath: plus.executablePath,
            account: CodexAccount(authType: "preview", email: nil, planType: "PRO"),
            limits: plus.limits
        )

        let creditSnapshots: [(String, CodexSnapshot)] = [
            ("zero-credits", CodexCredits(hasCredits: false, unlimited: false, balance: "0")),
            ("unlimited-credits", CodexCredits(hasCredits: true, unlimited: true, balance: nil)),
        ].map { name, credits in
            (name, CodexSnapshot(
                capturedAt: now,
                executablePath: plus.executablePath,
                account: pro.account,
                limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex, primary: weekly, secondary: nil, credits: credits)]
            ))
        }

        let fixtures = [("plus", plus), ("pro-weekly-only", pro), ("pro-five-hour", proWithFiveHour)] + creditSnapshots
        for (name, snapshot) in fixtures {
            XCTAssertEqual(snapshot.showsFiveHourLimit, name == "plus" || name == "pro-five-hour")
            let suiteName = "PopupResetDashboardTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let model = makeIsolatedModel(
                provider: RenderLocalUsageProvider(), settingsStore: CodexAppSettingsStore(defaults: defaults))
            model.setAppearanceMode(.dark)

            let view = PopupResetDashboardView(model: model, snapshot: snapshot)
                .preferredColorScheme(.dark)
            let bitmap = try windowRenderedBitmap(
                for: view,
                width: GlassTokens.popupWidth,
                height: GlassTokens.popupMaxHeight
            )

            XCTAssertGreaterThan(PixelSample(bitmap: bitmap).nonBlackShare, 0.05)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            if let outputDirectory = ProcessInfo.processInfo.environment["CODEXEX_RESET_RENDER_OUTPUT"] {
                try data.write(to: URL(fileURLWithPath: outputDirectory).appendingPathComponent("codexex-mac-reset-\(name).png"), options: .atomic)
            }
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = "codexex-mac-reset-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testDesktopStoreScreenshotsRenderPlusAndPro() throws {
        let now = Date()
        let plus = CodexPreviewData.snapshot(now: now)
        let weekly = try XCTUnwrap(plus.codexLimit?.weeklyWindow)
        let pro = CodexSnapshot(
            capturedAt: now,
            executablePath: plus.executablePath,
            account: CodexAccount(authType: "preview", email: nil, planType: "PRO"),
            limits: [CodexLimit(id: "codex", rawLimitName: "Codex", bucket: .codex, primary: weekly, secondary: nil)]
        )

        for (name, snapshot) in [("plus", plus), ("pro", pro)] {
            let suiteName = "PopupDesktopStoreTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let model = makeIsolatedModel(
                provider: RenderLocalUsageProvider(), settingsStore: CodexAppSettingsStore(defaults: defaults))
            model.setAppearanceMode(.dark)
            model.setMenuBarDisplayMode(.remaining)
            model.enablePreviewMode()

            let popup = PopupResetDashboardView(model: model, snapshot: snapshot)
                .frame(width: GlassTokens.popupWidth, height: GlassTokens.popupMaxHeight)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.48), radius: 26, y: 16)
            let desktop = ZStack {
                LinearGradient(
                    colors: [Color(red: 0.18, green: 0.23, blue: 0.25), Color(red: 0.08, green: 0.11, blue: 0.13)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                popup
            }
            .frame(width: 1_440, height: 900)
            .preferredColorScheme(.dark)

            let bitmap = try windowRenderedBitmap(for: desktop, width: 1_440, height: 900)
            let scale = CGFloat(bitmap.pixelsWide) / 1_440
            XCTAssertGreaterThanOrEqual(scale, 1)
            XCTAssertEqual(bitmap.size, NSSize(width: 1_440, height: 900))
            XCTAssertEqual(CGFloat(bitmap.pixelsHigh), 900 * scale)
            XCTAssertGreaterThan(PixelSample(bitmap: bitmap).accentGreenPixels, 300)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = "codexex-mac-store-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testHistoryModeSelectorRendersCompactCurrentModeInBothAppearances() throws {
        for colorScheme in [ColorScheme.light, .dark] {
            for historyMode in PopupHistoryMode.allCases {
                let view = PopupHistoryModeSelector(historyMode: historyMode, onHistoryModeChange: { _ in })
                    .padding(10)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .preferredColorScheme(colorScheme)
                let hostingController = NSHostingController(rootView: view)
                let fittingSize = hostingController.sizeThatFits(in: NSSize(width: 220, height: 44))

                XCTAssertGreaterThanOrEqual(
                    fittingSize.width,
                    70,
                    "history mode control should reserve width for \(historyMode.title) in \(colorScheme)"
                )
                XCTAssertLessThanOrEqual(
                    fittingSize.width,
                    128,
                    "history mode control should fit as a compact menu-sized control for \(historyMode.title) in \(colorScheme)"
                )
                XCTAssertLessThanOrEqual(
                    fittingSize.height,
                    44,
                    "history mode control should keep a compact height for \(historyMode.title) in \(colorScheme)"
                )

                let bitmap = try renderedBitmap(for: view, width: 128, height: 44)
                let sample = PixelSample(bitmap: bitmap)

                XCTAssertGreaterThan(
                    sample.labelAccentBluePixels,
                    12,
                    "current history mode label should be visible for \(historyMode.title) in \(colorScheme)"
                )
                XCTAssertGreaterThan(
                    sample.accentBluePixels,
                    sample.lowerAccentBluePixels,
                    "selected history mode evidence should not be only a lower accent mark for \(historyMode.title) in \(colorScheme)"
                )
            }
        }
    }

    func testFailurePopupRendersReadablePrimaryAction() async throws {
        let model = makeIsolatedModel(
            service: RenderFailingService(),
            provider: RenderLocalUsageProvider()
        )

        await model.refreshNow(manual: true)

        XCTAssertEqual(model.statusCardTitle, "Couldn’t load quota")
        XCTAssertEqual(model.statusCardMessage, "Codexex couldn’t start its bundled helper. Reopen the app or refresh quota.")

        let view = PopupRootView(
            model: model,
            previewReferenceDate: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let bitmap = try windowRenderedBitmap(for: view, width: GlassTokens.popupWidth, height: 260)
        let sample = PixelSample(bitmap: bitmap)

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
        let sample = PixelSample(bitmap: bitmap)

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
        XCTAssertGreaterThan(PixelSample(bitmap: bitmap).accentGreenPixels, 300)
    }

    func testPreviewModePopupFitsUnder600PointsInAllHistoryModes() throws {
        for historyMode in PopupHistoryMode.allCases {
            let suiteName = "PopupReferenceRenderTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let model = makeIsolatedModel(
                provider: RenderLocalUsageProvider(), settingsStore: CodexAppSettingsStore(defaults: defaults))
            model.enablePreviewMode()
            model.setDefaultHistoryMode(historyMode)

            let view = PopupRootView(
                model: model,
                previewReferenceDate: Date(timeIntervalSince1970: 1_800_000_000)
            )
            let hostingController = NSHostingController(rootView: view)
            let fittingSize = hostingController.sizeThatFits(
                in: NSSize(width: GlassTokens.popupWidth, height: GlassTokens.popupMaxHeight)
            )

            XCTAssertLessThanOrEqual(fittingSize.height, GlassTokens.popupMaxHeight)
            XCTAssertGreaterThan(fittingSize.height, 320)
        }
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
        let sample = PixelSample(bitmap: bitmap)

        if let outputPath = ProcessInfo.processInfo.environment["CODEXEX_FOOTER_RENDER_OUTPUT"] {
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

    func testWindowHostedPopupFooterRendersVisibleActionRail() async throws {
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
        let bitmap = try windowRenderedBitmap(
            for: view,
            width: GlassTokens.popupWidth,
            height: fittingSize.height
        )
        let sample = PixelSample(bitmap: bitmap)

        if let outputPath = ProcessInfo.processInfo.environment["CODEXEX_WINDOW_FOOTER_RENDER_OUTPUT"] {
            let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try pngData.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }

        let buttons = hostedButtonSnapshots(for: view, width: GlassTokens.popupWidth, height: fittingSize.height)
        XCTAssertEqual(buttons.filter { $0.title == "Refresh" }.count, 1, "one refresh location")
        XCTAssertGreaterThan(sample.accentGreenPixels, 300, "allowance rows draw their accent")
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
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        throw NSError(
            domain: "RenderFailingService",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The file \"codexex-helper\" doesn't exist."]
        )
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
private func renderedBitmap<Content: View>(
    for view: Content,
    width: CGFloat,
    height: CGFloat
) throws -> NSBitmapImageRep {
    let renderedView = view.frame(width: width, height: height)
        .background(Color(nsColor: .windowBackgroundColor))
    let renderer = ImageRenderer(content: renderedView)
    renderer.proposedSize = ProposedViewSize(width: width, height: height)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.nsImage)
    let tiffData = try XCTUnwrap(image.tiffRepresentation)
    return try XCTUnwrap(NSBitmapImageRep(data: tiffData))
}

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

private struct PixelSample {
    let nonBlackShare: Double
    let brightGlassShare: Double
    let accentBluePixels: Int
    let accentGreenPixels: Int
    let chromaticPixels: Int
    let labelAccentBluePixels: Int
    let lowerAccentBluePixels: Int
    let footerPrimaryAccentBluePixels: Int
    let lowerAccentGreenPixels: Int
    let footerPrimaryAccentGreenPixels: Int

    init(bitmap: NSBitmapImageRep) {
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        var nonBlack = 0
        var brightGlass = 0
        var accentBlue = 0
        var accentGreen = 0
        var chromatic = 0
        var labelAccentBlue = 0
        var lowerAccentBlue = 0
        var footerPrimaryAccentBlue = 0
        var lowerAccentGreen = 0
        var footerPrimaryAccentGreen = 0
        var total = 0
        let step = 8
        let labelBandXStart = Int(Double(width) * 0.24)
        let labelBandXEnd = Int(Double(width) * 0.84)
        let labelBandYStart = Int(Double(height) * 0.32)
        let labelBandYEnd = Int(Double(height) * 0.68)
        let lowerBandStart = Int(Double(height) * 0.68)
        let footerBandXStart = Int(Double(width) * 0.65)
        let footerBandYStart = Int(Double(height) * 0.84)

        for y in 0..<height {
            for x in 0..<width {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    continue
                }
                let red = color.redComponent
                let green = color.greenComponent
                let blue = color.blueComponent

                if blue > 0.65 && red < 0.45 && green < 0.78 && blue - red > 0.25 {
                    accentBlue += 1
                    if x >= labelBandXStart,
                       x <= labelBandXEnd,
                       y >= labelBandYStart,
                       y <= labelBandYEnd {
                        labelAccentBlue += 1
                    }
                    if y >= lowerBandStart {
                        lowerAccentBlue += 1
                    }
                    if x >= footerBandXStart, y >= footerBandYStart {
                        footerPrimaryAccentBlue += 1
                    }
                }

                if green > 0.55 && green - red > 0.15 && green - blue > 0.05 {
                    accentGreen += 1
                    if y >= lowerBandStart {
                        lowerAccentGreen += 1
                    }
                    if x >= footerBandXStart, y >= footerBandYStart {
                        footerPrimaryAccentGreen += 1
                    }
                }

                let highestChannel = max(red, green, blue)
                let lowestChannel = min(red, green, blue)
                if highestChannel > 0.20, highestChannel - lowestChannel > 0.12 {
                    chromatic += 1
                }

                if y.isMultiple(of: step), x.isMultiple(of: step) {
                    total += 1
                    let brightness = (red + green + blue) / 3

                    if brightness > 0.03 {
                        nonBlack += 1
                    }
                    if brightness > 0.78 && abs(red - green) < 0.14 && abs(green - blue) < 0.18 {
                        brightGlass += 1
                    }
                }
            }
        }

        let denominator = Double(max(1, total))
        nonBlackShare = Double(nonBlack) / denominator
        brightGlassShare = Double(brightGlass) / denominator
        accentBluePixels = accentBlue
        accentGreenPixels = accentGreen
        chromaticPixels = chromatic
        labelAccentBluePixels = labelAccentBlue
        lowerAccentBluePixels = lowerAccentBlue
        footerPrimaryAccentBluePixels = footerPrimaryAccentBlue
        lowerAccentGreenPixels = lowerAccentGreen
        footerPrimaryAccentGreenPixels = footerPrimaryAccentGreen
    }
}
