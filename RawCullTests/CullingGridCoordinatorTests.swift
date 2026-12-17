import Foundation
import Observation
@testable import RawCull
import RawCullCore
import Synchronization
import Testing

private func makeGridTestFile(_ name: String, id: UUID = UUID()) -> FileItem {
    FileItem(
        id: id,
        url: URL(fileURLWithPath: "/tmp/\(name)"),
        name: name,
        size: 1,
        dateModified: Date(timeIntervalSince1970: 0),
        exifData: nil,
        afFocusNormalized: nil,
    )
}

private func makeBurstResult(
    groupID: Int,
    fileIDs: [FileItem.ID],
    recommendedFileID: FileItem.ID,
    reviewState: BurstReviewState = .algorithmReviewed,
) -> BurstAnalysisResult {
    BurstAnalysisResult(
        groupID: groupID,
        fileIDs: fileIDs,
        candidates: [
            BurstCandidateScore(
                fileID: recommendedFileID,
                overallScore: 0.9,
                sharpnessComponent: 0.9,
                burstRelativeSharpnessComponent: nil,
                focusPointComponent: 0.0,
                saliencyComponent: 0.0,
                metadataComponent: 0.0,
                confidence: .medium,
                reasons: [],
                cautions: [],
            )
        ],
        recommendedFileID: recommendedFileID,
        secondBestFileID: nil,
        confidence: .medium,
        reviewState: reviewState,
        isSafeForOneClickCulling: true,
        reasons: [],
        cautions: [],
    )
}

private func makeReviewQueueResult(
    groupID: Int,
    fileIDs: [FileItem.ID] = [UUID(), UUID()],
    confidence: BurstDecisionConfidence,
    reviewState: BurstReviewState = .none,
    cautions: [String] = [],
    isSafeForOneClickCulling: Bool = false,
) -> BurstAnalysisResult {
    BurstAnalysisResult(
        groupID: groupID,
        fileIDs: fileIDs,
        candidates: [],
        recommendedFileID: fileIDs.first,
        secondBestFileID: nil,
        confidence: confidence,
        reviewState: reviewState,
        isSafeForOneClickCulling: isSafeForOneClickCulling,
        reasons: [],
        cautions: cautions,
    )
}

@MainActor
@Suite("CullingGridCoordinator")
struct CullingGridCoordinatorTests {
    @Test
    func `session commands preserve manual override and independent restored states`() {
        let session = BurstReviewSessionModel()
        let first = UUID(), second = UUID()
        let ranking = makeReviewQueueResult(
            groupID: 1, fileIDs: [first, second], confidence: .medium, reviewState: .algorithmReviewed,
        )
        session.applyAnalysis(rankings: [ranking], restoredReviewStates: [1: .deferred])
        #expect(session.reviewStates[1] == .deferred)
        #expect(session.results[1]?.reviewState == .algorithmReviewed)
        session.applyManualWinnerOverride(groupID: 1, winnerID: second)
        #expect(session.results[1]?.recommendedFileID == second)
        #expect(session.results[1]?.reviewState == .manualWinnerOverride)
        #expect(session.reviewStates[1] == .manualWinnerOverride)
        let revision = session.contentRevision
        #expect(!session.markDecisionApplied(groupID: 1, scopedGroups: []))
        #expect(session.contentRevision == revision)
        session.applyManualWinnerOverride(groupID: 2, winnerID: first)
        #expect(session.reviewStates[2] == .manualWinnerOverride)
        #expect(session.results[2] == nil)
        #expect(session.contentRevision == revision)
        session.restoreReviewStates([:])
        session.synchronizeResultReviewStateAfterUndo(groupID: 1)
        #expect(session.results[1]?.reviewState == BurstReviewState.none)
        #expect(session.contentRevision == revision + 1)
        #expect(session.reviewStates.isEmpty)
    }

    @Test
    func `review session mutations reach facade observers and invalidate grid results`() {
        let model = makeRawCullViewModel()
        let session = model.burstWorkflow.burstReviewSession
        let first = makeGridTestFile("first.ARW")
        let second = makeGridTestFile("second.ARW")
        model.catalog.selectedSource = ARWSourceCatalog(name: "Catalog", url: URL(filePath: "/test"))
        model.catalog.filteredFiles = [first, second]
        model.navigation.mainViewMode = .similarityGrid
        model.similarityModel.burstGrouping.burstModeActive = true
        model.similarityModel.burstGrouping.burstGroups = [BurstGroup(id: 1, fileIDs: [first.id, second.id])]
        model.burstWorkflow.burstReviewSession.replaceRankings([1: makeReviewQueueResult(
            groupID: 1, fileIDs: [first.id, second.id], confidence: .medium,
        )])
        model.burstWorkflow.burstReviewQueueFilter = .needsReview
        #expect(model.catalogController.cullingGridProjection(ratingFilter: .all).groups.count == 1)
        let buildCount = model.catalogController.gridProjectionBuildCount
        let changed = Mutex(false)
        withObservationTracking {
            _ = model.burstWorkflow.burstAnalysisResults
        } onChange: {
            changed.withLock { $0 = true }
        }
        session.setReviewState(.reviewed, groupID: 1, scopedGroups: model.similarityModel.burstGrouping.burstGroups)
        #expect(changed.withLock { $0 })
        #expect(model.burstWorkflow.burstReviewStates[1] == .reviewed)
        #expect(model.burstWorkflow.burstAnalysisResults[1]?.reviewState == .reviewed)
        #expect(model.catalogController.cullingGridProjection(ratingFilter: .all).groups.isEmpty)
        #expect(model.catalogController.gridProjectionBuildCount == buildCount + 1)
        let revision = session.contentRevision
        session.setReviewState(.deferred, groupID: 1, scopedGroups: model.similarityModel.burstGrouping.burstGroups)
        #expect(session.contentRevision == revision + 1)
        #expect(session.results[1]?.reviewState == .deferred)
        model.burstWorkflow.activeBurstComparisonGroupID = 1
        model.burstWorkflow.lastBurstUndoEntry = BurstUndoEntry(groupID: 1, previousRatingsByFileName: [:])
        model.burstWorkflow.cancelAndResetBurstAnalysis()
        #expect(model.burstWorkflow.burstReviewSession === session)
        #expect(session.results.isEmpty)
        #expect(session.reviewStates.isEmpty)
        #expect(session.queueFilter == .all)
        #expect(session.activeComparisonGroupID == nil)
        #expect(session.lastUndoEntry == nil)
    }

    @Test
    func `burst undo restores ratings and consumes session entry without reverting review state`() {
        let model = makeRawCullViewModel()
        let first = makeGridTestFile("first.ARW")
        let second = makeGridTestFile("second.ARW")
        model.catalog.selectedSource = ARWSourceCatalog(name: "Catalog", url: URL(filePath: "/test"))
        model.catalog.files = [first, second]
        model.culling.updateRating(for: first, rating: 2)
        model.culling.updateRating(for: second, rating: 0)
        model.burstWorkflow.burstReviewSession.replaceRankings([1: makeReviewQueueResult(
            groupID: 1, fileIDs: [first.id, second.id], confidence: .medium, reviewState: .decisionApplied,
        )])
        model.burstWorkflow.burstReviewSession.restoreReviewStates([1: .decisionApplied])
        model.burstWorkflow.lastBurstUndoEntry = BurstUndoEntry(
            groupID: 1, previousRatingsByFileName: [first.name: 2, second.name: 0],
        )
        model.culling.updateRating(for: first, rating: 3)
        model.culling.updateRating(for: second, rating: -1)
        model.burstWorkflow.undoLastBurstAction()
        #expect(model.ratings.rating(for: first) == 2)
        #expect(model.ratings.rating(for: second) == 0)
        #expect(model.burstWorkflow.burstReviewSession.lastUndoEntry == nil)
        #expect(model.burstWorkflow.burstAnalysisResults[1]?.reviewState == .decisionApplied)
        #expect(model.burstWorkflow.burstReviewStates[1] == .decisionApplied)
    }

    @Test
    func `keep best and keep top two rate only their picks and can be undone`() {
        let model = makeRawCullViewModel()
        let files = ["best.ARW", "unrated.ARW", "starred.ARW", "rejected.ARW"].map { makeGridTestFile($0) }
        let ids = files.map(\.id)
        model.catalog.selectedSource = ARWSourceCatalog(name: "Catalog", url: URL(filePath: "/test"))
        model.catalog.files = files
        model.culling.updateRating(for: files[2], rating: 4)
        model.culling.updateRating(for: files[3], rating: -1)
        model.similarityModel.burstGrouping.burstGroups = [BurstGroup(id: 1, fileIDs: ids)]
        model.similarityModel.burstGrouping.burstGroupLookup = Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) })
        model.sharpnessModel.scores = [ids[0]: 0.7]
        var result = makeBurstResult(groupID: 1, fileIDs: ids, recommendedFileID: ids[0])
        result.candidates = ids.map { id in
            var candidate = result.candidates[0]
            candidate.fileID = id
            return candidate
        }
        model.burstWorkflow.burstReviewSession.replaceRankings([1: result])
        let ratings = { files.map { model.ratings.cullingModel.rating(for: $0.name, in: URL(filePath: "/test")) } }

        model.burstWorkflow.keepBestInGroup(from: files)
        #expect(ratings() == [3, nil, 4, -1])
        #expect(model.burstWorkflow.burstReviewStates[1] == .decisionApplied)

        model.burstWorkflow.undoLastBurstAction()
        #expect(ratings() == [nil, nil, 4, -1])

        model.burstWorkflow.keepTopTwoInGroup(from: files)
        #expect(ratings() == [3, 2, 4, -1])

        model.burstWorkflow.undoLastBurstAction()
        #expect(ratings() == [nil, nil, 4, -1])

        // A chosen winner comes first, followed by the best of the rest.
        model.ratings.cullingModel.upsertBurstWinnerOverride(
            BurstWinnerOverride(winnerFileName: files[1].name, memberFileNames: files.map(\.name)),
            in: URL(filePath: "/test"),
        )
        model.burstWorkflow.keepTopTwoInGroup(from: files)
        #expect(ratings() == [2, 3, 4, -1])
    }

    @Test func `thumbnail workspace follows the current catalog across view switches`() {
        let viewModel = makeRawCullViewModel()
        #expect(!viewModel.navigation.canShowThumbnailWorkspace)
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "First", url: URL(fileURLWithPath: "/tmp/first"))
        for mode in [MainViewMode.grid, .loupe, .similarityGrid, .combinedReview, .grid] {
            viewModel.navigation.selectMainViewMode(mode)
            #expect(viewModel.navigation.canShowThumbnailWorkspace)
        }
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "Second", url: URL(fileURLWithPath: "/tmp/second"))
        #expect(viewModel.navigation.canShowThumbnailWorkspace)
        viewModel.catalog.selectedSource = nil
        #expect(!viewModel.navigation.canShowThumbnailWorkspace)
    }

    @Test(.tags(.smoke))
    func `normal command and shift selection preserve existing grid behavior`() {
        let ids = [UUID(), UUID(), UUID(), UUID()]
        let initial = CullingGridSelectionState(selectedFileID: ids[1], selectedFileIDs: [])

        let normal = CullingGridSelectionCoordinator.toggleSelection(
            fileID: ids[2],
            state: initial,
            visibleIDs: ids,
            modifier: .normal,
        )
        #expect(normal.selectedFileID == ids[2])
        #expect(normal.selectedFileIDs.isEmpty)

        let command = CullingGridSelectionCoordinator.toggleSelection(
            fileID: ids[3],
            state: normal,
            visibleIDs: ids,
            modifier: .command,
        )
        #expect(command.selectedFileID == ids[3])
        #expect(command.selectedFileIDs == [ids[2], ids[3]])

        let shift = CullingGridSelectionCoordinator.toggleSelection(
            fileID: ids[0],
            state: command,
            visibleIDs: ids,
            modifier: .shift,
        )
        #expect(shift.selectedFileID == ids[3])
        #expect(shift.selectedFileIDs == Set(ids[0 ... 3]))

        let reordered = CullingGridSortScrollState(
            isSimilaritySortingActive: true,
            orderedFileIDs: Array(ids.reversed()),
        )
        #expect(CullingGridSelectionCoordinator.scrollTargetAfterSortChange(
            state: reordered,
            selectedFileID: ids[3],
            showsBurstGroups: false,
        ) == ids[3])
        #expect(CullingGridSelectionCoordinator.scrollTargetAfterSortChange(
            state: reordered,
            selectedFileID: ids[3],
            showsBurstGroups: true,
        ) == nil)

        let unsorted = CullingGridSortScrollState(
            isSimilaritySortingActive: false,
            orderedFileIDs: ids,
        )
        #expect(CullingGridSelectionCoordinator.scrollTargetAfterSortChange(
            state: unsorted,
            selectedFileID: ids[3],
            showsBurstGroups: false,
        ) == nil)
    }

    @Test
    func `hidden files are pruned from selection and action targets`() {
        let visible = makeGridTestFile("visible.ARW")
        let hidden = makeGridTestFile("hidden.ARW")
        let state = CullingGridSelectionState(
            selectedFileID: hidden.id,
            selectedFileIDs: [visible.id, hidden.id],
        )

        let reconciled = CullingGridSelectionCoordinator.reconcileSelection(
            state,
            visibleIDs: [visible.id],
        )
        let targets = CullingGridSelectionCoordinator.actionFiles(
            requestedIDs: state.selectedFileIDs,
            renderedFiles: [visible],
        )

        #expect(reconciled.selectedFileID == visible.id)
        #expect(reconciled.selectedFileIDs == [visible.id])
        #expect(targets.map(\.id) == [visible.id])
    }

    @Test(.tags(.smoke))
    func `badge selection counts and matching ids come from burst and saliency labels`() {
        let best = makeGridTestFile("best.ARW")
        let subject = makeGridTestFile("subject.ARW")
        let result = makeBurstResult(
            groupID: 7,
            fileIDs: [best.id, subject.id],
            recommendedFileID: best.id,
        )

        let items = CullingGridSelectionCoordinator.badgeSelectionItems(
            visibleFiles: [best, subject],
            burstGroupLookup: [best.id: 7, subject.id: 7],
            burstAnalysisResults: [7: result],
            saliencyInfo: [subject.id: SaliencyInfo(subjectLabel: "person")],
        )

        let countsByLabel = Dictionary(uniqueKeysWithValues: items.map { ($0.label, $0.count) })
        #expect(countsByLabel["Suggested"] == 1)
        #expect(countsByLabel["person"] == 1)

        let matching = CullingGridSelectionCoordinator.matchingIDs(
            forBadge: "person",
            visibleFiles: [best, subject],
            burstGroupLookup: [best.id: 7, subject.id: 7],
            burstAnalysisResults: [7: result],
            saliencyInfo: [subject.id: SaliencyInfo(subjectLabel: "person")],
        )
        #expect(matching == [subject.id])
    }

    @Test(.tags(.smoke))
    func `render cache filters visible burst files`() {
        let winner = makeGridTestFile("winner.ARW")
        let hidden = makeGridTestFile("hidden.ARW")
        let visible = makeGridTestFile("visible.ARW")
        let group = BurstGroup(id: 3, fileIDs: [winner.id, hidden.id, visible.id])

        let cache = CullingGridRenderCache.rebuild(
            files: [winner, visible],
            burstGroups: [group],
            scores: [winner.id: 0.7, visible.id: 0.4],
        )

        #expect(cache.visibleBurstGroups.map(\.id) == [3])
        #expect(cache.visibleBurstGroups.first?.files.map(\.id) == [winner.id, visible.id])
        #expect(cache.hasSharpnessScoresSnapshot)
    }

    @Test(.tags(.smoke))
    func `burst view lists every file in ranked priority order`() {
        let first = makeGridTestFile("first.ARW")
        let second = makeGridTestFile("second.ARW")
        let third = makeGridTestFile("third.ARW")
        let fourth = makeGridTestFile("fourth.ARW")

        let visible = BurstGroupFileOrderPolicy.orderedFiles(
            in: [first, second, third, fourth],
            rankedFileIDs: [third.id, first.id, fourth.id, second.id],
        )

        #expect(visible.map(\.id) == [third.id, first.id, fourth.id, second.id])
    }

    @Test
    func `burst view appends every unranked file in original order`() {
        let first = makeGridTestFile("first.ARW")
        let second = makeGridTestFile("second.ARW")
        let third = makeGridTestFile("third.ARW")
        let fourth = makeGridTestFile("fourth.ARW")

        let visible = BurstGroupFileOrderPolicy.orderedFiles(
            in: [first, second, third, fourth],
            rankedFileIDs: [third.id],
        )

        #expect(visible.map(\.id) == [third.id, first.id, second.id, fourth.id])
    }

    @Test
    func `render cache key tracks complete membership and score availability`() {
        let model = makeRawCullViewModel()
        let first = makeGridTestFile("first.ARW"), middle = makeGridTestFile("middle.ARW")
        let replacement = makeGridTestFile("replacement.ARW"), last = makeGridTestFile("last.ARW")
        model.catalog.filteredFiles = [first, middle, last, replacement]
        model.similarityModel.burstGrouping.burstGroups = [BurstGroup(id: 1, fileIDs: [first.id, middle.id, last.id])]
        model.sharpnessModel.scores = [first.id: 0.8]
        let baseline = model.catalogController.cullingGridProjection(ratingFilter: .all)
        model.sharpnessModel.scores = [first.id: 0.9, middle.id: 0.7]
        #expect(model.catalogController.cullingGridProjection(ratingFilter: .all).key == baseline.key)
        model.sharpnessModel.scores = [:]
        #expect(model.catalogController.cullingGridProjection(ratingFilter: .all).key != baseline.key)
        model.similarityModel.burstGrouping.burstGroups = [BurstGroup(id: 1, fileIDs: [first.id, replacement.id, last.id])]
        #expect(model.catalogController.cullingGridProjection(ratingFilter: .all).groups.first?.files.map(\.id) == [first.id, replacement.id, last.id])
        model.catalog.filteredFiles = [first, replacement, last]
        #expect(model.catalogController.cullingGridProjection(ratingFilter: .all).fileIDs == [first.id, replacement.id, last.id])
    }

    @Test
    func `sharpness score revision advances for replacement and incremental mutation`() {
        let model = SharpnessScoringModel()
        let fileID = UUID()
        let initialRevision = model.scoreRevision

        model.scores = [fileID: 0.4]
        let replacementRevision = model.scoreRevision
        model.scores[fileID] = 0.7

        #expect(replacementRevision == initialRevision + 1)
        #expect(model.scoreRevision == replacementRevision + 1)
    }

    @Test(.tags(.smoke))
    func `thumbnail source flags are pruned and initialized for comparison files`() {
        let first = makeGridTestFile("first.ARW")
        let second = makeGridTestFile("second.ARW")
        let staleID = UUID()

        let flags = ComparisonGridImageCoordinator.syncSourceStates(
            for: [first, second],
            sourceFlags: [first.id: true, staleID: true],
        )

        #expect(flags == [first.id: true, second.id: false])
    }

    @Test(.tags(.smoke))
    func `review queue policy includes every pending group and excludes completed states`() {
        let low = makeReviewQueueResult(groupID: 1, confidence: .low)
        let caution = makeReviewQueueResult(
            groupID: 2,
            confidence: .high,
            cautions: ["Top two are close"],
            isSafeForOneClickCulling: true,
        )
        let reviewed = makeReviewQueueResult(groupID: 3, confidence: .low, reviewState: .reviewed)
        let deferred = makeReviewQueueResult(groupID: 4, confidence: .low, reviewState: .deferred)
        let applied = makeReviewQueueResult(groupID: 5, confidence: .low, reviewState: .decisionApplied)
        let safeRecommendation = makeReviewQueueResult(
            groupID: 6,
            confidence: .high,
            isSafeForOneClickCulling: true,
        )

        #expect(BurstReviewQueuePolicy.includes(low, filter: .needsReview))
        #expect(BurstReviewQueuePolicy.includes(caution, filter: .needsReview))
        #expect(!BurstReviewQueuePolicy.includes(reviewed, filter: .needsReview))
        #expect(BurstReviewQueuePolicy.includes(reviewed, filter: .reviewed))
        #expect(BurstReviewQueuePolicy.includes(deferred, filter: .deferred))
        #expect(!BurstReviewQueuePolicy.includes(applied, filter: .needsReview))
        #expect(BurstReviewQueuePolicy.includes(applied, filter: .reviewed))
        #expect(BurstReviewQueuePolicy.includes(safeRecommendation, filter: .needsReview))
        #expect(!BurstReviewQueuePolicy.includes(safeRecommendation, filter: .reviewed))

        let results = [low, caution, reviewed, deferred, applied, safeRecommendation]
        let missingResultGroup = BurstGroup(id: 7, fileIDs: [UUID(), UUID()])
        let summary = BurstReviewQueuePolicy.summary(
            for: results.map { BurstGroup(id: $0.groupID, fileIDs: $0.fileIDs) }
                + [missingResultGroup],
            resultsByGroupID: Dictionary(uniqueKeysWithValues: results.map { ($0.groupID, $0) }),
        )
        #expect(summary.totalGroups == 7)
        #expect(summary.burstGroups == 7)
        #expect(summary.needsReview == 4)
        #expect(summary.deferred == 1)
        #expect(summary.markedReviewed == 1)
        #expect(summary.completed == 2)
        #expect(summary.needsReview + summary.deferred + summary.completed == summary.burstGroups)

        let missingResults = Dictionary(uniqueKeysWithValues: results.map { ($0.groupID, $0) })
        let viewModel = makeRawCullViewModel()
        viewModel.similarityModel.burstGrouping.burstGroups = [missingResultGroup]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings(missingResults)
        viewModel.burstWorkflow.burstReviewQueueFilter = .needsReview
        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue == [missingResultGroup])
    }

    @Test(.tags(.smoke))
    func `view model filters burst groups by review queue state`() {
        let reviewFile = makeGridTestFile("review.ARW")
        let reviewPeer = makeGridTestFile("review-peer.ARW")
        let deferredFile = makeGridTestFile("deferred.ARW")
        let deferredPeer = makeGridTestFile("deferred-peer.ARW")
        let reviewedFile = makeGridTestFile("reviewed.ARW")
        let reviewedPeer = makeGridTestFile("reviewed-peer.ARW")
        let viewModel = makeRawCullViewModel()

        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 1, fileIDs: [reviewFile.id, reviewPeer.id]),
            BurstGroup(id: 2, fileIDs: [deferredFile.id, deferredPeer.id]),
            BurstGroup(id: 3, fileIDs: [reviewedFile.id, reviewedPeer.id])
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            1: makeReviewQueueResult(groupID: 1, fileIDs: [reviewFile.id, reviewPeer.id], confidence: .low),
            2: makeReviewQueueResult(
                groupID: 2,
                fileIDs: [deferredFile.id, deferredPeer.id],
                confidence: .low,
                reviewState: .deferred,
            ),
            3: makeReviewQueueResult(
                groupID: 3,
                fileIDs: [reviewedFile.id, reviewedPeer.id],
                confidence: .low,
                reviewState: .reviewed,
            )
        ])

        viewModel.burstWorkflow.burstReviewQueueFilter = .needsReview
        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [1])

        viewModel.burstWorkflow.burstReviewQueueFilter = .deferred
        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [2])

        viewModel.burstWorkflow.burstReviewQueueFilter = .reviewed
        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [3])
    }

    @Test(.tags(.smoke))
    func `burst browsing skips reviewed, deferred and single-image groups`() {
        let first = [makeGridTestFile("first-a.ARW"), makeGridTestFile("first-b.ARW")]
        let single = makeGridTestFile("single.ARW")
        let reviewed = [makeGridTestFile("reviewed-a.ARW"), makeGridTestFile("reviewed-b.ARW")]
        let deferred = [makeGridTestFile("deferred-a.ARW"), makeGridTestFile("deferred-b.ARW")]
        let next = [makeGridTestFile("next-a.ARW"), makeGridTestFile("next-b.ARW")]
        let viewModel = makeRawCullViewModel()
        viewModel.catalog.files = first + [single] + reviewed + deferred + next
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 1, fileIDs: first.map(\.id)),
            BurstGroup(id: 2, fileIDs: [single.id]),
            BurstGroup(id: 3, fileIDs: reviewed.map(\.id)),
            BurstGroup(id: 4, fileIDs: deferred.map(\.id)),
            BurstGroup(id: 5, fileIDs: next.map(\.id))
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            1: makeReviewQueueResult(groupID: 1, fileIDs: first.map(\.id), confidence: .low),
            3: makeReviewQueueResult(
                groupID: 3,
                fileIDs: reviewed.map(\.id),
                confidence: .low,
                reviewState: .reviewed,
            ),
            4: makeReviewQueueResult(
                groupID: 4,
                fileIDs: deferred.map(\.id),
                confidence: .low,
                reviewState: .deferred,
            ),
            5: makeReviewQueueResult(groupID: 5, fileIDs: next.map(\.id), confidence: .low)
        ])
        let workflow = viewModel.burstWorkflow

        #expect(workflow.adjacentOpenBurstGroupID(from: 1, by: -1) == nil)
        #expect(workflow.adjacentOpenBurstGroupID(from: 1, by: 1) == 5)
        #expect(workflow.adjacentOpenBurstGroupID(from: 5, by: -1) == 1)
        #expect(workflow.adjacentOpenBurstGroupID(from: 5, by: 1) == nil)
        #expect(workflow.openBurstGroupIDs == [1, 5])
        #expect(workflow.isBurstClosedForReview(files: reviewed))
        #expect(workflow.isBurstClosedForReview(files: deferred))
        #expect(!workflow.isBurstClosedForReview(files: first))
        #expect(!workflow.isBurstClosedForReview(files: [reviewed[0]]))

        #expect(workflow.openAdjacentOpenBurstGroup(from: 1, by: 1))
        #expect(workflow.activeBurstComparisonGroupID == 5)
        #expect(viewModel.selection.selectedFileID == next[0].id)
        #expect(!workflow.openAdjacentOpenBurstGroup(from: 5, by: 1))
        #expect(workflow.activeBurstComparisonGroupID == 5)
    }

    @Test
    func `burst map lists multi-frame bursts with their review state and number`() {
        let first = [makeGridTestFile("map-a1.ARW"), makeGridTestFile("map-a2.ARW")]
        let single = makeGridTestFile("map-single.ARW")
        let reviewed = [makeGridTestFile("map-r1.ARW"), makeGridTestFile("map-r2.ARW")]
        let deferred = [makeGridTestFile("map-d1.ARW"), makeGridTestFile("map-d2.ARW")]
        let viewModel = makeRawCullViewModel()
        viewModel.catalog.files = first + [single] + reviewed + deferred
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 1, fileIDs: first.map(\.id)),
            BurstGroup(id: 2, fileIDs: [single.id]),
            BurstGroup(id: 3, fileIDs: reviewed.map(\.id)),
            BurstGroup(id: 4, fileIDs: deferred.map(\.id))
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            1: makeReviewQueueResult(groupID: 1, fileIDs: first.map(\.id), confidence: .low),
            3: makeReviewQueueResult(
                groupID: 3, fileIDs: reviewed.map(\.id), confidence: .low, reviewState: .reviewed,
            ),
            4: makeReviewQueueResult(
                groupID: 4, fileIDs: deferred.map(\.id), confidence: .low, reviewState: .deferred,
            )
        ])

        let items = BurstMapModel.items(
            burstWorkflow: viewModel.burstWorkflow,
            burstGroups: viewModel.similarityModel.burstGrouping.burstGroups,
            catalogFiles: viewModel.catalog, catalog: nil, assessments: [],
        )

        #expect(items.map(\.id) == [1, 3, 4])
        #expect(items.map(\.number) == [1, 3, 4])
        #expect(items.map(\.state) == [.open, .reviewed, .deferred])
        #expect(items.allSatisfy { $0.assessmentID == nil })
        #expect(viewModel.burstWorkflow.burstGroupID(exactly: reviewed) == 3)
        #expect(viewModel.burstWorkflow.burstGroupID(exactly: [reviewed[0]]) == nil)
    }

    @Test
    func `burst map links a burst to its assessment only while the frames are unchanged`() {
        let catalogURL = URL(fileURLWithPath: "/Volumes/MapTest/DCIM")
        func frame(_ name: String) -> FileItem {
            FileItem(id: UUID(), url: catalogURL.appendingPathComponent(name), name: name, size: 1,
                     dateModified: Date(timeIntervalSince1970: 0), exifData: nil, afFocusNormalized: nil)
        }
        let burst = [frame("a1.ARW"), frame("a2.ARW")]
        let viewModel = makeRawCullViewModel()
        viewModel.catalog.files = burst
        let group = BurstGroup(id: 1, fileIDs: burst.map(\.id))
        viewModel.similarityModel.burstGrouping.burstGroups = [group]
        let ranking = makeReviewQueueResult(groupID: 1, fileIDs: burst.map(\.id), confidence: .low)
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([1: ranking])

        let plan = BurstBatchAssessment.makePlan(
            catalog: catalogURL, catalogName: "Map", generation: 1,
            groups: [group], results: [1: ranking], files: burst,
        )
        let result = MCPPhotoAssessmentResult(
            requestId: UUID(), sourceJobId: UUID(), model: "fake",
            assessedCount: 0, failedCount: 0, photos: [],
        )
        let entry = BurstBatchAssessment.entry(for: plan.items[0], result: result, plan: plan, runID: UUID())
        func assessmentIDs() -> [UUID?] {
            BurstMapModel.items(
                burstWorkflow: viewModel.burstWorkflow, burstGroups: viewModel.similarityModel.burstGrouping.burstGroups,
                catalogFiles: viewModel.catalog, catalog: catalogURL, assessments: [entry],
            ).map(\.assessmentID)
        }

        #expect(assessmentIDs() == [entry.id])

        // Same location, but the file changed after the assessment.
        let edited = FileItem(id: burst[1].id, url: burst[1].url, name: burst[1].name, size: 2,
                              dateModified: burst[1].dateModified, exifData: nil, afFocusNormalized: nil)
        viewModel.catalog.files = [burst[0], edited]
        #expect(assessmentIDs() == [nil])
    }

    @Test
    func `burst map window centres on the current burst and stops at the ends`() {
        #expect(BurstMapModel.window(count: 30, currentIndex: 9, size: 60) == 0 ..< 30)
        #expect(BurstMapModel.window(count: 200, currentIndex: 100, size: 60) == 70 ..< 130)
        #expect(BurstMapModel.window(count: 200, currentIndex: 5, size: 60) == 0 ..< 60)
        #expect(BurstMapModel.window(count: 200, currentIndex: 195, size: 60) == 140 ..< 200)
        #expect(BurstMapModel.window(count: 200, currentIndex: nil, size: 60) == 0 ..< 60)
    }

    @Test(.tags(.smoke))
    func `burst browsing leaves the current group's review state unchanged`() {
        let current = [makeGridTestFile("current-a.ARW"), makeGridTestFile("current-b.ARW")]
        let next = [makeGridTestFile("next-a.ARW"), makeGridTestFile("next-b.ARW")]
        let viewModel = makeRawCullViewModel()
        viewModel.catalog.files = current + next
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 1, fileIDs: current.map(\.id)),
            BurstGroup(id: 2, fileIDs: next.map(\.id))
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            1: makeReviewQueueResult(groupID: 1, fileIDs: current.map(\.id), confidence: .low),
            2: makeReviewQueueResult(groupID: 2, fileIDs: next.map(\.id), confidence: .low)
        ])

        #expect(viewModel.burstWorkflow.openAdjacentOpenBurstGroup(from: 1, by: 1))
        #expect(viewModel.burstWorkflow.burstReviewStates[1] == nil)
        #expect(viewModel.burstWorkflow.activeBurstComparisonGroupID == 2)
        #expect(viewModel.burstWorkflow.adjacentOpenBurstGroupID(from: 2, by: -1) == 1)
    }

    @Test(.tags(.smoke))
    func `burst review summary is the source of truth for groups and live review states`() {
        let firstSingle = makeGridTestFile("single-one.ARW")
        let secondSingle = makeGridTestFile("single-two.ARW")
        let needsReviewFiles = [makeGridTestFile("needs-one.ARW"), makeGridTestFile("needs-two.ARW")]
        let deferredFiles = [makeGridTestFile("deferred-one.ARW"), makeGridTestFile("deferred-two.ARW")]
        let reviewedFiles = [makeGridTestFile("reviewed-one.ARW"), makeGridTestFile("reviewed-two.ARW")]
        let appliedFiles = [makeGridTestFile("applied-one.ARW"), makeGridTestFile("applied-two.ARW")]
        let safeFiles = [makeGridTestFile("safe-one.ARW"), makeGridTestFile("safe-two.ARW")]
        let viewModel = makeRawCullViewModel()

        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: [firstSingle.id]),
            BurstGroup(id: 1, fileIDs: needsReviewFiles.map(\.id)),
            BurstGroup(id: 2, fileIDs: deferredFiles.map(\.id)),
            BurstGroup(id: 3, fileIDs: [secondSingle.id]),
            BurstGroup(id: 4, fileIDs: reviewedFiles.map(\.id)),
            BurstGroup(id: 5, fileIDs: appliedFiles.map(\.id)),
            BurstGroup(id: 6, fileIDs: safeFiles.map(\.id))
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            1: makeReviewQueueResult(groupID: 1, fileIDs: needsReviewFiles.map(\.id), confidence: .low),
            2: makeReviewQueueResult(
                groupID: 2,
                fileIDs: deferredFiles.map(\.id),
                confidence: .low,
                reviewState: .deferred,
            ),
            4: makeReviewQueueResult(
                groupID: 4,
                fileIDs: reviewedFiles.map(\.id),
                confidence: .low,
                reviewState: .reviewed,
            ),
            5: makeReviewQueueResult(
                groupID: 5,
                fileIDs: appliedFiles.map(\.id),
                confidence: .high,
                reviewState: .decisionApplied,
                isSafeForOneClickCulling: true,
            ),
            6: makeReviewQueueResult(
                groupID: 6,
                fileIDs: safeFiles.map(\.id),
                confidence: .high,
                isSafeForOneClickCulling: true,
            )
        ])

        #expect(viewModel.burstWorkflow.burstReviewSummary == BurstReviewSummary(
            totalGroups: 7,
            burstGroups: 5,
            singleImages: 2,
            needsReview: 2,
            deferred: 1,
            markedReviewed: 1,
            completed: 2,
        ))

        let expectedCounts: [(BurstReviewQueueFilter, Int)] = [
            (.all, 5),
            (.singleImages, 2),
            (.needsReview, 2),
            (.deferred, 1),
            (.markedReviewed, 1),
            (.reviewed, 2)
        ]
        for (filter, expectedCount) in expectedCounts {
            viewModel.burstWorkflow.burstReviewQueueFilter = filter
            #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.count == expectedCount)
        }

        viewModel.burstWorkflow.markBurstGroupReviewed(groupID: 1)

        #expect(viewModel.burstWorkflow.burstReviewSummary.markedReviewed == 2)
        #expect(viewModel.burstWorkflow.burstReviewSummary.needsReview == 1)
        #expect(viewModel.burstWorkflow.burstReviewSummary.completed == 3)
    }

    @Test(.tags(.smoke))
    func `single image category excludes every multi-image burst`() {
        let firstSingle = makeGridTestFile("single-first.ARW")
        let secondSingle = makeGridTestFile("single-second.ARW")
        let burstFiles = [makeGridTestFile("burst-first.ARW"), makeGridTestFile("burst-second.ARW")]
        let viewModel = makeRawCullViewModel()
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: [firstSingle.id]),
            BurstGroup(id: 1, fileIDs: burstFiles.map(\.id)),
            BurstGroup(id: 2, fileIDs: [secondSingle.id])
        ]

        viewModel.burstWorkflow.burstReviewQueueFilter = .singleImages

        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [0, 2])
    }

    @Test
    func `combined single images preserve workflow states without choosing a winner`() {
        let first = makeGridTestFile("single-review-first.ARW")
        let second = makeGridTestFile("single-review-second.ARW")
        let burst = [makeGridTestFile("burst-a.ARW"), makeGridTestFile("burst-b.ARW")]
        let model = makeRawCullViewModel()
        model.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: [first.id]),
            BurstGroup(id: 1, fileIDs: burst.map(\.id)),
            BurstGroup(id: 2, fileIDs: [second.id])
        ]
        let catalog = URL(fileURLWithPath: "/tmp/single-review-catalog")
        let files = [first, second] + burst

        #expect(model.burstWorkflow.toggleBurstGroupReviewed(groupID: -1))
        #expect(model.burstWorkflow.burstGroupReviewState(groupID: -1) == .reviewed)
        let snapshots = model.burstWorkflow.reviewStateSnapshots(catalog: catalog, files: files)
        #expect(snapshots.count == 2)
        let restored = model.burstWorkflow.restoredBurstReviewStates(
            savedStatesBySignature: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.signature, $0.state) }),
            groups: model.similarityModel.burstGrouping.burstGroups, files: files, catalog: catalog,
        )
        #expect(restored == [0: .reviewed, 2: .reviewed])
        #expect(model.burstWorkflow.burstAnalysisResult(for: -1) == nil)
        #expect(model.burstWorkflow.toggleBurstGroupDeferred(groupID: -1))
        #expect(model.burstWorkflow.burstGroupReviewState(groupID: -1) == .deferred)
        #expect(!model.burstWorkflow.toggleBurstGroupDeferred(groupID: -1))
        #expect(model.burstWorkflow.reviewStateSnapshots(catalog: catalog, files: files).isEmpty)
    }

    @Test(.tags(.smoke))
    func `review and defer actions toggle back to persisted neutral state`() {
        let viewModel = makeRawCullViewModel()
        let first = makeGridTestFile("toggle-first.ARW")
        let second = makeGridTestFile("toggle-second.ARW")
        let catalog = URL(fileURLWithPath: "/tmp/toggle-catalog")
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 1, fileIDs: [first.id, second.id])
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            1: makeReviewQueueResult(
                groupID: 1,
                fileIDs: [first.id, second.id],
                confidence: .low,
            )
        ])

        #expect(viewModel.burstWorkflow.toggleBurstGroupReviewed(groupID: 1))
        #expect(viewModel.burstWorkflow.burstAnalysisResults[1]?.reviewState == .reviewed)

        #expect(!viewModel.burstWorkflow.toggleBurstGroupReviewed(groupID: 1))
        #expect(viewModel.burstWorkflow.burstAnalysisResults[1]?.reviewState.rawValue == BurstReviewState.none.rawValue)
        #expect(viewModel.burstWorkflow.reviewStateSnapshots(catalog: catalog, files: [first, second]).isEmpty)

        #expect(viewModel.burstWorkflow.toggleBurstGroupDeferred(groupID: 1))
        #expect(viewModel.burstWorkflow.burstAnalysisResults[1]?.reviewState == .deferred)

        #expect(!viewModel.burstWorkflow.toggleBurstGroupDeferred(groupID: 1))
        #expect(viewModel.burstWorkflow.burstAnalysisResults[1]?.reviewState.rawValue == BurstReviewState.none.rawValue)
        #expect(viewModel.burstWorkflow.reviewStateSnapshots(catalog: catalog, files: [first, second]).isEmpty)
    }

    @Test(.tags(.smoke))
    func `reviewed and deferred groups leave the needs review queue immediately`() {
        let reviewedFiles = [makeGridTestFile("reviewed-first.ARW"), makeGridTestFile("reviewed-second.ARW")]
        let deferredFiles = [makeGridTestFile("deferred-first.ARW"), makeGridTestFile("deferred-second.ARW")]
        let viewModel = makeRawCullViewModel()
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 1, fileIDs: reviewedFiles.map(\.id)),
            BurstGroup(id: 2, fileIDs: deferredFiles.map(\.id))
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            1: makeReviewQueueResult(
                groupID: 1,
                fileIDs: reviewedFiles.map(\.id),
                confidence: .low,
            ),
            2: makeReviewQueueResult(
                groupID: 2,
                fileIDs: deferredFiles.map(\.id),
                confidence: .low,
            )
        ])
        viewModel.burstWorkflow.burstReviewQueueFilter = .needsReview

        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [1, 2])

        viewModel.burstWorkflow.markBurstGroupReviewed(groupID: 1)

        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [2])

        viewModel.burstWorkflow.deferBurstGroup(groupID: 2)

        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.isEmpty)
    }

    @Test
    func `singleton groups have a separate queue from all bursts`() {
        let viewModel = makeRawCullViewModel()
        let singleton = makeGridTestFile("single.ARW")
        let first = makeGridTestFile("burst-a.ARW")
        let second = makeGridTestFile("burst-b.ARW")
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: [singleton.id]),
            BurstGroup(id: 1, fileIDs: [first.id, second.id])
        ]
        viewModel.burstWorkflow.burstReviewSession.replaceRankings([
            0: makeReviewQueueResult(
                groupID: 0,
                fileIDs: [singleton.id],
                confidence: .low,
            ),
            1: makeReviewQueueResult(
                groupID: 1,
                fileIDs: [first.id, second.id],
                confidence: .low,
            )
        ])

        #expect(viewModel.burstWorkflow.burstReviewSummary.needsReview == 1)
        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [1])

        viewModel.burstWorkflow.burstReviewQueueFilter = .singleImages
        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [0])

        viewModel.burstWorkflow.burstReviewQueueFilter = .needsReview
        #expect(viewModel.burstWorkflow.filteredBurstGroupsForReviewQueue.map(\.id) == [1])
    }
}
