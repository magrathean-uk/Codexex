#if os(macOS)
import SwiftUI
import CodexMeterCore

enum CodexStateBadgeKind: Equatable {
    case live
    case preview
    case waiting
    case signedOut
    case stale
    case error

    var title: String {
        switch self {
        case .live: return "Live"
        case .preview: return "Preview"
        case .waiting: return "Waiting"
        case .signedOut: return "Signed Out"
        case .stale: return "Stale"
        case .error: return "Issue"
        }
    }

    var systemImage: String {
        switch self {
        case .live: return "checkmark.circle.fill"
        case .preview: return "wand.and.stars"
        case .waiting: return "clock.fill"
        case .signedOut: return "person.crop.circle.badge.xmark"
        case .stale: return "clock.badge.exclamationmark.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .live: return .green
        case .preview: return .teal
        case .waiting: return .orange
        case .signedOut: return .secondary
        case .stale: return .orange
        case .error: return .red
        }
    }
}

struct CodexStateBadge: View {
    let kind: CodexStateBadgeKind
    var monochrome = false

    var body: some View {
        Label(kind.title, systemImage: kind.systemImage)
            .font(.caption.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(monochrome ? Color.primary : kind.tint)
            .accessibilityLabel(kind.title)
    }
}

/// The one Mac approval group, shared by Welcome, the popup and Settings: the code stays
/// selectable at all times (also while checking), the actions come before any message so a long
/// error cannot push them out of view, and there is a single Cancel.
struct CodexDeviceCodeCallout: View {
    let code: String
    var message: String? = nil
    var isChecking = false
    var isCancelling = false
    var canOpenBrowser = true
    var canCheck = true
    let openBrowser: () -> Void
    /// Returns whether the code was copied.
    let copyCode: () -> Bool
    let checkStatus: () -> Void
    let cancel: () -> Void
    /// The result of the last attempt, for the two seconds in which the button shows it.
    @State private var didCopy: Bool?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(code)
                    .font(.system(.title, design: .monospaced).weight(.bold))
                    .minimumScaleFactor(0.78)
                    .lineLimit(1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Device code")
                    .accessibilityValue(code)

                // Stays on screen when a message that names the address is replaced.
                Text(verbatim: "auth.openai.com/codex/device")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    Button(CodexSignInApprovalAction.openBrowser.title, action: openBrowser)
                        .buttonStyle(.borderedProminent)
                        .tint(CodexTheme.prominentTint)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isCancelling || canOpenBrowser == false)
                    Button {
                        didCopy = copyCode()
                    } label: {
                        switch didCopy {
                        case true?: Label("Copied", systemImage: "checkmark")
                        case false?: Label("Not copied", systemImage: "exclamationmark.triangle")
                        case nil: Label(CodexSignInApprovalOutcome.copyTitle, systemImage: "doc.on.doc")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isCancelling)
                    .task(id: didCopy) {
                        guard didCopy != nil else { return }
                        // Another result cancels this wait and starts its own.
                        guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
                        didCopy = nil
                    }
                }

                HStack(spacing: 8) {
                    Button(isChecking ? "Checking…" : CodexSignInApprovalAction.checkStatus.title, action: checkStatus)
                        .buttonStyle(.bordered)
                        .disabled(isCancelling || isChecking || canCheck == false)
                    Spacer(minLength: 0)
                    Button(
                        isCancelling ? "Cancelling…" : CodexSignInApprovalOutcome.cancelTitle,
                        action: cancel
                    )
                    .buttonStyle(.bordered)
                    .disabled(isCancelling)
                }

                if let message, message.isEmpty == false {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } label: {
            Label("Device code", systemImage: "key")
                .font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
