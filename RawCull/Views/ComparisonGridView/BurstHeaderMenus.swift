import SwiftUI

/// The burst's tools: the soft-frame check, People Ranking and the AI comments.
struct BurstChecksMenu: View {
    /// Nil when the burst has nothing to check for soft frames.
    let softFrames: SoftFrameButtonState?
    /// Nil when People Ranking does not apply to the order on screen.
    let peopleRanking: PeopleRanking?
    /// Nil when the burst has no AI comments.
    let viewComments: (() -> Void)?
    let checkSoftFrames: () -> Void
    let showNextPossiblySoft: () -> Void

    struct PeopleRanking {
        let title: String
        let isEnabled: Bool
        /// What the ranking moved, shown under the item.
        let note: String?
        let toggle: () -> Void
    }

    var body: some View {
        Menu {
            softFrameItem
            if let peopleRanking {
                Button(action: peopleRanking.toggle) {
                    Text(verbatim: peopleRanking.title)
                }
                .disabled(!peopleRanking.isEnabled)
                if let note = peopleRanking.note {
                    Text(verbatim: note)
                }
            }
            if let viewComments {
                Divider()
                Button("View AI Comments", systemImage: "sparkles", action: viewComments)
            }
        } label: {
            // The count stays readable with the menu closed.
            if case let .checked(possiblySoft) = softFrames, possiblySoft > 0 {
                Label("Checks · \(possiblySoft) possibly soft", systemImage: "checklist")
            } else {
                Label("Checks", systemImage: "checklist")
            }
        }
        .controlSize(.small)
        .fixedSize()
        .help(help)
    }

    @ViewBuilder
    private var softFrameItem: some View {
        switch softFrames {
        case .ready, .modelMissing:
            Button("Check for Soft Frames (C)", systemImage: "circle.dotted", action: checkSoftFrames)

        case let .blocked(reason):
            // A disabled menu item has no tooltip, so the reason goes in the title.
            Button {} label: {
                Text(verbatim: String(localized: "Check for Soft Frames") + " — " + reason)
            }
            .disabled(true)

        case .checked(possiblySoft: 0):
            Button("Soft Frames Checked, None Possibly Soft", systemImage: "checkmark.circle") {}
                .disabled(true)

        case .checked:
            Button("Next Possibly Soft Frame (V)", systemImage: "circle.dotted", action: showNextPossiblySoft)

        case .preparing, .checking, .cancelling, nil:
            EmptyView()
        }
    }

    private var help: String {
        String(localized: "Check this burst for soft frames, rank its people or read the AI comments")
    }
}

/// How the burst is shown: its order, the highlighted mark and the close-up source.
struct BurstDisplayMenu: View {
    /// Nil for single images, which have no burst order.
    let sortBySharpness: Binding<Bool>?
    /// The marks of the burst on screen, or nil before the burst is checked.
    let marks: [BurstFrameMarks]?
    @Binding var highlightedMark: BurstFrameMarkKind?
    /// Nil while the close-ups are hidden.
    let closeUpSource: Binding<ImageSourceSelectionState>?
    let closeUpURLs: [URL]
    @State private var raw9SupportedURLs: Set<URL> = []

    private var supportsRAW9: Bool {
        !closeUpURLs.isEmpty && Set(closeUpURLs).isSubset(of: raw9SupportedURLs)
    }

    var body: some View {
        Menu {
            if let sortBySharpness {
                Picker("Order", selection: sortBySharpness) {
                    Text("Order by Ranking").tag(false)
                    Text("Order by Sharpness").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            if let marks {
                Menu("Highlight Marks") {
                    Picker("Highlight", selection: $highlightedMark) {
                        ForEach(BurstFrameMarkKind.allCases, id: \.self) { mark in
                            Text(verbatim: "\(mark.title) (\(marks.count { $0.has(mark) }))")
                                .tag(BurstFrameMarkKind?.some(mark))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Divider()
                    Button("Reset Highlight") { highlightedMark = nil }
                        .disabled(highlightedMark == nil)
                }
            }
            if let closeUpSource {
                Picker("Close-up Source", selection: Binding(
                    get: { closeUpSource.wrappedValue.selected == .developedRAW ? ImagePreviewSource.developedRAW : .embeddedJPG },
                    set: { closeUpSource.wrappedValue.select($0) },
                )) {
                    Text("JPG").tag(ImagePreviewSource.embeddedJPG)
                    Text(supportsRAW9 ? "RAW 9" : "RAW").tag(ImagePreviewSource.developedRAW)
                }
                .pickerStyle(.menu)
            }
        } label: {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: "slider.horizontal.3")
            }
        }
        .controlSize(.small)
        .fixedSize()
        .help("Order of the frames, highlighted marks and the close-up source")
        .task(id: closeUpURLs) {
            raw9SupportedURLs = []
            var supported: Set<URL> = []
            for url in Set(closeUpURLs) {
                if await RAW9Support.isSupported(for: url) {
                    supported.insert(url)
                }
                guard !Task.isCancelled else { return }
            }
            raw9SupportedURLs = supported
        }
    }

    /// Names what differs from the usual view, so it isn't hidden in the menu.
    private var title: String {
        var parts = [String(localized: "Display")]
        if sortBySharpness?.wrappedValue == true {
            parts.append(String(localized: "Sharpness"))
        }
        if marks != nil, let highlightedMark {
            parts.append(highlightedMark.title)
        }
        return parts.joined(separator: " · ")
    }
}
