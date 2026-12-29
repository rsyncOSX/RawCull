import RawCullCore
import SwiftUI

struct AIAssessmentWorkspace: View {
    let navigation: AIAssessmentNavigation
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(RatingsModel.self) private var ratings
    @Environment(ZoomOverlayModel.self) private var zoomOverlay
    @Environment(BurstWorkflowController.self) private var burstWorkflow
    @Environment(CatalogController.self) private var catalogController
    @Environment(CullingController.self) private var culling
    let photoAccess: (AnalysisJobStore.FollowUpRequest) throws -> RawCullCatalogGrant

    @State private var keyboardScope = ReviewKeyboardScope()
    @State private var keyMonitor = ReviewKeyMonitor()
    @State private var access: RawCullCatalogGrant?
    @State private var accessJobID: UUID?
    @State private var accessRetryID = UUID()

    private struct AccessRequest: Equatable {
        let sourceJobID: UUID?
        let retryID: UUID
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if navigation.returnsToBurstViewer {
                    Button(action: returnToBursts) {
                        Label("Back to burst", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Return to the burst you came from (R)")
                    Button(action: returnToBurstList) {
                        Label("Burst list", systemImage: "list.bullet")
                    }
                    .buttonStyle(.bordered)
                    .help("Return to Burst list")
                } else {
                    Button(action: returnToBurstList) {
                        Label("Burst list", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Return to Burst list (R)")
                }
                Spacer()
                HStack(spacing: 6) {
                    Button("Previous Assessment", systemImage: "chevron.left") {
                        navigate(by: -1)
                    }
                    .disabled(neighborID(by: -1) == nil)
                    .help("Open the previous assessment whose burst is not reviewed or saved for later (P)")
                    Button("Next Assessment", systemImage: "chevron.right") {
                        navigate(by: 1)
                    }
                    .disabled(neighborID(by: 1) == nil)
                    .help("Open the next assessment whose burst is not reviewed or saved for later (N)")
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()

            if currentAccess == nil, accessJobID != nil {
                HStack {
                    Text("Catalog access failed. Restore access to the original catalog, then retry.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry Catalog Access") {
                        accessJobID = nil
                        accessRetryID = UUID()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }

            if let entry = presentedEntry {
                catalogContext(for: entry)
                AIAssessmentComparison(
                    entry: entry, access: currentAccess,
                    accessChecked: accessJobID == entry.request.sourceJobID,
                    initialPair: navigation.initialPair,
                    onMarkedReviewed: {
                        guard navigation.presentedID == entry.id else { return }
                        navigate(by: 1)
                    },
                )
                .id(entry.id)
            } else {
                ContentUnavailableView(
                    "Assessment unavailable", systemImage: "photo.badge.exclamationmark",
                    description: Text(navigation.loadFailed
                        ? "Couldn’t load the saved assessment. Return to the burst list and try again."
                        : "The saved result expired or is no longer shared. Return to the burst list to choose a burst."),
                )
            }
        }
        .background(.windowBackground)
        .frame(minWidth: 620, minHeight: 520)
        .background(ReviewKeyboardScopeReader(scope: keyboardScope))
        .onAppear {
            keyMonitor.install { event in
                guard !zoomOverlay.isVisible, keyboardScope.accepts(event) else { return .ignored }
                if event.charactersIgnoringModifiers?.lowercased() == "r" {
                    returnToBursts()
                    return .handled
                }
                switch BurstReviewKeyAction.resolve(characters: event.charactersIgnoringModifiers) {
                case .previousImage: navigate(by: -1)
                case .nextImage: navigate(by: 1)
                default: return .ignored
                }
                return .handled
            }
        }
        .onDisappear { keyMonitor.remove() }
        .task(id: currentAccess?.url) {
            guard let access = currentAccess,
                  catalog.selectedSource?.url.standardizedFileURL == access.url.standardizedFileURL else { return }
            if await ratings.cullingModel.ensureLoaded() {
                catalogController.rebuildRatingCache()
                catalogController.loadPersistedScoringandSaliency()
            }
        }
        .task(id: AccessRequest(sourceJobID: presentedEntry?.request.sourceJobID, retryID: accessRetryID)) {
            access = nil
            accessJobID = nil
            guard let request = presentedEntry?.request else { return }
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !Task.isCancelled {
                do {
                    access = try photoAccess(request)
                } catch AnalysisJobStore.StoreError.busy {
                    if ContinuousClock.now < deadline {
                        do {
                            try await Task.sleep(for: .milliseconds(150))
                        } catch {
                            return
                        }
                        continue
                    }
                } catch {
                    access = nil
                }
                accessJobID = request.sourceJobID
                return
            }
        }
    }

    @ViewBuilder
    private func catalogContext(for entry: AIAssessmentEntry) -> some View {
        if let access = currentAccess {
            if catalog.selectedSource?.url.standardizedFileURL != access.url.standardizedFileURL {
                HStack {
                    Text("Open the source catalog to load ratings, subject badges, and tagging controls.")
                    Spacer()
                    Button("Open source catalog") {
                        openSourceCatalog(for: entry, access: access)
                    }
                    .disabled(catalog.scanning || burstWorkflow.isPreparingBurstCatalog || burstWorkflow.isDeepAIReviewBlockedByOtherWork)
                }
                .padding(12)
            } else if catalog.scanning || ratings.cullingModel.loadState != .ready {
                HStack {
                    if ratings.cullingModel.loadState == .failed {
                        Text("Saved ratings couldn’t be loaded.")
                        Button("Retry loading ratings") { Task { await culling.retryCullingPersistence() } }
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Preparing catalog ratings and badges…")
                    }
                }
                .padding(12)
            } else if !sourceFilesMatch(entry, catalog: access.url) {
                HStack {
                    Text("The open catalog’s photos do not match this saved assessment. Reload the catalog to check for changes.")
                    Spacer()
                    Button("Reload source catalog") { openSourceCatalog(for: entry, access: access) }
                        .disabled(burstWorkflow.isPreparingBurstCatalog || burstWorkflow.isDeepAIReviewBlockedByOtherWork)
                }
                .padding(12)
            }
        }
    }

    private func sourceFilesMatch(_ entry: AIAssessmentEntry, catalog catalogURL: URL) -> Bool {
        let urls = Set(entry.frames.map { catalogURL.appendingPathComponent($0.source.relativePath).standardizedFileURL })
        return entry.matches(files: catalog.files.filter { urls.contains($0.url.standardizedFileURL) }, catalog: catalogURL)
    }

    private func openSourceCatalog(for entry: AIAssessmentEntry, access: RawCullCatalogGrant) {
        let source = catalog.sources.first { $0.url.standardizedFileURL == access.url.standardizedFileURL }
            ?? ARWSourceCatalog(name: entry.catalogName ?? access.url.lastPathComponent, url: access.url)
        if !catalog.sources.contains(where: { $0.url.standardizedFileURL == access.url.standardizedFileURL }) {
            catalog.sources.append(source)
        }
        catalog.selectedSource = source
        catalogController.startCatalogLoad(for: source, scopedURL: access.url, retainedAccess: access)
    }

    private var currentAccess: RawCullCatalogGrant? {
        guard accessJobID == presentedEntry?.request.sourceJobID else { return nil }
        return access
    }

    private var presentedEntry: AIAssessmentEntry? {
        navigation.entries.first { $0.id == navigation.presentedID }
    }

    /// The nearest assessment in the direction of `offset` whose burst is
    /// not reviewed or saved for later. Assessments from other catalogs can't be
    /// checked and stay in the browse order.
    private func neighborID(by offset: Int) -> UUID? {
        let entries = navigation.entries
        guard offset != 0,
              let index = entries.firstIndex(where: { $0.id == navigation.presentedID }) else { return nil }
        let candidates = offset > 0
            ? Array(entries[(index + 1)...])
            : Array(entries[..<index].reversed())
        guard let catalogURL = catalog.selectedSource?.url else { return candidates.first?.id }
        let filesByURL = Dictionary(
            catalog.files.map { ($0.url.standardizedFileURL, $0) },
            uniquingKeysWith: { first, _ in first },
        )
        return candidates.first { entry in
            let files = entry.frames.compactMap {
                filesByURL[catalogURL.appendingPathComponent($0.source.relativePath).standardizedFileURL]
            }
            guard entry.matches(files: files, catalog: catalogURL) else { return true }
            return !burstWorkflow.isBurstClosedForReview(files: files)
        }?.id
    }

    private func navigate(by offset: Int) {
        if let id = neighborID(by: offset) {
            navigation.presentedID = id
        }
    }

    /// Returns to where the assessment was opened from: the burst viewer or the Burst list.
    private func returnToBursts() {
        if !navigation.returnsToBurstViewer {
            burstWorkflow.returnToActiveBurstGroupView()
        }
        navigation.presentedID = nil
    }

    private func returnToBurstList() {
        burstWorkflow.returnToActiveBurstGroupView()
        navigation.presentedID = nil
    }
}

func assessmentConfidence(_ confidence: String) -> LocalizedStringResource {
    switch confidence {
    case "high": "Clearly sharpest"
    case "medium": "Review recommended"
    case "low": "Low confidence"
    default: "Confidence unavailable"
    }
}
