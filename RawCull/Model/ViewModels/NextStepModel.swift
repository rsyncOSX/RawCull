import AppKit
import Observation

/// Choices and copies that steer the next-step bar. They last until RawCull quits.
@Observable @MainActor
final class NextStepModel {
    static let hiddenKey = "hidesNextStepBar"

    private struct Copied {
        var names: Set<String>
        var destination: URL
    }

    private var skippedDeferred: Set<URL> = []
    private var skippedSingleImages: Set<URL> = []
    private var copied: [URL: Copied] = [:]

    func skipDeferred(in catalog: URL) {
        skippedDeferred.insert(catalog)
    }

    /// Saving another burst for later asks for a decision again.
    func askAboutDeferred(in catalog: URL) {
        skippedDeferred.remove(catalog)
    }

    func skipsDeferred(in catalog: URL) -> Bool {
        skippedDeferred.contains(catalog)
    }

    func skipSingleImages(in catalog: URL) {
        skippedSingleImages.insert(catalog)
    }

    func skipsSingleImages(in catalog: URL) -> Bool {
        skippedSingleImages.contains(catalog)
    }

    /// Records a finished copy. A dry run copies nothing, so it doesn't count.
    func recordCopy(_ result: CopyDataResult, names: [String], catalog: URL) {
        guard result.outcome == .success, !result.operation.dryRun else { return }
        var entry = copied[catalog] ?? Copied(names: [], destination: result.operation.destinationURL)
        if entry.destination != result.operation.destinationURL {
            entry = Copied(names: [], destination: result.operation.destinationURL)
        }
        entry.names.formUnion(names)
        copied[catalog] = entry
    }

    func hasCopied(_ names: Set<String>, from catalog: URL) -> Bool {
        guard !names.isEmpty, let entry = copied[catalog] else { return false }
        return names.isSubset(of: entry.names)
    }

    func copyDestination(for catalog: URL) -> URL? {
        copied[catalog]?.destination
    }
}

extension RawCullViewModel {
    var nextStepState: NextStepState {
        guard let url = catalog.selectedSource?.url else { return NextStepState(hasCatalog: false) }
        let workflow = burstWorkflow
        let summary = workflow.burstReviewSummary
        let keepers = Set(catalogController.extractTaggedfilenames())
        var state = NextStepState()
        state.isLoading = catalog.scanning || catalog.isCreatingThumbnails
        state.photoCount = catalog.files.count
        state.wasAnalyzedBefore = ratings.cullingModel.burstReviewStates(in: url) != nil
        state.hasBurstResults = workflow.hasCompletedBurstAnalysis
        state.isPreparing = workflow.isPreparingForReview
        state.openBursts = summary.needsReview
        state.deferredBursts = summary.deferred
        state.completedBursts = summary.completed
        state.singleImages = summary.singleImages
        state.singleImagesAreReviewed = workflow.burstGroupReviewState(groupID: -1) == .reviewed
        state.keeperCount = keepers.count
        state.keepersAreCopied = nextStep.hasCopied(keepers, from: url)
        state.skipsDeferred = nextStep.skipsDeferred(in: url)
        state.skipsSingleImages = nextStep.skipsSingleImages(in: url)
        if let groupID = workflow.activeBurstComparisonGroupID {
            if groupID == -1 {
                state.isReviewingSingleImages = true
            } else {
                let review = workflow.burstGroupReviewState(groupID: groupID)
                state.activeBurst = NextStepState.ActiveBurst(
                    number: workflow.burstNumber(groupID: groupID),
                    isDeferred: review == .deferred,
                    isClosed: review != .deferred && !workflow.openBurstGroupIDs.contains(groupID),
                )
            }
        }
        return state
    }

    func performNextStep(_ action: NextStepAction) {
        let workflow = burstWorkflow
        guard let url = catalog.selectedSource?.url else {
            if action == .addCatalog { showCatalogPicker() }
            return
        }
        switch action {
        case .addCatalog:
            showCatalogPicker()

        case .findBursts:
            navigation.selectMainViewMode(.similarityGrid)
            Task { await workflow.restoreOrRequestBurstAnalysis() }

        case .openNextBurst:
            workflow.openNextOpenBurstGroup()

        case .markBurstReviewed:
            guard let groupID = workflow.activeBurstComparisonGroupID else { return }
            workflow.markBurstGroupReviewed(groupID: groupID)
            workflow.openNextOpenBurstGroup()

        case .saveBurstForLater:
            guard let groupID = workflow.activeBurstComparisonGroupID else { return }
            workflow.deferBurstGroup(groupID: groupID)
            nextStep.askAboutDeferred(in: url)
            if !workflow.openNextOpenBurstGroup() {
                // The last open burst was saved; going on would ask about it at once.
                workflow.returnToActiveBurstGroupView()
            }

        case .openDeferredBurst:
            workflow.openFirstDeferredBurstGroup()

        case .skipDeferred:
            nextStep.skipDeferred(in: url)

        case .openSingleImages:
            workflow.openSingleImages()

        case .markSingleImagesReviewed:
            workflow.markBurstGroupReviewed(groupID: -1)

        case .skipSingleImages:
            nextStep.skipSingleImages(in: url)

        case .showAllPhotos:
            workflow.activeBurstComparisonGroupID = nil
            ratings.ratingFilter = .all
            navigation.selectMainViewMode(.grid)
            Task { await catalogController.handleSortOrderChange() }

        case .copyKeepers:
            presentation.focusCopyTaggedFiles = true

        case .exportRatings:
            presentation.focusXMPExport = true

        case .showCopiedFiles:
            guard let destination = nextStep.copyDestination(for: url) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        }
    }

    /// The folder picker belongs to the loupe view, so go there first.
    private func showCatalogPicker() {
        burstWorkflow.activeBurstComparisonGroupID = nil
        navigation.selectMainViewMode(.loupe)
        presentation.isShowingPicker = true
    }
}

extension BurstWorkflowController {
    /// Scoring, indexing or grouping is running.
    var isPreparingForReview: Bool {
        isPreparingBurstCatalog
            || sharpnessModel.isCalibratingSharpnessScoring
            || sharpnessModel.isScoring
            || similarityFeature.isBusy
            || burstAnalysisProgress.isRunning
    }

    func burstNumber(groupID: Int) -> Int {
        (similarityFeature.burstGroups.firstIndex { $0.id == groupID } ?? groupID) + 1
    }

    /// Opens the next burst still open for review, starting over from the first
    /// one so bursts skipped earlier aren't missed.
    @discardableResult
    func openNextOpenBurstGroup() -> Bool {
        let current = activeBurstComparisonGroupID
        if let current, openAdjacentOpenBurstGroup(from: current, by: 1) { return true }
        guard let first = openBurstGroupIDs.first(where: { $0 != current }) else { return false }
        if current == nil { burstReviewQueueFilter = .needsReview }
        return openBurstGroup(groupID: first)
    }

    @discardableResult
    func openFirstDeferredBurstGroup() -> Bool {
        guard let first = burstGroupsInActiveCatalogScope.first(where: {
            $0.fileIDs.count > 1 && burstGroupReviewState(groupID: $0.id) == .deferred
        }) else { return false }
        burstReviewQueueFilter = .deferred
        return openBurstGroup(groupID: first.id)
    }

    func openSingleImages() {
        burstReviewQueueFilter = .singleImages
        compareBurstGroup(singleImageReviewFiles)
    }

    /// Loads saved burst groups, or asks before computing them.
    func restoreOrRequestBurstAnalysis() async {
        let restored = await restoreExistingFullCatalogBurstAnalysis()
        guard !Task.isCancelled, !restored else { return }
        burstFullReindexRequest = .analyzeBursts
    }
}
