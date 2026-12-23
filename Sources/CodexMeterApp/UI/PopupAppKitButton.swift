#if os(macOS)
import AppKit
import SwiftUI

struct PopupAppKitButton: NSViewRepresentable {
    enum Tone {
        case primary
        case secondary
    }

    let title: String
    let systemImage: String?
    let tone: Tone
    let minimumWidth: CGFloat
    let accessibilityIdentifier: String?
    let isEnabled: Bool
    /// Return presses this button. SwiftUI's `keyboardShortcut` does not reach a wrapped control.
    var isDefaultAction = false
    let action: () -> Void

    func makeNSView(context: Context) -> PopupAppKitButtonControl {
        let control = PopupAppKitButtonControl()
        update(control)
        return control
    }

    func updateNSView(_ control: PopupAppKitButtonControl, context: Context) {
        update(control)
    }

    private func update(_ control: PopupAppKitButtonControl) {
        control.actionHandler = action
        control.apply(
            PopupAppKitButtonControl.Inputs(
                title: title,
                systemImage: systemImage,
                tone: tone,
                minimumWidth: minimumWidth,
                accessibilityIdentifier: accessibilityIdentifier,
                isEnabled: isEnabled,
                isDefaultAction: isDefaultAction
            )
        )
    }
}

final class PopupAppKitButtonControl: NSButton {
    struct Inputs: Equatable {
        var title: String
        var systemImage: String?
        var tone: PopupAppKitButton.Tone
        var minimumWidth: CGFloat
        var accessibilityIdentifier: String?
        var isEnabled: Bool
        var isDefaultAction = false
    }

    var controlTitle = "" {
        didSet { title = controlTitle }
    }
    private(set) var systemImage: String?
    private(set) var tone = PopupAppKitButton.Tone.secondary
    var minimumWidth: CGFloat = 76
    var actionHandler: (() -> Void)?

    private var appliedInputs: Inputs?
    /// Counters for the work `apply` really did; unchanged inputs must leave them alone.
    private(set) var imageApplyCount = 0
    private(set) var toneApplyCount = 0
    private(set) var intrinsicSizeInvalidationCount = 0

    /// Touches the native button only for the parts of `inputs` that differ from what is applied.
    func apply(_ inputs: Inputs) {
        let previous = appliedInputs
        guard inputs != previous else { return }
        appliedInputs = inputs

        var sizeChanged = false
        if previous?.title != inputs.title {
            controlTitle = inputs.title
            setAccessibilityLabel(inputs.title)
            sizeChanged = true
        }
        if previous == nil || previous?.systemImage != inputs.systemImage {
            systemImage = inputs.systemImage
            applyImage()
            sizeChanged = true
        }
        if previous == nil || previous?.tone != inputs.tone {
            tone = inputs.tone
            applyTone()
        }
        if previous?.minimumWidth != inputs.minimumWidth {
            minimumWidth = inputs.minimumWidth
            sizeChanged = true
        }
        if previous?.isEnabled != inputs.isEnabled {
            isEnabled = inputs.isEnabled
        }
        if previous?.isDefaultAction != inputs.isDefaultAction {
            keyEquivalent = inputs.isDefaultAction ? "\r" : ""
        }
        if previous?.accessibilityIdentifier != inputs.accessibilityIdentifier {
            setAccessibilityIdentifier(inputs.accessibilityIdentifier)
        }
        if sizeChanged {
            intrinsicSizeInvalidationCount += 1
            invalidateIntrinsicContentSize()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        setButtonType(.momentaryPushIn)
        bezelStyle = .push
        controlSize = .regular
        imagePosition = .imageLeading
        imageHugsTitle = true
        lineBreakMode = .byTruncatingTail
        target = self
        action = #selector(activate)
    }

    @objc private func activate() {
        actionHandler?()
    }

    private func applyImage() {
        imageApplyCount += 1
        guard let systemImage else {
            image = nil
            imagePosition = .noImage
            return
        }
        image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        imagePosition = .imageLeading
    }

    private func applyTone() {
        toneApplyCount += 1
        switch tone {
        case .primary:
            bezelColor = NSColor(CodexTheme.prominentTint)
        case .secondary:
            bezelColor = nil
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: max(size.width, minimumWidth), height: size.height)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else {
            super.keyDown(with: event)
            return
        }
        switch event.charactersIgnoringModifiers {
        case " ", "\r", "\u{3}":
            actionHandler?()
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        actionHandler?()
        return true
    }
}
#endif
