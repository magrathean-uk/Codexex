#if os(macOS)
import AppKit
import Observation
import SwiftUI

@MainActor
final class CodexStatusItemController: NSObject {
    private let model: CodexMenuBarModel
    private let openSettingsAction: () -> Void
    private let popupOpened: () -> Void
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let menu = NSMenu()
    private let refreshMenuItem = NSMenuItem(title: "Refresh now", action: #selector(refreshNow), keyEquivalent: "")
    private let leavePreviewMenuItem = NSMenuItem(title: CodexStatusItemController.leaveSampleDataTitle, action: #selector(leavePreviewFromMenu), keyEquivalent: "")
    private var hostingController: NSHostingController<PopupRootView>?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var lastStatusState: CodexStatusItemViewState?
    private var lastChromeAppearance: CodexAppearanceMode?
    private var statusUpdateScheduled = false
    private var popupUpdateScheduled = false
    private var timedStatusUpdate: Task<Void, Never>?
    private var maxHeightForFit = GlassTokens.popupMaxHeight
    private lazy var fitCoordinator = CodexPopupFitCoordinator<CodexPopupSizingState>(
        isShown: { [weak self] in self?.popover.isShown ?? false },
        currentState: { [weak self] in
            guard let self else { return CodexPopupSizingState.placeholder }
            return CodexPopupSizingState(model: self.model, maxHeight: self.maxHeight(anchorFrame: self.anchorFrame))
        },
        performFit: { [weak self] forPresentation in
            self?.fitPopover(forPresentation: forPresentation)
        }
    )

    init(model: CodexMenuBarModel, openSettings: @escaping () -> Void, popupOpened: @escaping () -> Void) {
        self.model = model
        self.openSettingsAction = openSettings
        self.popupOpened = popupOpened
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureStatusItem()
        configurePopover()
        configureMenu()
        observeAppActivation()
        observeStatus()
        observePopup()
        updateTitle()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp, .otherMouseUp])
    }

    private func configurePopover() {
        popover.behavior = .transient
        let hostingController = NSHostingController(
            rootView: PopupRootView(
                model: model,
                onOpenSettings: { [weak self] in
                    self?.openSettings()
                },
                onContentSizeChange: { [weak self] in
                    self?.fitCoordinator.contentSizeChanged()
                }
            )
        )
        self.hostingController = hostingController
        popover.contentViewController = hostingController
        // No fitting here: the host is sized when the popup opens.
    }

    private func configureMenu() {
        let refresh = refreshMenuItem
        let settings = NSMenuItem(title: "Settings", action: #selector(openSettingsMenu), keyEquivalent: "")
        let quit = NSMenuItem(title: "Quit Codexex", action: #selector(quitApp), keyEquivalent: "")

        refresh.target = self
        settings.target = self
        quit.target = self
        leavePreviewMenuItem.target = self
        leavePreviewMenuItem.isHidden = true
        menu.delegate = self

        menu.addItem(leavePreviewMenuItem)
        menu.addItem(refresh)
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(quit)
    }

    @objc private func handleClick(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        guard let event = NSApp.currentEvent else {
            togglePopover(button)
            return
        }

        switch event.type {
        case .rightMouseUp, .otherMouseUp:
            popover.performClose(nil)
            NSMenu.popUpContextMenu(menu, with: event, for: button)
        default:
            togglePopover(button)
        }
    }

    static let leaveSampleDataTitle = "Leave Sample Data"

    /// Titles for the status menu: sample data is named so it cannot be mistaken for a live reading.
    static func refreshMenuTitle(previewEnabled: Bool) -> String {
        previewEnabled ? "Refresh (sample data)" : "Refresh now"
    }

    @objc private func leavePreviewFromMenu() {
        model.disablePreviewMode()
    }

    @objc private func refreshNow() {
        Task { @MainActor in
            await model.refreshNow(manual: true)
        }
    }

    @objc private func openSettingsMenu() {
        openSettings()
    }

    private func openSettings() {
        closePopup()
        openSettingsAction()
    }

    /// Closes the transient popup. Settings has its own window and never keeps the popup open.
    func closePopup() {
        guard popover.isShown else { return }
        closePopoverFromMonitor()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func togglePopover(_ button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(button)
            stopEventMonitor()
        } else {
            presentPopover(from: button)
            startEventMonitor()
        }
    }

    private func presentPopover(from button: NSStatusBarButton) {
        fitCoordinator.willPresent()
        showPopover(from: button)
        popupOpened()
    }

    private func showPopover(from button: NSStatusBarButton) {
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Return and Escape reach the popup while the app in front stays active.
        popover.contentViewController?.view.window?.makeKey()
        stylePopoverChrome(force: true)
        clampPopoverToVisibleFrame(anchorFrame: CodexPopoverSizing.anchorFrameOnScreen(for: button))
        DispatchQueue.main.async { [weak self, weak button] in
            guard let self, let button else { return }
            self.stylePopoverChrome(force: true)
            self.clampPopoverToVisibleFrame(anchorFrame: CodexPopoverSizing.anchorFrameOnScreen(for: button))
        }
    }

    private func stylePopoverChrome(force: Bool = false) {
        guard let window = popover.contentViewController?.view.window else { return }
        guard force || lastChromeAppearance != model.appearanceMode else { return }
        lastChromeAppearance = model.appearanceMode
        let appearance = popoverAppearance
        popover.appearance = appearance
        window.appearance = appearance
        window.contentView?.appearance = appearance
        hostingController?.view.appearance = appearance
        // NSPopover draws its own system material; only the chosen appearance is applied here.
    }

    private var popoverAppearance: NSAppearance? {
        switch model.appearanceMode {
        case .system:
            return nil
        case .light:
            return NSAppearance(named: .aqua)
        case .dark:
            return NSAppearance(named: .darkAqua)
        }
    }


    private func startEventMonitor() {
        stopEventMonitor()
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.closePopoverFromMonitor()
            }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            guard self.shouldClosePopover(for: event) else { return event }
            self.closePopoverFromMonitor()
            return event
        }
    }

    private func stopEventMonitor() {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func observeAppActivation() {
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.closePopoverFromMonitor()
            }
        }
    }

    private func shouldClosePopover(for event: NSEvent) -> Bool {
        guard popover.isShown else { return false }

        if event.window == statusItem.button?.window {
            return false
        }

        if event.window == hostingController?.view.window {
            return false
        }

        return true
    }

    private func closePopoverFromMonitor() {
        popover.performClose(nil)
        stopEventMonitor()
    }

    /// Menu item inputs only. A history append or an indexing step never reaches the popup from here.
    private func observeStatus() {
        withObservationTracking {
            trackStatusState()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.scheduleStatusUpdate()
                self?.observeStatus()
            }
        }
    }

    /// Popup inputs. While the popup is closed this only marks it stale; nothing is laid out.
    private func observePopup() {
        withObservationTracking {
            trackPopupState()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.schedulePopupUpdate()
                self?.observePopup()
            }
        }
    }

    private func scheduleStatusUpdate() {
        guard statusUpdateScheduled == false else { return }
        statusUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusUpdateScheduled = false
            self.updateTitle()
        }
    }

    private func schedulePopupUpdate() {
        guard popupUpdateScheduled == false else { return }
        popupUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.popupUpdateScheduled = false
            self.fitCoordinator.modelChanged()
            if self.popover.isShown {
                self.stylePopoverChrome()
            }
        }
    }

    private func trackStatusState() {
        _ = model.apiMonitor.unofficialBalanceEnabled
        _ = model.apiMonitor.hasKey
        _ = model.apiMonitor.balance
        _ = model.apiMonitor.balanceError
        _ = model.apiMonitor.error
        _ = model.apiMonitor.isValidated
        _ = model.apiMonitor.keyKind
        _ = model.apiMonitor.isRefreshing
        _ = model.snapshot
        _ = model.usageInsights
        _ = model.localIntelligenceSummary
        _ = model.isRefreshing
        _ = model.lastError
        _ = model.popupSummary
        _ = model.isSignedIn
        _ = model.hasResolvedAuthState
        _ = model.lastUpdatedAt
        _ = model.previewModeEnabled
        _ = model.showWeeklyInMenubar
        _ = model.menuBarDisplayMode
        _ = model.shouldDimStatusItem
        _ = model.staleDeadlineReached
        _ = model.refreshIntervalSeconds
    }

    private func trackPopupState() {
        _ = model.apiMonitor.hasKey
        _ = model.apiMonitor.balance
        _ = model.apiMonitor.error
        _ = model.snapshot
        _ = model.localUsageSummary
        _ = model.localUsageLoadState
        _ = model.lastError
        _ = model.popupSummary
        _ = model.isCurrentSummarySnoozed
        _ = model.isSigningIn
        _ = model.isSigningOut
        _ = model.isSignedIn
        _ = model.hasResolvedAuthState
        _ = model.authDeviceCode
        _ = model.authStatusMessage
        _ = model.previewModeEnabled
        _ = model.appearanceMode
        _ = model.usageHistory
        _ = model.usageHistoryFailure
        _ = model.diagnosticsStatusMessage
    }

    private var anchorFrame: CGRect? {
        statusItem.button.flatMap(CodexPopoverSizing.anchorFrameOnScreen(for:))
    }

    private func maxHeight(anchorFrame: CGRect?) -> CGFloat {
        CodexPopoverSizing.maxHeight(anchorFrame: anchorFrame, screen: statusItem.button?.window?.screen)
    }

    /// Fits the host to its content. Only reached while the popup is open or opening.
    private func fitPopover(forPresentation: Bool) {
        guard let hostingController else { return }
        let anchorFrame = self.anchorFrame
        let maxHeight = self.maxHeight(anchorFrame: anchorFrame)
        if maxHeight != maxHeightForFit {
            maxHeightForFit = maxHeight
            hostingController.rootView.availableHeight = maxHeight
        }
        let isShown = popover.isShown
        if isShown { hostingController.view.layoutSubtreeIfNeeded() }
        let fittingSize = hostingController.sizeThatFits(
            in: NSSize(width: GlassTokens.popupWidth, height: maxHeight)
        )
        let height = CodexPopoverSizing.height(fittingHeight: fittingSize.height, maxHeight: maxHeight)
        let newSize = NSSize(width: GlassTokens.popupWidth, height: height)
        guard newSize != popover.contentSize else { return }
        popover.contentSize = newSize
        guard isShown else { return }
        // The second positioning pass is kept because AppKit only has the final frame after layout.
        hostingController.view.window?.displayIfNeeded()
        clampPopoverToVisibleFrame(anchorFrame: anchorFrame)
    }

    private func clampPopoverToVisibleFrame(anchorFrame: CGRect?) {
        guard let window = popover.contentViewController?.view.window else { return }
        let screen = CodexPopoverSizing.screenContaining(anchorFrame) ?? window.screen ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else { return }

        let frame = CodexPopoverSizing.clampedFrame(window.frame, to: visibleFrame)
        if frame != window.frame {
            window.setFrame(frame, display: true)
        }
    }

    private func updateTitle() {
        let state = CodexStatusItemViewState(model: model)
        scheduleTimedStatusUpdate(at: state.nextTimedUpdate)
        guard state != lastStatusState else { return }
        let previous = lastStatusState
        lastStatusState = state
        guard let button = statusItem.button else { return }
        if previous?.title != state.title {
            button.attributedTitle = NSAttributedString(string: state.title, attributes: StatusBarLabel.titleAttributes())
        }
        if previous?.tooltip != state.tooltip {
            button.toolTip = state.tooltip
        }
        if previous == nil {
            button.setAccessibilityLabel("Codexex usage")
            button.setAccessibilityHelp("Opens Codexex usage details")
            button.imagePosition = .imageLeading
        }
        button.setAccessibilityValue(state.accessibilityValue)
        if previous == nil
            || previous?.hasError != state.hasError
            || previous?.isStale != state.isStale
            || previous?.severity != state.severity {
            button.image = StatusBarLabel.menuBarImage(
                hasError: state.hasError,
                isStale: state.isStale,
                severity: state.severity
            )
        }
        button.alphaValue = state.shouldDim ? 0.55 : 1
    }

    /// Runs only while the title counts down to a reset or an API balance can still go out of date.
    private func scheduleTimedStatusUpdate(at date: Date?) {
        timedStatusUpdate?.cancel()
        timedStatusUpdate = nil
        guard let date else { return }
        timedStatusUpdate = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow)))
            } catch {
                return
            }
            self?.updateTitle()
        }
    }
}

enum CodexPopoverSizing {
    static func maxHeight(anchorFrame: CGRect?, screen: NSScreen?) -> CGFloat {
        let targetScreen = screenContaining(anchorFrame) ?? screen ?? NSScreen.main
        return maxHeight(anchorFrame: anchorFrame, visibleFrame: targetScreen?.visibleFrame)
    }

    /// Pure form of the height limit: the popup cap, the screen's visible height less the margin,
    /// and the room above or below the anchor, whichever is tightest.
    static func maxHeight(anchorFrame: CGRect?, visibleFrame: CGRect?) -> CGFloat {
        guard let visibleFrame else {
            return GlassTokens.popupMaxHeight
        }

        let screenSafeHeight = max(0, visibleFrame.height - GlassTokens.popupScreenMargin)
        let anchoredHeight: CGFloat
        if let anchorFrame {
            let belowAnchor = max(0, anchorFrame.minY - visibleFrame.minY - GlassTokens.popupScreenMargin)
            let aboveAnchor = max(0, visibleFrame.maxY - anchorFrame.maxY - GlassTokens.popupScreenMargin)
            anchoredHeight = max(belowAnchor, aboveAnchor)
        } else {
            anchoredHeight = screenSafeHeight
        }

        let availableHeight = max(0, min(screenSafeHeight, anchoredHeight))
        return clampedPreferredHeight(forAvailableHeight: availableHeight)
    }

    static func height(fittingHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        min(ceil(fittingHeight), maxHeight)
    }

    /// The popup never exceeds the room that really exists, however small: content that does not
    /// fit scrolls. Raising a short screen to the nominal minimum would push the popup off it.
    static func clampedPreferredHeight(forAvailableHeight availableHeight: CGFloat) -> CGFloat {
        min(GlassTokens.popupMaxHeight, max(0, availableHeight))
    }

    /// Measured height of the footer and the sample data banner. The banner's last height is still
    /// known after it has left, so it counts only while the banner is on screen.
    static func fixedChromeHeight(footerHeight: CGFloat, bannerHeight: CGFloat, showsBanner: Bool) -> CGFloat {
        let footer = footerHeight > 0 ? footerHeight : GlassTokens.popupFooterReservedHeight
        return showsBanner ? footer + bannerHeight : footer
    }

    /// Height for the scrolling body once the measured fixed controls (footer, banner) are
    /// taken from the real available height. Never negative and never below a usable strip.
    static func scrollBodyHeight(availableHeight: CGFloat, fixedChromeHeight: CGFloat) -> CGFloat {
        let remaining = availableHeight - fixedChromeHeight
        return max(remaining, min(GlassTokens.popupMinimumScrollHeight, max(0, availableHeight)))
    }

    /// Moves a frame inside the visible frame of the screen that holds the anchor, keeping the
    /// edge inset on a secondary display as well.
    static func clampedFrame(_ frame: CGRect, to visibleFrame: CGRect, inset: CGFloat = GlassTokens.popupScreenEdgeInset) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: inset, dy: inset)
        var frame = frame
        if frame.maxY > bounds.maxY { frame.origin.y = bounds.maxY - frame.height }
        if frame.minY < bounds.minY { frame.origin.y = bounds.minY }
        if frame.maxX > bounds.maxX { frame.origin.x = bounds.maxX - frame.width }
        if frame.minX < bounds.minX { frame.origin.x = bounds.minX }
        return frame
    }

    @MainActor
    static func anchorFrameOnScreen(for button: NSStatusBarButton) -> CGRect? {
        guard let window = button.window else { return nil }
        let rectInWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    static func screenContaining(_ anchorFrame: CGRect?) -> NSScreen? {
        guard let anchorFrame else { return nil }
        let anchorCenter = CGPoint(x: anchorFrame.midX, y: anchorFrame.midY)
        return NSScreen.screens.first { screen in
            screen.frame.contains(anchorCenter)
        }
    }
}

extension CodexStatusItemController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        let preview = model.previewModeEnabled
        leavePreviewMenuItem.isHidden = !preview
        refreshMenuItem.title = Self.refreshMenuTitle(previewEnabled: preview)
    }
}
#endif
