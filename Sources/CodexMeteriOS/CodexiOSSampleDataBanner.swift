import SwiftUI

/// Compact marker shown wherever preview readings appear, with an obvious way back to live data.
struct CodexiOSSampleDataBanner: View {
    let onExit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Label("Sample data", systemImage: "testtube.2")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("ios.sampleData.label")
            Spacer(minLength: 8)
            Button("Leave sample data", action: onExit)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("ios.sampleData.exit")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: Capsule())
        .accessibilityElement(children: .contain)
    }
}
