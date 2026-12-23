#if os(macOS)
import AppKit
import SwiftUI

/// The licence notices of the open-source code in the app, from the bundled text file.
struct ThirdPartyNoticesView: View {
    static let fileURL = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
    static let missingMessage = "The notices are missing from this copy of Codexex."

    private enum Content {
        case loading
        case text(String)
        case missing
    }

    @Environment(\.dismiss) private var dismiss
    @State private var content = Content.loading

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch content {
                case .loading:
                    ProgressView()
                case .text(let text):
                    ReadOnlyTextView(text: text)
                case .missing:
                    Text(Self.missingMessage)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text("Open-source notices")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 680, height: 480)
        .task { content = await Self.load() }
    }

    /// The file has about a megabyte, so it is read off the main actor.
    private static func load() async -> Content {
        guard let fileURL else { return .missing }
        let text = await Task.detached(priority: .userInitiated) {
            try? String(contentsOf: fileURL, encoding: .utf8)
        }.value
        guard let text else { return .missing }
        return .text(text)
    }
}

/// AppKit lays out only the visible part of a long text, which SwiftUI's `Text` does not.
private struct ReadOnlyTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.textColor = .textColor
            textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            textView.textContainerInset = NSSize(width: 12, height: 12)
            textView.string = text
            textView.setAccessibilityLabel("Open-source notices")
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {}
}
#endif
