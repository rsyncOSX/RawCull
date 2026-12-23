//
//  BurstWorkflowController+Grouping.swift
//  RawCull
//

import Foundation
import OSLog
import RawCullCore

extension BurstWorkflowController {
    // MARK: - Intelligent burst analysis

    @discardableResult
    func startBurstAnalysis(
        catalog: URL,
        files sorted: [FileItem],
    ) async -> BurstAnalysisPipelineResult? {
        Logger.process.debugMessageOnly("BurstWorkflowController.startBurstAnalysis()")
        let generation = burstAnalysisCoordinator.beginGeneration()
        let request = makeBurstAnalysisPipelineRequest(
            catalog: catalog,
            files: sorted,
            generation: generation,
        )
        let task = Task { [weak self] in
            await self?.runBurstAnalysis(request)
        }
        burstAnalysisCoordinator.register(task, generation: generation)

        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func runBurstAnalysis(
        _ request: BurstAnalysisPipelineRequest,
    ) async -> BurstAnalysisPipelineResult? {
        let catalog = request.catalogIdentity
        let generation = request.generation
        Logger.process.debugMessageOnly(
            "BurstWorkflowController.runBurstAnalysis(): running generation \(generation) for \(request.orderedFiles.count) files",
        )
        let initialReviewStates = burstReviewStates
        let fullCatalogFileIDs = Set(self.catalog.files.map(\.id))
        let result = await burstAnalysisCoordinator.run(
            request: request,
            initialReviewStates: initialReviewStates,
            fullCatalogFileIDs: fullCatalogFileIDs,
            callbacks: BurstAnalysisRunCallbacks(
                isCurrent: { [weak self] in
                    self?.isCurrentBurstAnalysis(
                        generation: generation,
                        catalog: catalog,
                    ) ?? false
                },
                updateProgress: { [weak self] progress in
                    self?.burstAnalysisCoordinator.updateProgress(progress)
                },
                didScoreSharpness: { [weak self] scoredFiles in
                    await self?.weakHostForCallbacks?.applyBurstSharpnessScoringSideEffects(scoredFiles)
                },
                applyResult: { [weak self] result in
                    guard let self,
                          self.isCurrentBurstAnalysis(
                              generation: generation,
                              catalog: catalog,
                          )
                    else { return nil }
                    return self.applyBurstAnalysisPipelineResult(result, request: request)
                },
            ),
        )
        await finishBurstAnalysis(generation: generation, applied: result != nil)
        guard let result, isCurrentBurstAnalysis(generation: generation, catalog: catalog) else { return result }
        return rankedBySoftFrames(result)
    }

    private func isCurrentBurstAnalysis(generation: Int, catalog: URL) -> Bool {
        burstAnalysisCoordinator.isCurrent(generation: generation)
            && self.catalog.selectedSource?.url == catalog
    }

    private func finishBurstAnalysis(generation: Int) {
        Logger.process.debugMessageOnly(
            "BurstWorkflowController.finishBurstAnalysis(): finishing generation \(generation)",
        )
        burstAnalysisCoordinator.finish(generation: generation)
    }

    /// Finish the run, then apply a sensitivity change the user made while it
    /// was running. Without this the run's start-time threshold would win.
    private func finishBurstAnalysis(generation: Int, applied: Bool) async {
        let shouldRegroup = burstAnalysisCoordinator.takePendingRegroup(generation: generation)
        finishBurstAnalysis(generation: generation)
        guard applied, !Task.isCancelled else { return }
        if shouldRegroup {
            await reGroupBursts()
        }
        await restoreSoftFrameRankings()
    }

    /// Refresh similarity artifacts, delete the saved derived burst cache, and
    /// run a fresh analysis pass. Existing valid artifacts remain available if
    /// refreshing an individual file fails.
    ///
    /// With `reusesComparedPhotos`, only photos without a valid saved artifact are
    /// compared, so a cancelled run continues where it stopped.
    func reindexBurstAnalysis(reusesComparedPhotos: Bool = false) async {
        Logger.process.debugMessageOnly("BurstWorkflowController.reindexBurstAnalysis()")
        guard let catalog = self.catalog.selectedSource?.url, !self.catalog.files.isEmpty else { return }

        burstCatalogPreparationGeneration &+= 1
        let preparationGeneration = burstCatalogPreparationGeneration
        isPreparingBurstCatalog = true
        defer {
            if burstCatalogPreparationGeneration == preparationGeneration {
                isPreparingBurstCatalog = false
            }
        }

        await prepareForFullCatalogReindex()
        guard isCurrentBurstCatalogPreparation(preparationGeneration) else { return }
        if ratings.cullingModel.burstReviewStates(in: catalog) == nil {
            let cached = await burstAnalysisCoordinator.cachedReviewStates(catalog: catalog)
            ratings.cullingModel.updateBurstReviewStates(BurstReviewStateMapping.savedStates(cached), in: catalog)
            guard isCurrentBurstCatalogPreparation(preparationGeneration) else { return }
        }
        let replaced = await burstAnalysisCoordinator.savedSnapshot(catalog: catalog)
        guard isCurrentBurstCatalogPreparation(preparationGeneration) else { return }
        // Set before deleting, so cancelling at any later point can put it back.
        replacedBurstSnapshot = replaced.map { (catalog, $0) }
        await burstAnalysisCoordinator.deleteCache(catalog: catalog)
        await similarityFeature.hydrateBurstArtifacts(self.catalog.files)
        guard isCurrentBurstCatalogPreparation(preparationGeneration) else { return }
        if reusesComparedPhotos {
            // Indexing hands search only the photos it compares, so load the rest here.
            await similarityFeature.hydrateSearchArtifacts(self.catalog.files)
            guard isCurrentBurstCatalogPreparation(preparationGeneration) else { return }
        }
        await similarityFeature.indexBurstFiles(self.catalog.files, forceRefresh: !reusesComparedPhotos)
        guard isCurrentBurstCatalogPreparation(preparationGeneration) else { return }
        await startBurstAnalysis(
            catalog: catalog,
            files: fullCatalogBurstAnalysisFiles,
        )
        if burstCatalogPreparationGeneration == preparationGeneration {
            replacedBurstSnapshot = nil
        }
    }

    /// Stops finding burst groups. Photos already indexed stay indexed, review
    /// marks are saved with the ratings, and groups being replaced come back.
    func cancelBurstPreparation() async {
        Logger.process.debugMessageOnly("BurstWorkflowController.cancelBurstPreparation()")
        guard isPreparingBurstCatalog, !isCancellingBurstPreparation else { return }
        // A new generation stops the running preparation at its next step. The
        // busy flag stays on until the saved analysis is back.
        burstCatalogPreparationGeneration &+= 1
        let generation = burstCatalogPreparationGeneration
        isCancellingBurstPreparation = true
        defer {
            isCancellingBurstPreparation = false
            if burstCatalogPreparationGeneration == generation {
                isPreparingBurstCatalog = false
            }
        }
        let replaced = replacedBurstSnapshot
        replacedBurstSnapshot = nil
        cancelAndResetBurstAnalysis()

        guard let catalog = catalog.selectedSource?.url else { return }
        if let replaced, replaced.catalog == catalog {
            await burstAnalysisCoordinator.save(replaced.snapshot, catalog: catalog)
        }
        guard isCurrentCancellation(generation, catalog: catalog) else { return }
        await host.restoreSavedPhotoAnalysis()
        guard isCurrentCancellation(generation, catalog: catalog) else { return }
        await host.handleSortOrderChange()
        guard replaced != nil, isCurrentCancellation(generation, catalog: catalog) else { return }
        await restoreExistingFullCatalogBurstAnalysis()
    }

    private func isCurrentCancellation(_ generation: Int, catalog: URL) -> Bool {
        burstCatalogPreparationGeneration == generation && self.catalog.selectedSource?.url == catalog
    }

    private func isCurrentBurstCatalogPreparation(_ generation: Int) -> Bool {
        !Task.isCancelled
            && burstCatalogPreparationGeneration == generation
            && isPreparingBurstCatalog
    }

    func prepareForFullCatalogReindex() async {
        Logger.process.debugMessageOnly("BurstWorkflowController.prepareForFullCatalogReindex()")
        selection.selectedFileIDs = []
        clearLoadedBurstAnalysisForReindex()
        await host.handleSortOrderChange()
    }

    /// Restore a compatible full-catalog burst snapshot without reaching any
    /// sharpness or similarity computation path.
    @discardableResult
    func restoreExistingFullCatalogBurstAnalysis() async -> Bool {
        Logger.process.debugMessageOnly("BurstWorkflowController.restoreExistingFullCatalogBurstAnalysis()")
        guard let catalog = self.catalog.selectedSource?.url, !self.catalog.files.isEmpty else { return false }
        if hasExistingFullCatalogBurstGroupIndex {
            return true
        }

        let generation = burstAnalysisCoordinator.beginGeneration()
        let sorted = fullCatalogBurstAnalysisFiles
        burstAnalysisCoordinator.updateProgress(
            BurstAnalysisProgress(step: .loadingCache),
        )
        let request = makeBurstAnalysisPipelineRequest(
            catalog: catalog,
            files: sorted,
            generation: generation,
        )
        guard let cachePreparation = await burstAnalysisCoordinator.prepareCache(
                  for: request,
                  importLegacyCandidate: false,
                  isCurrent: { [weak self] in
                      self?.isCurrentBurstAnalysis(
                          generation: generation,
                          catalog: catalog,
                      ) ?? false
                  },
              ),
              let snapshot = cachePreparation.compatibleSnapshot
        else {
            // Nothing was restored, but a regroup requested meanwhile still applies.
            await finishBurstAnalysis(generation: generation, applied: true)
            return false
        }

        burstAnalysisCoordinator.applyCachedWorkerState(
            snapshot,
            files: sorted,
        )
        let reviewStates = cachePreparation.restoredReviewStates
        let result = BurstAnalysisPipelineResult(
            groups: snapshot.groups,
            rankings: snapshot.results.map { result in
                var updated = result
                updated.reviewState = reviewStates[result.groupID] ?? .none
                return updated
            }.sorted { $0.groupID < $1.groupID },
            restoredReviewStates: reviewStates,
            cacheOutcome: .hit,
            diagnostics: [],
        )
        _ = applyBurstAnalysisPipelineResult(result, request: request)
        await finishBurstAnalysis(generation: generation, applied: true)
        return true
    }

    var fullCatalogBurstAnalysisFiles: [FileItem] {
        catalog.files.sorted {
            if $0.effectiveCaptureDate == $1.effectiveCaptureDate {
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return $0.effectiveCaptureDate < $1.effectiveCaptureDate
        }
    }

    // MARK: - Re-clustering on threshold change

    /// Re-run burst clustering with the current sensitivity threshold.
    /// Requires embeddings to already be computed — no-ops otherwise.
    func reGroupBursts() async {
        Logger.process.debugMessageOnly("BurstWorkflowController.reGroupBursts()")
        // An active run groups with the threshold it captured at start and
        // would overwrite this regroup; replay it when the run finishes.
        if burstAnalysisProgress.isRunning {
            burstAnalysisCoordinator.hasPendingRegroup = true
            return
        }
        guard !similarityModel.embeddings.isEmpty, let catalog = self.catalog.selectedSource?.url else { return }
        let sorted = completedBurstAnalysisContext
            .flatMap(filesForCompletedBurstAnalysis)
            ?? burstAnalysisTargetFiles
        guard !sorted.isEmpty, !Task.isCancelled else { return }

        let savedStatesBySignature = BurstReviewStateMapping.savedStates(
            ratings.cullingModel.burstReviewStates(in: catalog)
                ?? reviewStateSnapshots(catalog: catalog, files: sorted),
        )
        await similarityModel.groupBursts(files: sorted)
        guard !Task.isCancelled, self.catalog.selectedSource?.url == catalog else { return }
        burstReviewSession.restoreReviewStates(restoredBurstReviewStates(
            savedStatesBySignature: savedStatesBySignature,
            groups: similarityModel.burstGrouping.burstGroups,
            files: sorted,
            catalog: catalog,
        ))
        recomputeBurstRankings(files: sorted)
        applySoftFrameResults()

        let generation = completedBurstAnalysisContext?.generation ?? burstAnalysisGeneration
        completedBurstAnalysisContext = makeCompletedBurstAnalysisContext(
            catalog: catalog,
            files: sorted,
            generation: generation,
        )
        await saveBurstAnalysisCache(catalog: catalog, files: sorted, generation: generation)
    }

    // MARK: - Re-ranking after new scores

    /// Rank the analysed bursts again after their photos were scored outside a burst run.
    /// Scoring replaces every score, so a burst that was only partly scored keeps its ranking.
    func refreshBurstRankings(scoredFileIDs: Set<UUID>) async {
        // An active run ranks with the new scores itself.
        guard !burstAnalysisProgress.isRunning,
              let context = completedBurstAnalysisContext,
              self.catalog.selectedSource?.url == context.catalog,
              let files = filesForCompletedBurstAnalysis(context)
        else { return }

        let fullyScored = Set(similarityModel.burstGrouping.burstGroups
            .filter { scoredFileIDs.isSuperset(of: $0.fileIDs) }
            .map(\.id))
        let refreshed = makeBurstRankings(files: files, reviewStates: burstReviewStates)
            .filter { fullyScored.contains($0.groupID) }
        guard !refreshed.isEmpty else { return }
        burstReviewSession.replaceRankings(burstReviewSession.standardResults.merging(
            refreshed.map { ($0.groupID, $0) },
            uniquingKeysWith: { _, new in new },
        ))
        applyManualWinnerOverrides(files: files)
        applySoftFrameResults()

        // The cache holds one set of scores for the whole catalog.
        guard scoredFileIDs.isSuperset(of: context.orderedFileIDs) else { return }
        await saveBurstAnalysisCache(catalog: context.catalog, files: files, generation: context.generation)
    }

    // MARK: - Ranking with the soft-frame check

    /// Brings saved soft-frame results back for the analysed bursts, then ranks with them.
    private func restoreSoftFrameRankings() async {
        guard let softFrameCheck, let context = completedBurstAnalysisContext,
              let files = filesForCompletedBurstAnalysis(context) else { return }
        let filesByID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        await softFrameCheck.restore(similarityModel.burstGrouping.burstGroups
            .filter { $0.fileIDs.count > 1 }
            .flatMap { $0.fileIDs.compactMap { filesByID[$0] } })
        applySoftFrameResults()
    }

    /// Ranks each burst the soft-frame check has finished with what it measured, so the
    /// suggested frame agrees with the marks. A burst that lost its results gets its standard
    /// ranking back. Ratings, review marks and winners you picked stay as they are.
    func applySoftFrameResults() {
        // An active run replaces the rankings and applies the check when it finishes.
        guard !burstAnalysisProgress.isRunning, let softFrameCheck,
              let context = completedBurstAnalysisContext,
              catalog.selectedSource?.url == context.catalog,
              let files = filesForCompletedBurstAnalysis(context)
        else { return }
        let filesByID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed: [Int: [UUID: Float]] = [:]
        var groups: [BurstGroup] = []
        for group in similarityModel.burstGrouping.burstGroups where burstAnalysisResults[group.id] != nil {
            let scores = softFrameCheck.frames(in: group.fileIDs.compactMap { filesByID[$0] }).mapValues(\.burstRelative)
            guard scores != burstReviewSession.outlineScores[group.id] ?? [:] else { continue }
            changed[group.id] = scores
            if !scores.isEmpty {
                groups.append(group)
            }
        }
        guard !changed.isEmpty else { return }
        burstReviewSession.applyOutlineRankings(SharpnessScoringModel.rankBursts(
            groups: groups,
            filesByID: filesByID,
            scores: changed.values.reduce(into: [:]) { $0.merge($1) { first, _ in first } },
            saliencyInfo: sharpnessModel.saliencyInfo,
            boundaryEvidence: similarityModel.burstGrouping.burstBoundaryEvidence,
        ), scores: changed)
        applyManualWinnerOverrides(files: files)
    }

    /// The run's result with the soft-frame check's ranking for the bursts it ranks, so MCP
    /// clients get the same suggested frames as the app.
    private func rankedBySoftFrames(_ result: BurstAnalysisPipelineResult) -> BurstAnalysisPipelineResult {
        BurstAnalysisPipelineResult(
            groups: result.groups,
            rankings: result.rankings.map { ranking in
                guard isRankedByOutline(groupID: ranking.groupID),
                      let current = burstAnalysisResults[ranking.groupID],
                      // A regroup after the run can give the number to another burst.
                      Set(current.fileIDs) == Set(ranking.fileIDs) else { return ranking }
                return current
            },
            restoredReviewStates: result.restoredReviewStates,
            cacheOutcome: result.cacheOutcome,
            diagnostics: result.diagnostics,
        )
    }

    // MARK: - User actions

    /// True while burst scoring, indexing, grouping or analysis is running.
    var isDeepAIReviewBlockedByOtherWork: Bool {
        sharpnessModel.isScoring
            || similarityModel.isIndexing
            || similarityModel.burstGrouping.isGrouping
            || burstAnalysisProgress.isRunning
    }

    /// Rate the recommended frame in `groupFiles` at ★★★ and leave the others as they are.
    /// The recommendation is only the sharpest frame, often by a few percent, so it is
    /// no reason to reject the rest.
    func keepBestInGroup(from groupFiles: [FileItem]) {
        Logger.process.debugMessageOnly("BurstWorkflowController.keepBestInGroup()")
        guard !groupFiles.isEmpty else { return }
        let groupID = groupID(for: groupFiles)
        guard canApplyOneClickCulling(groupID: groupID) else { return }
        let best = manualOverrideWinner(in: groupFiles)?.file
            ?? burstAnalysisResults[groupID]?.recommendedFileID
            .flatMap { id in groupFiles.first { $0.id == id } }
            ?? Self.sharpestFile(in: groupFiles, scores: sharpnessModel.scores)
            ?? groupFiles[0]
        captureUndo(groupID: groupID, files: groupFiles)
        host.updateRating(for: best, rating: 3)
        markDecisionApplied(groupID: groupID)
    }

    /// Rate the recommended frame at ★★★, second best at ★★, and leave the others as they are.
    /// A winner you chose takes the place of the recommendation.
    func keepTopTwoInGroup(from groupFiles: [FileItem]) {
        Logger.process.debugMessageOnly("BurstWorkflowController.keepTopTwoInGroup()")
        guard !groupFiles.isEmpty else { return }
        let groupID = groupID(for: groupFiles)
        guard canApplyOneClickCulling(groupID: groupID) else { return }
        let result = burstAnalysisResults[groupID]
        var rankedIDs = result?.candidates.map(\.fileID) ?? groupFiles
            .sorted { (sharpnessModel.scores[$0.id] ?? 0) > (sharpnessModel.scores[$1.id] ?? 0) }
            .map(\.id)
        if let winner = manualOverrideWinner(in: groupFiles)?.file {
            rankedIDs.removeAll { $0 == winner.id }
            rankedIDs.insert(winner.id, at: 0)
        }
        captureUndo(groupID: groupID, files: groupFiles)
        if let firstID = rankedIDs.first, let first = groupFiles.first(where: { $0.id == firstID }) {
            host.updateRating(for: first, rating: 3)
        }
        if rankedIDs.count > 1,
           let second = groupFiles.first(where: { $0.id == rankedIDs[1] }) {
            host.updateRating(for: second, rating: 2)
        }
        markDecisionApplied(groupID: groupID)
    }

    func compareBurstGroup(_ groupFiles: [FileItem], startingAt fileID: FileItem.ID? = nil) {
        Logger.process.debugMessageOnly("BurstWorkflowController.compareBurstGroup()")
        guard !groupFiles.isEmpty else { return }
        let groupID = burstReviewQueueFilter == .singleImages ? -1 : groupID(for: groupFiles)
        activateBurstGroup(groupID: groupID, groupFiles: groupFiles, startingAt: fileID)
    }

    /// The nearest burst (two or more frames) before or after `currentGroupID`
    /// that is still open for review. Reviewed and deferred bursts are skipped.
    func adjacentOpenBurstGroupID(from currentGroupID: Int, by delta: Int) -> Int? {
        let scopedGroups = burstGroupsInActiveCatalogScope
        guard delta != 0,
              let currentIndex = scopedGroups.firstIndex(where: { $0.id == currentGroupID })
        else { return nil }
        let candidates = delta > 0
            ? Array(scopedGroups[(currentIndex + 1)...])
            : Array(scopedGroups[..<currentIndex].reversed())
        return candidates.first { group in
            group.fileIDs.count > 1 && isOpenForReview(burstGroupReviewState(groupID: group.id))
        }?.id
    }

    @discardableResult
    func openAdjacentOpenBurstGroup(from currentGroupID: Int, by delta: Int) -> Bool {
        Logger.process.debugMessageOnly("BurstWorkflowController.openAdjacentOpenBurstGroup()")
        guard let groupID = adjacentOpenBurstGroupID(from: currentGroupID, by: delta) else { return false }
        return openBurstGroup(groupID: groupID)
    }

    /// Opens a burst (two or more frames) in the active scope in Burst Review.
    @discardableResult
    func openBurstGroup(groupID: Int) -> Bool {
        Logger.process.debugMessageOnly("BurstWorkflowController.openBurstGroup()")
        guard let group = burstGroupsInActiveCatalogScope.first(where: { $0.id == groupID }) else { return false }
        let filesByID = Dictionary(
            uniqueKeysWithValues: host.activeCatalogFiles.map { ($0.id, $0) },
        )
        let groupFiles = group.fileIDs.compactMap { filesByID[$0] }
        guard groupFiles.count > 1 else { return false }
        activateBurstGroup(groupID: groupID, groupFiles: groupFiles)
        return true
    }

    /// Bursts (two or more frames) in the active scope still open for review, in order.
    var openBurstGroupIDs: [Int] {
        burstGroupsInActiveCatalogScope
            .filter { $0.fileIDs.count > 1 && isOpenForReview(burstGroupReviewState(groupID: $0.id)) }
            .map(\.id)
    }

    /// Whether the burst made of exactly `files` is reviewed or deferred.
    /// Files that are not one burst in the active scope count as open.
    func isBurstClosedForReview(files: [FileItem]) -> Bool {
        guard let groupID = burstGroupID(exactly: files) else { return false }
        return !isOpenForReview(burstGroupReviewState(groupID: groupID))
    }

    /// The burst in the active scope made of exactly `files`, if there is one.
    func burstGroupID(exactly files: [FileItem]) -> Int? {
        guard let first = files.first,
              let group = burstGroupsInActiveCatalogScope.first(where: { $0.fileIDs.contains(first.id) }),
              Set(group.fileIDs) == Set(files.map(\.id))
        else { return nil }
        return group.id
    }

    private func isOpenForReview(_ state: BurstReviewState) -> Bool {
        switch state {
        case .reviewed, .decisionApplied, .manualWinnerOverride, .deferred: false
        case .none, .algorithmReviewed, .needsReview: true
        }
    }

    private func activateBurstGroup(groupID: Int, groupFiles: [FileItem], startingAt fileID: FileItem.ID? = nil) {
        Logger.process.debugMessageOnly("BurstWorkflowController.activateBurstGroup()")
        activeBurstComparisonGroupID = groupID
        let groupFileIDs = Set(groupFiles.map(\.id))
        let savedRankedIDs = burstAnalysisResults[groupID]?.candidates.map(\.fileID)
        let rankedIDs = if let savedRankedIDs, !savedRankedIDs.isEmpty {
            savedRankedIDs.filter(groupFileIDs.contains)
        } else {
            groupFiles.map(\.id)
        }
        selection.comparisonFileIDs = Array(rankedIDs.prefix(4))
        selection.selectedFileID = fileID.flatMap { groupFileIDs.contains($0) ? $0 : nil } ?? selection.comparisonFileIDs.first
        navigation.selectMainViewMode(.comparisonGrid)
    }

    func returnToActiveBurstGroupView() {
        Logger.process.debugMessageOnly("BurstWorkflowController.returnToActiveBurstGroupView()")
        navigation.closeZoomOverlay()
        activeBurstComparisonGroupID = nil
        navigation.mainViewMode = .similarityGrid
        similarityModel.burstGrouping.burstModeActive = true
    }

    func undoLastBurstAction() {
        Logger.process.debugMessageOnly("BurstWorkflowController.undoLastBurstAction()")
        guard let entry = lastBurstUndoEntry,
              let selectedSource = catalog.selectedSource
        else { return }
        ratings.cullingModel.applyRatingStates(entry.previousRatingsByFileName, in: selectedSource.url)
        host.refreshCullingDerivedState()
        lastBurstUndoEntry = nil
        burstReviewSession.synchronizeResultReviewStateAfterUndo(groupID: entry.groupID)
    }

    // MARK: - Review queue

    var burstReviewSummary: BurstReviewSummary {
        BurstReviewQueuePolicy.summary(
            for: burstGroupsInActiveCatalogScope,
            resultsByGroupID: burstAnalysisResults,
        )
    }

    var hasCompletedBurstAnalysis: Bool {
        completedBurstAnalysisContext != nil
            && !burstAnalysisProgress.isRunning
            && !similarityModel.burstGrouping.isGrouping
    }

    var hasExistingBurstGroupIndex: Bool {
        hasCompletedBurstAnalysis && !similarityModel.burstGrouping.burstGroups.isEmpty
    }

    var hasExistingFullCatalogBurstGroupIndex: Bool {
        guard hasExistingBurstGroupIndex,
              let context = completedBurstAnalysisContext,
              context.catalog == catalog.selectedSource?.url
        else { return false }
        return Set(context.orderedFileIDs) == Set(catalog.files.map(\.id))
    }

    var canUseExistingBurstGroupIndexForActiveScope: Bool {
        guard hasExistingBurstGroupIndex,
              let context = completedBurstAnalysisContext,
              context.catalog == catalog.selectedSource?.url
        else { return false }

        let indexedIDs = Set(context.orderedFileIDs)
        let fullCatalogIDs = Set(catalog.files.map(\.id))
        let activeScopeIDs = Set(host.activeCatalogFiles.map(\.id))
        return indexedIDs == fullCatalogIDs || indexedIDs == activeScopeIDs
    }

    func useExistingBurstGroupIndex() {
        Logger.process.debugMessageOnly("BurstWorkflowController.useExistingBurstGroupIndex()")
        burstReviewQueueFilter = .all
        navigation.selectMainViewMode(.similarityGrid)
        similarityModel.burstGrouping.burstModeActive = true
    }

    var filteredBurstGroupsForReviewQueue: [BurstGroup] {
        burstReviewSession.filteredGroups(in: burstGroupsInActiveCatalogScope)
    }

    var burstGroupsInActiveCatalogScope: [BurstGroup] {
        guard host.hasActiveSemanticSearchSelection else {
            return similarityModel.burstGrouping.burstGroups
        }

        let activeIDs = Set(host.activeCatalogFiles.map(\.id))
        return similarityModel.burstGrouping.burstGroups.compactMap { group in
            let scopedIDs = group.fileIDs.filter(activeIDs.contains)
            guard !scopedIDs.isEmpty else { return nil }
            return BurstGroup(id: group.id, fileIDs: scopedIDs)
        }
    }

    // periphery:ignore
    func markBurstGroupNeedsReview(groupID: Int) {
        setBurstReviewState(.needsReview, groupID: groupID)
    }

    func markBurstGroupReviewed(groupID: Int) {
        setBurstReviewState(.reviewed, groupID: groupID)
    }

    /// Rating a frame reviews its burst, but keeps a state you chose: an applied
    /// decision, a manual winner or a deferral.
    func markBurstGroupReviewedIfOpen(groupID: Int) {
        guard isOpenForReview(burstGroupReviewState(groupID: groupID)) else { return }
        markBurstGroupReviewed(groupID: groupID)
    }

    @discardableResult
    func toggleBurstGroupReviewed(groupID: Int) -> Bool {
        let isActive = burstGroupReviewState(groupID: groupID) == .reviewed
        setBurstReviewState(isActive ? .none : .reviewed, groupID: groupID)
        return !isActive
    }

    func deferBurstGroup(groupID: Int) {
        setBurstReviewState(.deferred, groupID: groupID)
    }

    /// **Save for Later**, from the next-step bar and the L key: defers the open
    /// burst and goes on. Unlike the toggle, saving twice changes nothing.
    func saveActiveBurstForLater() {
        guard let groupID = activeBurstComparisonGroupID, groupID != -1,
              let url = catalog.selectedSource?.url,
              burstGroupReviewState(groupID: groupID) != .deferred
        else { return }
        deferBurstGroup(groupID: groupID)
        // Saving another burst asks for a decision again.
        ratings.cullingModel.updateNextStepRecord(in: url) { $0.skippedDeferredCount = nil }
        if !openNextOpenBurstGroup() {
            // The last open burst was saved; going on would ask about it at once.
            returnToActiveBurstGroupView()
        }
    }

    @discardableResult
    func toggleBurstGroupDeferred(groupID: Int) -> Bool {
        let isActive = burstGroupReviewState(groupID: groupID) == .deferred
        setBurstReviewState(isActive ? .none : .deferred, groupID: groupID)
        return !isActive
    }

    // MARK: - Shared pure helpers

    /// Pick the frame with the highest sharpness score. Returns nil only when
    /// `files` is empty. Kept nonisolated so it can be reused from view-level
    /// cache rebuilds without bouncing to MainActor.
    nonisolated static func sharpestFile(
        in files: [FileItem],
        scores: [UUID: Float],
    ) -> FileItem? {
        files.max(by: { (scores[$0.id] ?? 0) < (scores[$1.id] ?? 0) })
    }

    /// The combined Single Images review group has no winner or ranking.
    /// Its workflow state is persisted on its constituent singleton groups.
    func burstGroupReviewState(groupID: Int) -> BurstReviewState {
        burstReviewSession.reviewState(groupID: groupID, scopedGroups: burstGroupsInActiveCatalogScope)
    }

    var singleImageReviewFiles: [FileItem] {
        let ids = Set(burstGroupsInActiveCatalogScope.filter { $0.fileIDs.count == 1 }.flatMap(\.fileIDs))
        return host.activeCatalogFiles.filter { ids.contains($0.id) }
    }

    func burstAnalysisResult(for groupID: Int) -> BurstAnalysisResult? {
        burstAnalysisResults[groupID]
    }

    func burstCandidate(for file: FileItem) -> BurstCandidateScore? {
        guard let groupID = similarityModel.burstGrouping.burstGroupLookup[file.id] else { return nil }
        return burstAnalysisResults[groupID]?.candidates.first { $0.fileID == file.id }
    }

    var burstAnalysisTargetFiles: [FileItem] {
        burstAnalysisOrderedFiles()
    }

    func burstAnalysisOrderedFiles() -> [FileItem] {
        let activeFiles = host.activeCatalogFiles
        let targets: [FileItem]
        if !selection.selectedFileIDs.isEmpty {
            targets = activeFiles.filter { selection.selectedFileIDs.contains($0.id) }
        } else if case let .stars(rating) = ratings.ratingFilter {
            let visible = catalog.filteredFiles.isEmpty ? activeFiles : catalog.filteredFiles
            targets = visible.filter { self.ratings.rating(for: $0) == rating }
        } else {
            targets = activeFiles
        }

        return targets.sorted { lhs, rhs in
            if lhs.effectiveCaptureDate == rhs.effectiveCaptureDate {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return lhs.effectiveCaptureDate < rhs.effectiveCaptureDate
        }
    }

    private func recomputeBurstRankings(files: [FileItem]) {
        Logger.process.debugMessageOnly(
            "BurstWorkflowController.recomputeBurstRankings(): ranking \(similarityModel.burstGrouping.burstGroups.count) groups",
        )
        let results = makeBurstRankings(files: files, reviewStates: burstReviewStates)
        burstReviewSession.replaceRankings(Dictionary(uniqueKeysWithValues: results.map { ($0.groupID, $0) }))
        applyManualWinnerOverrides(files: files)
    }

    private func makeBurstRankings(
        files: [FileItem],
        reviewStates: [Int: BurstReviewState],
    ) -> [BurstAnalysisResult] {
        let filesByID = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) })
        return SharpnessScoringModel.rankBursts(
            groups: similarityModel.burstGrouping.burstGroups.filter { $0.fileIDs.count > 1 },
            filesByID: filesByID,
            scores: sharpnessModel.scores,
            saliencyInfo: sharpnessModel.saliencyInfo,
            boundaryEvidence: similarityModel.burstGrouping.burstBoundaryEvidence,
            reviewStates: reviewStates,
        )
    }

    private func groupID(for groupFiles: [FileItem]) -> Int {
        groupFiles.lazy.compactMap { self.similarityModel.burstGrouping.burstGroupLookup[$0.id] }.first ?? -1
    }

    private func canApplyOneClickCulling(groupID: Int) -> Bool {
        guard let result = burstAnalysisResults[groupID] else { return false }
        return result.canApplyOneClickCulling(hasSharpnessScores: !sharpnessModel.scores.isEmpty)
    }

    func manualOverrideWinner(in groupFiles: [FileItem]) -> (file: FileItem, override: BurstWinnerOverride)? {
        guard let selectedSource = catalog.selectedSource,
              let override = ratings.cullingModel.overrideWinner(for: groupFiles, in: selectedSource.url),
              let file = groupFiles.first(where: { $0.name == override.winnerFileName })
        else { return nil }
        return (file, override)
    }

    private func applyManualWinnerOverrides(files: [FileItem]) {
        guard let selectedSource = catalog.selectedSource else { return }
        ratings.cullingModel.pruneStaleBurstOverrides(
            validFileNames: Set(self.catalog.files.map(\.name)),
            in: selectedSource.url,
        )

        let filesByID = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) })
        for group in similarityModel.burstGrouping.burstGroups {
            let groupFiles = group.fileIDs.compactMap { filesByID[$0] }
            guard let winner = manualOverrideWinner(in: groupFiles)?.file else { continue }
            burstReviewSession.applyManualWinnerOverride(groupID: group.id, winnerID: winner.id)
        }
    }

    private func captureUndo(groupID: Int, files: [FileItem]) {
        lastBurstUndoEntry = BurstUndoEntry(
            groupID: groupID,
            previousRatingsByFileName: Dictionary(uniqueKeysWithValues: files.map { ($0.name, ratings.rating(for: $0)) }),
        )
    }

    private func markDecisionApplied(groupID: Int) {
        if burstReviewSession.markDecisionApplied(groupID: groupID, scopedGroups: burstGroupsInActiveCatalogScope) {
            persistBurstReviewStates()
        }
    }

    private func setBurstReviewState(
        _ state: BurstReviewState,
        groupID: Int,
        persist: Bool = true,
    ) {
        burstReviewSession.setReviewState(state, groupID: groupID, scopedGroups: burstGroupsInActiveCatalogScope)
        if persist {
            persistBurstReviewStates()
        }
    }

    /// Save the marks of every current burst with the ratings, where clearing the burst
    /// cache can't remove them and a failed save is reported and retried.
    private func saveReviewMarks(_ states: [Int: BurstReviewState], groups: [BurstGroup], catalog: URL) {
        ratings.cullingModel.updateBurstReviewStates(
            BurstReviewStateMapping.liveStates(
                states: states,
                groups: groups,
                files: self.catalog.files,
                catalog: catalog,
            ),
            in: catalog,
        )
    }

    private func persistBurstReviewStates() {
        if let catalog = catalog.selectedSource?.url {
            saveReviewMarks(burstReviewStates, groups: similarityModel.burstGrouping.burstGroups, catalog: catalog)
        }
        guard let context = completedBurstAnalysisContext,
              catalog.selectedSource?.url == context.catalog,
              burstAnalysisGeneration == context.generation,
              context.similaritySignature == currentBurstSimilaritySignature,
              let contextFiles = filesForCompletedBurstAnalysis(context)
        else { return }

        Task {
            await saveBurstAnalysisCache(
                catalog: context.catalog,
                files: contextFiles,
                generation: context.generation,
            )
        }
    }

    @discardableResult
    private func applyBurstAnalysisPipelineResult(
        _ result: BurstAnalysisPipelineResult,
        request: BurstAnalysisPipelineRequest,
    ) -> BurstAnalysisPipelineResult {
        // Saved marks win over the cache's copy. Marks from before they were saved
        // with the ratings exist only in the cache, so save them now.
        var states = result.restoredReviewStates
        var rankings = result.rankings
        if let saved = ratings.cullingModel.burstReviewStates(in: request.catalogIdentity) {
            states = BurstReviewStateMapping.restore(
                snapshots: saved,
                groups: result.groups,
                files: request.orderedFiles,
                catalog: request.catalogIdentity,
            )
            for index in rankings.indices {
                rankings[index].reviewState = states[rankings[index].groupID] ?? .none
            }
        } else {
            saveReviewMarks(states, groups: result.groups, catalog: request.catalogIdentity)
        }
        burstReviewSession.applyAnalysis(rankings: rankings, restoredReviewStates: states)
        applyManualWinnerOverrides(files: request.orderedFiles)
        completedBurstAnalysisContext = makeCompletedBurstAnalysisContext(
            catalog: request.catalogIdentity,
            files: request.orderedFiles,
            generation: request.generation,
            similaritySignature: request.similaritySignature,
        )

        return BurstAnalysisPipelineResult(
            groups: result.groups,
            rankings: burstAnalysisResults.values.sorted { $0.groupID < $1.groupID },
            restoredReviewStates: burstReviewStates,
            cacheOutcome: result.cacheOutcome,
            diagnostics: result.diagnostics,
        )
    }

    func clearLoadedBurstAnalysisForReindex() {
        cancelAndResetBurstAnalysis()
    }

    func discardScopedBurstAnalysisIfNeeded() {
        let fullCatalogIDs = Set(catalog.files.map(\.id))
        let completedAnalysisIsScoped = completedBurstAnalysisContext.map {
            Set($0.orderedFileIDs) != fullCatalogIDs
        } ?? false
        guard burstAnalysisProgress.isRunning || completedAnalysisIsScoped
        else { return }

        burstAnalysisCoordinator.cancel()
        completedBurstAnalysisContext = nil
        burstReviewSession.reset()
        selection.comparisonFileIDs = []
        similarityModel.burstGrouping.reset()
    }

    func cancelAndResetBurstAnalysis() {
        burstAnalysisCoordinator.cancel()
        completedBurstAnalysisContext = nil
        burstReviewSession.reset()
        selection.comparisonFileIDs = []
        sharpnessModel.cancelScoring()
        similarityModel.reset()
    }

    private func saveBurstAnalysisCache(
        catalog: URL,
        files: [FileItem],
        generation: Int,
        sharpnessSignature: BurstSharpnessSignature? = nil,
        configuration: BurstAnalysisPipelineConfiguration? = nil,
    ) async {
        Logger.process.debugMessageOnly(
            "BurstWorkflowController.saveBurstAnalysisCache(): preparing a snapshot for \(files.count) files",
        )
        guard isCurrentBurstAnalysis(generation: generation, catalog: catalog),
              let context = completedBurstAnalysisContext,
              context.generation == generation,
              context.similaritySignature == currentBurstSimilaritySignature
        else { return }

        guard Set(files.map(\.id)) == Set(self.catalog.files.map(\.id)) else {
            Logger.process.debugMessageOnly(
                "BurstWorkflowController.saveBurstAnalysisCache(): preserving the full-catalog cache "
                    + "instead of replacing it with a scoped snapshot",
            )
            return
        }

        let snapshot = BurstAnalysisSnapshotFactory.cacheSnapshot(
            .init(
                catalog: catalog,
                files: files,
                configuration: configuration,
                fallbackThumbnailMaxPixelSize: sharpnessModel.effectiveThumbnailMaxPixelSize,
                // The setting may have changed since these scores were made.
                sharpnessSignature: sharpnessSignature ?? sharpnessModel.scoresSignature
                    ?? currentBurstSharpnessSignature,
                similaritySignature: context.similaritySignature,
                embeddings: similarityModel.embeddings,
                sharpnessScores: sharpnessModel.scores,
                saliencyInfo: sharpnessModel.saliencyInfo,
                groups: similarityModel.burstGrouping.burstGroups,
                boundaryEvidence: similarityModel.burstGrouping.burstBoundaryEvidence,
                results: Array(burstReviewSession.standardResults.values),
                reviewStateSnapshots: reviewStateSnapshots(catalog: catalog, files: files),
            ),
        )
        guard isCurrentBurstAnalysis(generation: generation, catalog: catalog) else { return }
        await burstAnalysisCoordinator.save(snapshot, catalog: catalog)
        Logger.process.debugMessageOnly(
            "BurstWorkflowController.saveBurstAnalysisCache(): cache save returned",
        )
    }

    func cachedReviewStates(from snapshot: BurstAnalysisCacheSnapshot, files: [FileItem]? = nil) -> [Int: BurstReviewState] {
        guard let catalog = self.catalog.selectedSource?.url else { return [:] }
        return BurstReviewStateMapping.restore(
            snapshots: snapshot.reviewStateSnapshots,
            groups: similarityModel.burstGrouping.burstGroups,
            files: files ?? self.catalog.files,
            catalog: catalog,
        )
    }

    func reviewStateSnapshots(catalog: URL, files: [FileItem]) -> [BurstReviewStateSnapshot] {
        BurstReviewStateMapping.snapshots(
            states: burstReviewStates,
            groups: similarityModel.burstGrouping.burstGroups,
            files: files,
            catalog: catalog,
        )
    }

    func restoredBurstReviewStates(
        savedStatesBySignature: [BurstGroupSignature: BurstReviewState],
        groups: [BurstGroup],
        files: [FileItem],
        catalog: URL,
    ) -> [Int: BurstReviewState] {
        BurstReviewStateMapping.restore(
            savedStates: savedStatesBySignature,
            groups: groups,
            files: files,
            catalog: catalog,
        )
    }

    private var currentBurstSharpnessSignature: BurstSharpnessSignature {
        sharpnessModel.scoringSignature
    }

    var currentBurstSimilaritySignature: BurstSimilaritySignature {
        BurstAnalysisSnapshotFactory.similaritySignature(
            burstSensitivity: similarityModel.burstGrouping.burstSensitivity,
            backendDescriptor: similarityModel.backendDescriptor,
            artifactBackendDescriptors: similarityModel.artifactBackendDescriptors,
        )
    }

    func makeBurstAnalysisPipelineRequest(
        catalog: URL,
        files: [FileItem],
        generation: Int,
    ) -> BurstAnalysisPipelineRequest {
        BurstAnalysisSnapshotFactory.pipelineRequest(
            catalog: catalog,
            files: files,
            generation: generation,
            sharpnessSignature: currentBurstSharpnessSignature,
            similaritySignature: currentBurstSimilaritySignature,
            thumbnailMaxPixelSize: sharpnessModel.effectiveThumbnailMaxPixelSize,
        )
    }

    private func makeCompletedBurstAnalysisContext(
        catalog: URL,
        files: [FileItem],
        generation: Int,
        similaritySignature: BurstSimilaritySignature? = nil,
    ) -> CompletedBurstAnalysisContext {
        BurstAnalysisSnapshotFactory.completedContext(
            catalog: catalog,
            files: files,
            generation: generation,
            similaritySignature: similaritySignature ?? currentBurstSimilaritySignature,
        )
    }

    private func filesForCompletedBurstAnalysis(
        _ context: CompletedBurstAnalysisContext,
    ) -> [FileItem]? {
        BurstAnalysisSnapshotFactory.files(for: context, in: catalog.files)
    }
}
