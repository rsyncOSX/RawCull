//
//  SharedMainToolbarContent.swift
//  RawCull
//
//  Created by Thomas Evensen on 03/04/2026.
//

import SwiftUI

struct SharedMainToolbarContent: ToolbarContent {
    let viewModel: RawCullViewModel
    let catalog: CatalogWorkspace
    let selection: SelectionModel
    let ratings: RatingsModel
    let presentation: WorkspacePresentationModel
    let burstWorkflow: BurstWorkflowController
    let navigation: WorkspaceNavigationModel
    let catalogController: CatalogController
    let sharpnessModel: SharpnessScoringModel
    let similarityFeature: RawCullSimilarityFeature
    let semanticSearchFeature: RawCullSemanticSearchFeature
    let isDisabled: Bool
    let toggleMetadataPanel: () -> Void

    var body: some ToolbarContent {
        // Centered, so the places stay put when the sidebar button comes and goes.
        ToolbarItem(placement: .principal) {
            ToolbarSegmentedControl(
                label: "Place",
                segments: WorkspacePlace.allCases.map { place in
                    ToolbarSegment(
                        id: place,
                        title: place.title,
                        help: help(for: place),
                        isEnabled: !isDisabled && viewModel.canShow(place),
                    )
                },
                selection: viewModel.currentPlace,
                // Choosing the current place again leaves a comparison.
                onSelect: { viewModel.show($0) },
            )
        }

        if let summary = semanticSearchFeature.resultSummary,
           summary.resultCount > 0 {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task {
                        await semanticSearchFeature.adjustSelection(by: -1)
                    }
                } label: {
                    Label("Select Fewer Results", systemImage: "minus")
                }
                .labelStyle(.iconOnly)
                .disabled(
                    isDisabled
                        || summary.resultCount <= 1
                        || semanticSelectionIsBusy,
                )
                .help("Remove the lowest-ranked image from the semantic-search selection")

                Text(
                    "\(summary.resultCount) of \(catalog.files.count) selected",
                    comment: "Semantic-search toolbar status: selected image count followed by total catalog image count.",
                )
                .font(.caption.monospacedDigit())
                .accessibilityLabel("Semantic search selection")
                .accessibilityValue(
                    "\(summary.resultCount) of \(catalog.files.count) catalog images",
                )

                Button {
                    Task {
                        await semanticSearchFeature.adjustSelection(by: 1)
                    }
                } label: {
                    Label("Select More Results", systemImage: "plus")
                }
                .labelStyle(.iconOnly)
                .disabled(
                    isDisabled
                        || summary.resultCount >= summary.rankedImageCount
                        || semanticSelectionIsBusy,
                )
                .help("Add the next highest-ranked image to the semantic-search selection")
            }
        }

        if !usesBurstWorkspaceChrome {
            if viewModel.currentPlace == .photos {
                ToolbarItem(placement: .primaryAction) {
                    layoutControl
                }
            }

            if viewModel.currentPlace == .photos || viewModel.currentPlace == .rated {
                ToolbarItem(placement: .primaryAction) {
                    ratingFilterMenu
                }
            }

            if viewModel.currentPlace == .photos || selection.selectedFileIDs.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: selectComparisonGridMode) {
                        Label("Compare", systemImage: "rectangle.split.2x1")
                    }
                    .help(selection.selectedFileIDs.count <= 1 ? "Select two or more photos to compare them" : "Compare the selected photos")
                    .disabled(isDisabled ||
                        selection.selectedFileIDs.count <= 1 ||
                        catalog.selectedSource == nil ||
                        catalog.isCreatingThumbnails)
                }
            }

            if viewModel.currentPlace == .bursts, semanticSelectionCount != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: showSearchBursts) {
                        Label("Show Bursts", systemImage: "tray.full")
                    }
                    .help(searchBurstsHelp)
                    .disabled(isDisabled || searchBurstsIsDisabled)
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Statistics", systemImage: "info.circle") {
                        presentation.activeSheet = .stats
                    }
                    .disabled(catalog.files.isEmpty)

                    Button("Scoring Parameters…", systemImage: "slider.horizontal.3") {
                        presentation.activeSheet = .scoringParams
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .help("Statistics and scoring parameters")
                .disabled(isDisabled)
            }
        }
    }

    private func help(for place: WorkspacePlace) -> LocalizedStringResource {
        switch place {
        case .photos: "All photos, as a grid or one at a time (⌘1)"
        case .bursts: "Similar shots grouped into bursts, and search (⌘2)"
        case .rated: viewModel.canShow(.rated) ? "Rated photos (⌘3)" : "Rate a photo to see it here"

        case .aiReview: viewModel.canShow(.aiReview)
            ? "Review selected or tagged photos with AI: Focus check, Describe or Full (⌘4)"
            : "Select or tag photos to review them with AI"
        }
    }

    private var layoutControl: some View {
        ToolbarSegmentedControl(
            label: "Layout",
            segments: [
                ToolbarSegment(
                    id: MainViewMode.grid,
                    title: "Grid",
                    systemImage: "square.grid.2x2",
                    help: "Thumbnail grid",
                    isEnabled: !isDisabled && viewModel.canShow(.bursts),
                ),
                ToolbarSegment(
                    id: MainViewMode.loupe,
                    title: "Loupe",
                    systemImage: "rectangle.center.inset.filled",
                    help: "Loupe view",
                    isEnabled: !isDisabled,
                )
            ],
            // Neither is highlighted while photos are compared.
            selection: viewModel.navigation.mainViewMode,
            onSelect: { viewModel.showPhotos(as: $0) },
        )
    }

    private var ratingFilterMenu: some View {
        Menu {
            Picker("Show", selection: Binding(get: { ratings.ratingFilter }, set: applyRatingFilter)) {
                Text("All Photos").tag(RatingFilter.all)
                Text("Rejected").tag(RatingFilter.rejected)
                Text("Keepers").tag(RatingFilter.keepers)
                ForEach(2 ... 5, id: \.self) { stars in
                    Text("\(stars) Stars").tag(RatingFilter.stars(stars))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(ratingFilterTitle)
        }
        .help("Show only photos with one rating")
        .disabled(isDisabled || !hasExplicitRatings)
    }

    private var ratingFilterTitle: LocalizedStringResource {
        switch ratings.ratingFilter {
        case .all: "Rating: All"
        case .rejected: "Rating: Rejected"
        case .keepers: "Rating: Keepers"
        case let .stars(stars): "Rating: \(stars) Stars"
        }
    }

    private var usesBurstWorkspaceChrome: Bool {
        burstWorkflow.activeBurstComparisonGroupID != nil
    }

    private var semanticSelectionIsBusy: Bool {
        burstWorkflow.burstAnalysisProgress.isRunning
            || sharpnessModel.isScoring
            || similarityFeature.isBusy
    }

    private var semanticSelectionCount: Int? {
        semanticSearchFeature.resultSummary?.resultCount
    }

    private var searchBurstsHelp: LocalizedStringResource {
        (semanticSelectionCount ?? 0) < 2
            ? "The search needs two or more photos to show their bursts"
            : "Group the search results into bursts, using the existing burst index"
    }

    private var searchBurstsIsDisabled: Bool {
        catalog.selectedSource == nil
            || catalog.isCreatingThumbnails
            || semanticSelectionIsBusy
            || (semanticSelectionCount ?? 0) < 2
    }

    private func showSearchBursts() {
        ratings.ratingFilter = .all
        navigation.selectMainViewMode(.similarityGrid)
        Task { @MainActor in
            await catalogController.handleSortOrderChange()
            guard !Task.isCancelled else { return }

            if burstWorkflow.canUseExistingBurstGroupIndexForActiveScope {
                burstWorkflow.useExistingBurstGroupIndex()
                return
            }

            if await burstWorkflow.restoreExistingFullCatalogBurstAnalysis() {
                guard !Task.isCancelled else { return }
                burstWorkflow.useExistingBurstGroupIndex()
                return
            }

            burstWorkflow.burstFullReindexRequest = .semanticReview
        }
    }

    private func selectComparisonGridMode() {
        let selectedIDs = selection.selectedFileIDs
        let orderedIDs = catalog.filteredFiles
            .filter { selectedIDs.contains($0.id) }
            .map(\.id)
        selection.comparisonFileIDs = Array(orderedIDs.prefix(4))
        navigation.selectMainViewMode(.comparisonGrid)
    }

    private func applyRatingFilter(_ filter: RatingFilter) {
        ratings.ratingFilter = filter
        Task(priority: .background) { await catalogController.handleSortOrderChange() }
    }

    private var hasExplicitRatings: Bool {
        guard let catalog = catalog.selectedSource?.url else { return false }
        return ratings.cullingModel.hasExplicitRatings(in: catalog)
    }
}
