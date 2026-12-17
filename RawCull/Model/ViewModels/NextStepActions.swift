import AppKit

enum NextStepSettings {
    static let hiddenKey = "hidesNextStepBar"
}

extension RawCullViewModel {
    var nextStepState: NextStepState {
        guard let url = catalog.selectedSource?.url else { return NextStepState(hasCatalog: false) }
        let workflow = burstWorkflow
        let summary = workflow.burstReviewSummary
        let record = ratings.cullingModel.nextStepRecord(in: url)
        let keepers = Set(catalogController.extractKeeperFileNames())
        var state = NextStepState()
        state.isLoading = catalog.scanning || catalog.isCreatingThumbnails
        state.photoCount = catalog.files.count
        state.outlineSeconds = sharpnessModel.outlineSeconds(photoCount: catalog.files.count)
        state.wasAnalyzedBefore = ratings.cullingModel.burstReviewStates(in: url) != nil
        state.hasBurstResults = workflow.hasCompletedBurstAnalysis
        state.isPreparing = workflow.isPreparingForReview
        state.canCancelPreparation = workflow.isPreparingBurstCatalog && !workflow.isCancellingBurstPreparation
        state.openBursts = summary.needsReview
        state.deferredBursts = summary.deferred
        state.completedBursts = summary.completed
        state.singleImages = summary.singleImages
        state.singleImagesAreReviewed = workflow.burstGroupReviewState(groupID: -1) == .reviewed
        state.keeperCount = keepers.count
        state.keepersAreCopied = !keepers.isEmpty && keepers.isSubset(of: record.copiedFileNames ?? [])
        state.copiedBeforeReviewEnded = record.copiedBeforeReviewEnded ?? false
        state.skipsDeferred = record.skippedDeferredCount.map { summary.deferred <= $0 } ?? false
        state.skipsSingleImages = record.skippedSingleImageCount.map { summary.singleImages <= $0 } ?? false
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

        case .cancelPreparation:
            Task { await workflow.cancelBurstPreparation() }

        case .openNextBurst:
            workflow.openNextOpenBurstGroup()

        case .markBurstReviewed:
            guard let groupID = workflow.activeBurstComparisonGroupID else { return }
            workflow.markBurstGroupReviewed(groupID: groupID)
            workflow.openNextOpenBurstGroup()

        case .saveBurstForLater:
            guard let groupID = workflow.activeBurstComparisonGroupID else { return }
            workflow.deferBurstGroup(groupID: groupID)
            // Saving another burst asks for a decision again.
            ratings.cullingModel.updateNextStepRecord(in: url) { $0.skippedDeferredCount = nil }
            if !workflow.openNextOpenBurstGroup() {
                // The last open burst was saved; going on would ask about it at once.
                workflow.returnToActiveBurstGroupView()
            }

        case .openDeferredBurst:
            workflow.openFirstDeferredBurstGroup()

        case .skipDeferred:
            let count = workflow.burstReviewSummary.deferred
            ratings.cullingModel.updateNextStepRecord(in: url) { $0.skippedDeferredCount = count }

        case .openSingleImages:
            workflow.openSingleImages()

        case .markSingleImagesReviewed:
            workflow.markBurstGroupReviewed(groupID: -1)

        case .skipSingleImages:
            let count = workflow.burstReviewSummary.singleImages
            ratings.cullingModel.updateNextStepRecord(in: url) { $0.skippedSingleImageCount = count }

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
            guard let destination = ratings.cullingModel.nextStepRecord(in: url).copyDestination else { return }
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

    /// Whether no burst is waiting. Groups from an earlier session that aren't
    /// loaded may still hold open bursts.
    var hasReviewedEveryBurst: Bool {
        guard hasCompletedBurstAnalysis else {
            return catalog.selectedSource.flatMap { ratings.cullingModel.burstReviewStates(in: $0.url) } == nil
        }
        return burstReviewSummary.needsReview == 0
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
