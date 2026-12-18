#if os(macOS)
import SwiftUI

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

struct CodexDeviceCodeCallout: View {
    let code: String
    var message: String? = nil
    var isCancelling = false
    let openSafari: () -> Void
    let copyCode: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Device code")
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)

            GroupBox {
                Text(code)
                    .font(.system(.title, design: .monospaced).weight(.bold))
                    .minimumScaleFactor(0.78)
                    .lineLimit(1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let message, message.isEmpty == false {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("Open", action: openSafari)
                    .buttonStyle(.borderedProminent)
                    .tint(CodexTheme.prominentTint)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isCancelling)
                Button("Copy", action: copyCode)
                    .buttonStyle(.bordered)
                    .disabled(isCancelling)

                Spacer(minLength: 0)

                Button(isCancelling ? "Cancelling…" : "Cancel", action: cancel)
                    .buttonStyle(.bordered)
                    .disabled(isCancelling)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
