import SwiftUI

/// Picks which mark from the soft-frame check is drawn in color in the filmstrip.
struct BurstMarkHighlightMenu: View {
    /// The marks of the burst on screen, for the counts.
    let marks: [BurstFrameMarks]
    /// Shows symbols instead of titles in a narrow window.
    let isCompact: Bool
    @Binding var selection: BurstFrameMarkKind?

    var body: some View {
        Menu {
            Picker("Highlight", selection: $selection) {
                ForEach(BurstFrameMarkKind.allCases, id: \.self) { mark in
                    Text(verbatim: "\(mark.title) (\(marks.count { $0.has(mark) }))")
                        .tag(BurstFrameMarkKind?.some(mark))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Reset Highlight") { selection = nil }
                .disabled(selection == nil)
        } label: {
            if isCompact {
                Label("Highlight", systemImage: "highlighter").labelStyle(.iconOnly)
            } else {
                Label(selection?.title ?? String(localized: "Highlight"), systemImage: "highlighter")
            }
        }
        .controlSize(.small)
        .fixedSize()
        .help("Color one kind of mark on the thumbnails below.")
        .accessibilityValue(selection?.title ?? "")
    }
}

/// Checks the burst on screen for soft frames, then says how many there are.
struct SoftFrameCheckButton: View {
    let state: SoftFrameButtonState
    /// Shows symbols instead of titles in a narrow window.
    let isCompact: Bool
    @Binding var showsModelHelp: Bool
    let check: () -> Void
    let cancel: () -> Void
    let showNext: () -> Void

    var body: some View {
        content
            .controlSize(.small)
            .fixedSize()
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .ready:
            checkButton
                .help("Find frames that may be soft, by measuring inside the subject’s outline. Nothing is rated or moved. (C)")

        case .modelMissing:
            checkButton
                .help("Needs the SAM 3 model.")
                .popover(isPresented: $showsModelHelp, arrowEdge: .bottom) { modelHelp }

        case let .blocked(reason):
            checkButton
                .disabled(true)
                .help(reason)

        case .preparing:
            progress(isCompact ? Text(verbatim: "…") : Text("Loading SAM 3…"))

        case let .checking(current, total):
            progress(isCompact ? Text(verbatim: "\(current)/\(total)") : Text("Checking \(current) of \(total)…"))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Checking frame \(current) of \(total) for softness")

        case .cancelling:
            progress(isCompact ? Text(verbatim: "…") : Text("Cancelling…"), canCancel: false)

        case .checked(possiblySoft: 0):
            label("Checked", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
                .help("No frame in this burst looks soft compared with its sharpest.")
                .accessibilityLabel("Checked, no possibly soft frames")

        case let .checked(possiblySoft):
            Button(action: showNext) {
                if isCompact {
                    Label("\(possiblySoft)", systemImage: "circle.dotted")
                } else {
                    Label("Checked · \(possiblySoft) possibly soft", systemImage: "circle.dotted")
                }
            }
            .help("Go to the next possibly soft frame (V)")
            .accessibilityLabel("Checked, \(possiblySoft) possibly soft. Go to the next one")
        }
    }

    private var checkButton: some View {
        Button(action: check) {
            label("Check for Soft Frames", systemImage: "circle.dotted")
        }
    }

    @ViewBuilder
    private func label(_ title: LocalizedStringKey, systemImage: String) -> some View {
        if isCompact {
            Label(title, systemImage: systemImage).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: systemImage)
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
    }

    private var modelHelp: some View {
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
