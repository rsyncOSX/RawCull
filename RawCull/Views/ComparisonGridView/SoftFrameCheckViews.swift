import SwiftUI

/// Progress of the check of the burst on screen, outside the Checks menu so it can be cancelled.
struct SoftFrameCheckProgress: View {
    let state: SoftFrameButtonState?
    let cancel: () -> Void

    var body: some View {
        switch state {
        case .preparing:
            progress(Text("Loading SAM 3…"))

        case let .checking(current, total):
            progress(Text("Checking \(current) of \(total)…"))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Checking frame \(current) of \(total) for softness")

        case .cancelling:
            progress(Text("Cancelling…"), canCancel: false)

        case .ready, .modelMissing, .blocked, .checked, nil:
            EmptyView()
        }
    }

    private func progress(_ title: Text, canCancel: Bool = true) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            title
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if canCancel {
                Button(action: cancel) {
                    Label("Cancel the check", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Stop after the current frame. Measured frames are kept.")
            }
        }
        .fixedSize()
    }
}

/// Shown when a check is asked for without the model that finds the outline.
struct SoftFrameModelHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SAM 3 is needed")
                .font(.headline)
            Text("The check measures sharpness inside the subject’s outline, and the SAM 3 model finds that outline. Install it on the AI tab in Settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SettingsLink {
                Label("Open Settings", systemImage: "gear")
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}
