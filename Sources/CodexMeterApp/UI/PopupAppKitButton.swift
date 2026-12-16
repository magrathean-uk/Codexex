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
        control.controlTitle = title
        control.systemImage = systemImage
        control.tone = tone
        control.minimumWidth = minimumWidth
        control.isEnabled = isEnabled
        control.actionHandler = action
        control.setAccessibilityLabel(title)
        control.setAccessibilityIdentifier(accessibilityIdentifier)
        control.invalidateIntrinsicContentSize()
    }
}

final class PopupAppKitButtonControl: NSButton {
    var controlTitle = "" {
        didSet { title = controlTitle }
    }
    var systemImage: String? {
        didSet { applyImage() }
    }
    var tone = PopupAppKitButton.Tone.secondary {
        didSet { applyTone() }
    }
    var minimumWidth: CGFloat = 76
    var actionHandler: (() -> Void)?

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
        applyTone()
    }

    @objc private func activate() {
        actionHandler?()
    }

    private func applyImage() {
        guard let systemImage else {
            image = nil
            imagePosition = .noImage
            return
        }
        image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        imagePosition = .imageLeading
    }

    private func applyTone() {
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
