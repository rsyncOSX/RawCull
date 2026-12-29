import RawCullCore
import SwiftUI

enum BurstMapSettings {
    /// View > Show Burst Map, shared by Burst Review and AI Assessment.
    static let showsMapKey = "showBurstMap"
}

/// One burst on the burst map: its number in the burst list, review state,
/// and the AI assessment of it, if there is one.
struct BurstMapItem: Identifiable, Equatable {
    enum State: Equatable {
        case open
        case reviewed
        case deferred
    }

    let id: Int
    let number: Int
    let state: State
    let assessmentID: UUID?
}

/// Which view the map is drawn in. In AI Assessment only bursts with an
/// assessment can be picked; the rest are greyed out.
enum BurstMapMode {
    case bursts
    case assessments
}

@MainActor
enum BurstMapModel {
    /// Every burst with two or more frames in the active scope, in burst list order.
    static func items(
        burstWorkflow: BurstWorkflowController,
        burstGroups: [BurstGroup],
        catalogFiles: CatalogWorkspace,
        catalog: URL?,
        assessments: [AIAssessmentEntry],
    ) -> [BurstMapItem] {
        let assessmentByGroup = assessmentIDs(
            burstWorkflow: burstWorkflow, catalogFiles: catalogFiles, catalog: catalog, assessments: assessments,
        )
        let numbers = Dictionary(
            burstGroups.enumerated().map { ($1.id, $0 + 1) },
            uniquingKeysWith: { first, _ in first },
        )
        return burstWorkflow.burstGroupsInActiveCatalogScope
            .filter { $0.fileIDs.count > 1 }
            .map { group in
                BurstMapItem(
                    id: group.id,
                    number: numbers[group.id] ?? group.id + 1,
                    state: state(burstWorkflow.burstGroupReviewState(groupID: group.id)),
                    assessmentID: assessmentByGroup[group.id],
                )
            }
    }

    static func state(_ reviewState: BurstReviewState) -> BurstMapItem.State {
        switch reviewState {
        case .reviewed, .decisionApplied, .manualWinnerOverride: .reviewed
        case .deferred: .deferred
        case .none, .algorithmReviewed, .needsReview: .open
        }
    }

    /// The first assessment of each burst in the open catalog.
    private static func assessmentIDs(
        burstWorkflow: BurstWorkflowController,
        catalogFiles: CatalogWorkspace,
        catalog: URL?,
        assessments: [AIAssessmentEntry],
    ) -> [Int: UUID] {
        guard let catalog, !assessments.isEmpty else { return [:] }
        var result: [Int: UUID] = [:]
        for entry in assessments {
            // The catalog's URL index; building a dictionary here standardized
            // every catalog file URL each time the map was drawn.
            let entryFiles = entry.frames.compactMap {
                catalogFiles.file(atStandardizedURL: catalog.appendingPathComponent($0.source.relativePath))
            }
            guard entry.matches(files: entryFiles, catalog: catalog),
                  let groupID = burstWorkflow.burstGroupID(exactly: entryFiles),
                  result[groupID] == nil
            else { continue }
            result[groupID] = entry.id
        }
        return result
    }

    /// The range of `items` the map shows: at most `size` bursts, centred on
    /// the current one where the ends allow.
    nonisolated static func window(count: Int, currentIndex: Int?, size: Int) -> Range<Int> {
        guard count > size else { return 0 ..< count }
        let center = currentIndex ?? 0
        let start = min(max(0, center - size / 2), count - size)
        return start ..< start + size
    }
}

/// A row of ticks, one per burst, showing where you are and what is reviewed.
/// Shows a window of bursts around the current one; click it for all bursts.
struct BurstMapBar: View {
    static let windowSize = 60

    let items: [BurstMapItem]
    let currentID: Int?
    let mode: BurstMapMode
    let select: (BurstMapItem) -> Void
    @Binding var showsOverview: Bool

    private var currentIndex: Int? {
        items.firstIndex { $0.id == currentID }
    }

    var body: some View {
        let window = BurstMapModel.window(count: items.count, currentIndex: currentIndex, size: Self.windowSize)
        HStack(spacing: 8) {
            Text(position)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if window.lowerBound > 0 {
                moreButton(window.lowerBound, leading: true)
            }
            HStack(spacing: 2) {
                ForEach(items[window]) { item in
                    tick(item)
                }
            }
            if window.upperBound < items.count {
                moreButton(items.count - window.upperBound, leading: false)
            }
            Button {
                showsOverview.toggle()
            } label: {
                Image(systemName: showsOverview ? "chevron.down" : "square.grid.3x3")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(showsOverview ? "Hide all bursts" : "Show all bursts")
        }
        .font(.caption)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Burst map")
    }

    private var position: String {
        guard let currentIndex else { return String(localized: "\(items.count) bursts") }
        let base = String(localized: "\(currentIndex + 1) / \(items.count)")
        guard mode == .assessments else { return base }
        let assessed = items.count(where: { $0.assessmentID != nil })
        return base + String(localized: " · \(assessed) assessed")
    }

    private func moreButton(_ count: Int, leading: Bool) -> some View {
        Button {
            showsOverview = true
        } label: {
            Text(leading ? "‹ \(count)" : "\(count) ›")
                .monospacedDigit()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("\(count) more bursts. Show all bursts.")
    }

    private func tick(_ item: BurstMapItem) -> some View {
        let isCurrent = item.id == currentID
        let isEnabled = BurstMapStyle.isEnabled(item, mode: mode)
        return Button {
            select(item)
        } label: {
            VStack(spacing: 2) {
                BurstMapStyle.tickShape(item, mode: mode)
                    .frame(width: 5, height: isCurrent ? 16 : 9)
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.accentColor, lineWidth: 1.5)
                                .padding(-1.5)
                        }
                    }
                Circle()
                    .fill(Color.purple)
                    .frame(width: 3, height: 3)
                    .opacity(mode == .bursts && item.assessmentID != nil ? 1 : 0)
            }
            .frame(height: 22, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(BurstMapStyle.description(item))
        .accessibilityLabel(BurstMapStyle.description(item))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Every burst as a numbered tile, floating over the image.
struct BurstMapOverview: View {
    let items: [BurstMapItem]
    let currentID: Int?
    let mode: BurstMapMode
    let select: (BurstMapItem) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("All bursts").font(.headline)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 5)], spacing: 5) {
                        ForEach(items) { item in
                            tile(item).id(item.id)
                        }
                    }
                    .padding(2)
                }
                .frame(maxHeight: 200)
                .onAppear {
                    if let currentID { proxy.scrollTo(currentID, anchor: .center) }
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12), lineWidth: 1)
        }
        .padding(12)
    }

    private var summary: String {
        let open = items.count { $0.state == .open }
        let reviewed = items.count { $0.state == .reviewed }
        let deferred = items.count { $0.state == .deferred }
        var text = String(localized: "\(open) open · \(reviewed) reviewed · \(deferred) saved for later")
        if mode == .assessments {
            text += String(localized: " · greyed out: no AI assessment")
        }
        return text
    }

    private func tile(_ item: BurstMapItem) -> some View {
        let isEnabled = BurstMapStyle.isEnabled(item, mode: mode)
        let tint = BurstMapStyle.color(item.state)
        return Button {
            select(item)
            close()
        } label: {
            HStack(spacing: 3) {
                Text(item.number.formatted(.number.precision(.integerLength(2))))
                    .monospacedDigit()
                if item.assessmentID != nil {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.purple)
                        .imageScale(.small)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, minHeight: 24)
            .background(
                isEnabled ? tint.opacity(item.state == .open ? 0.12 : 0.22) : Color.secondary.opacity(0.05),
                in: .rect(cornerRadius: 5),
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(item.id == currentID ? Color.accentColor : .clear, lineWidth: 1.5)
            }
            .foregroundStyle(isEnabled ? .primary : .tertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(BurstMapStyle.description(item))
    }
}

private enum BurstMapStyle {
    static func isEnabled(_ item: BurstMapItem, mode: BurstMapMode) -> Bool {
        mode == .bursts || item.assessmentID != nil
    }

    static func color(_ state: BurstMapItem.State) -> Color {
        switch state {
        case .open: .secondary
        case .reviewed: .green
        case .deferred: .orange
        }
    }

    @ViewBuilder
    static func tickShape(_ item: BurstMapItem, mode: BurstMapMode) -> some View {
        if isEnabled(item, mode: mode) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color(item.state).opacity(item.state == .open ? 0.55 : 1))
        } else {
            RoundedRectangle(cornerRadius: 1.5)
                .strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 0.75, dash: [1.5, 1]))
        }
    }

    static func description(_ item: BurstMapItem) -> String {
        let state = switch item.state {
        case .open: String(localized: "Needs review")
        case .reviewed: String(localized: "Reviewed")
        case .deferred: String(localized: "Saved for later")
        }
        let assessment = item.assessmentID == nil
            ? String(localized: "No AI assessment")
            : String(localized: "AI assessed")
        return String(localized: "Burst \(item.number.formatted(.number.precision(.integerLength(2)))) · \(state) · \(assessment)")
    }
}
