import Foundation
@testable import RawCull
import RawCullCore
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

@MainActor
struct NextStepTests {
    private func analyzed(_ change: (inout NextStepState) -> Void = { _ in }) -> NextStepState {
        var state = NextStepState(photoCount: 100, hasBurstResults: true)
        change(&state)
        return state
    }

    @Test
    func `preparation leads from a catalog to its burst groups`() {
        #expect(NextStep.next(for: NextStepState(hasCatalog: false)) == .addCatalog)
        #expect(NextStep.next(for: NextStepState(isLoading: true)) == .loading)
        #expect(NextStep.next(for: NextStepState()) == .chooseAnotherFolder)
        #expect(NextStep.next(for: NextStepState(photoCount: 9, isPreparing: true)) == .preparing(canCancel: false))
        #expect(NextStep.next(for: NextStepState(photoCount: 9, keeperCount: 2))
            == .findBursts(photos: 9, savedGroups: false, keepers: 2))
        // Culling without burst groups can also finish.
        #expect(NextStep.next(for: NextStepState(photoCount: 9, keeperCount: 2, keepersAreCopied: true))
            == .finished(count: 2))
    }

    @Test
    func `review goes through open bursts, saved bursts, single images, then copy`() {
        var state = analyzed {
            $0.openBursts = 2
            $0.deferredBursts = 1
            $0.completedBursts = 4
            $0.singleImages = 5
            $0.keeperCount = 3
        }
        #expect(NextStep.next(for: state) == .reviewBursts(open: 2, completed: 4, deferred: 1))
        state.openBursts = 0
        #expect(NextStep.next(for: state) == .decideDeferred(count: 1))
        state.skipsDeferred = true
        #expect(NextStep.next(for: state) == .reviewSingleImages(count: 5))
        state.isReviewingSingleImages = true
        #expect(NextStep.next(for: state) == .finishSingleImages(count: 5))
        state.singleImagesAreReviewed = true
        #expect(NextStep.next(for: state) == .copyKeepers(count: 3))
        state.keepersAreCopied = true
        #expect(NextStep.next(for: state) == .finished(count: 3))
        state.keeperCount = 0
        #expect(NextStep.next(for: state) == .chooseKeepers)
    }

    @Test
    func `the open burst is decided before anything else`() {
        var state = analyzed {
            $0.openBursts = 2
            $0.activeBurst = .init(number: 7)
        }
        #expect(NextStep.next(for: state) == .decideBurst(number: 7, othersOpen: 1, isDeferred: false))
        state.activeBurst = .init(number: 7, isDeferred: true)
        #expect(NextStep.next(for: state) == .decideBurst(number: 7, othersOpen: 2, isDeferred: true))
        state.activeBurst = .init(number: 7, isClosed: true)
        #expect(NextStep.next(for: state) == .nextBurst(open: 2))
        state.openBursts = 0
        state.keeperCount = 1
        #expect(NextStep.next(for: state) == .copyKeepers(count: 1))
    }

    @Test
    func `wording follows the counts`() {
        let one = NextStepPresentation(step: .reviewBursts(open: 1, completed: 2, deferred: 1))
        #expect(one.title == "1 burst left to review")
        #expect(one.detail == "2 of 4 done, 1 saved for later.")
        #expect(NextStepPresentation(step: .copyKeepers(count: 2)).title == "Copy 2 keepers")
    }

    private let catalog = URL(fileURLWithPath: "/tmp/next-step", isDirectory: true)

    private func copyResult(
        dryRun: Bool = false, outcome: CopyOutcome = .success, to destination: String = "/tmp/copied",
    ) -> CopyDataResult {
        CopyDataResult(
            output: [], viewOutput: nil, outcome: outcome,
            operation: CopyOperation(
                dryRun: dryRun, sourceURL: catalog, destinationURL: URL(fileURLWithPath: destination),
            ),
        )
    }

    @Test
    func `only a real copy is recorded, and a new destination starts over`() {
        let model = CullingModel(saveHandler: { _ in })
        model.recordCopy(copyResult(dryRun: true), names: ["a"], reviewEnded: true, in: catalog)
        model.recordCopy(copyResult(outcome: .cancelled), names: ["a"], reviewEnded: true, in: catalog)
        #expect(model.nextStepRecord(in: catalog) == NextStepRecord())
        model.recordCopy(copyResult(), names: ["b"], reviewEnded: true, in: catalog)
        model.recordCopy(copyResult(), names: ["a"], reviewEnded: true, in: catalog)
        #expect(model.nextStepRecord(in: catalog).copiedFileNames == ["a", "b"])
        model.recordCopy(copyResult(to: "/tmp/other"), names: ["a"], reviewEnded: true, in: catalog)
        #expect(model.nextStepRecord(in: catalog).copiedFileNames == ["a"])
    }

    @Test
    func `copies and skips are saved with the ratings, and clearing the catalog forgets them`() async {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCullNextStep-\(UUID().uuidString)/savedfiles.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = CullingModel(saveHandler: { try await WriteSavedFilesJSON.write($0, to: url) })
        model.updateNextStepRecord(in: catalog) {
            $0.skippedDeferredCount = 2
            $0.skippedSingleImageCount = 5
        }
        model.recordCopy(copyResult(), names: ["a"], reviewEnded: false, in: catalog)
        #expect(await model.flushPersistence())

        guard case let .loaded(files) = ReadSavedFilesJSON(savedFilesURL: url).read() else {
            Issue.record("The saved file could not be read")
            return
        }
        let reopened = CullingModel(saveHandler: { _ in }, loadHandler: { .loaded(files) })
        #expect(await reopened.ensureLoaded())
        let record = reopened.nextStepRecord(in: catalog)
        #expect(record == model.nextStepRecord(in: catalog))
        #expect(record.skippedDeferredCount == 2)
        #expect(record.copiedFileNames == ["a"])
        #expect(record.copiedBeforeReviewEnded == true)

        reopened.resetSavedFiles(in: catalog)
        #expect(reopened.nextStepRecord(in: catalog) == NextStepRecord())
    }

    @Test
    func `a reopened catalog is finished only if its review had ended`() {
        var state = NextStepState(
            photoCount: 9, wasAnalyzedBefore: true, keeperCount: 2, keepersAreCopied: true,
        )
        #expect(NextStep.next(for: state) == .finished(count: 2))
        state.copiedBeforeReviewEnded = true
        #expect(NextStep.next(for: state) == .findBursts(photos: 9, savedGroups: true, keepers: 2))
    }

    @Test
    func `skipped single images come back when there are more`() {
        let files = [makeGridTestFile("skip-a.ARW"), makeGridTestFile("skip-b.ARW")]
        let model = makeRawCullViewModel()
        model.catalog.selectedSource = ARWSourceCatalog(name: "Skip", url: catalog)
        model.catalog.files = files
        model.similarityModel.burstGrouping.burstGroups = [BurstGroup(id: 0, fileIDs: [files[0].id])]
        model.performNextStep(.skipSingleImages)
        #expect(model.nextStepState.skipsSingleImages)
        model.similarityModel.burstGrouping.burstGroups.append(BurstGroup(id: 1, fileIDs: [files[1].id]))
        #expect(!model.nextStepState.skipsSingleImages)
    }

    @Test
    func `next open burst starts over so skipped bursts are not missed`() {
        let files = (0 ..< 6).map { makeGridTestFile("next-step-\($0).ARW") }
        let model = makeRawCullViewModel()
        model.catalog.files = files
        model.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: [files[0].id, files[1].id]),
            BurstGroup(id: 1, fileIDs: [files[2].id, files[3].id]),
            BurstGroup(id: 2, fileIDs: [files[4].id, files[5].id])
        ]
        let workflow = model.burstWorkflow
        #expect(workflow.openBurstGroup(groupID: 2))
        workflow.markBurstGroupReviewed(groupID: 2)
        #expect(workflow.openNextOpenBurstGroup())
        #expect(workflow.activeBurstComparisonGroupID == 0)
        workflow.deferBurstGroup(groupID: 0)
        workflow.markBurstGroupReviewed(groupID: 1)
        #expect(!workflow.openNextOpenBurstGroup())
        #expect(workflow.openFirstDeferredBurstGroup())
        #expect(workflow.activeBurstComparisonGroupID == 0)
    }

    @Test
    func `saving the open burst for later goes on and never undoes itself`() {
        let files = (0 ..< 4).map { makeGridTestFile("save-later-\($0).ARW") }
        let model = makeRawCullViewModel()
        model.catalog.selectedSource = ARWSourceCatalog(name: "Later", url: catalog)
        model.catalog.files = files
        model.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: [files[0].id, files[1].id]),
            BurstGroup(id: 1, fileIDs: [files[2].id, files[3].id])
        ]
        let workflow = model.burstWorkflow
        #expect(workflow.openBurstGroup(groupID: 0))

        workflow.saveActiveBurstForLater()
        #expect(workflow.burstGroupReviewState(groupID: 0) == .deferred)
        #expect(workflow.activeBurstComparisonGroupID == 1)

        #expect(workflow.openBurstGroup(groupID: 0))
        workflow.saveActiveBurstForLater()
        #expect(workflow.burstGroupReviewState(groupID: 0) == .deferred)
        #expect(workflow.activeBurstComparisonGroupID == 0)
    }

    @Test
    func `rating one single image leaves the others to review`() {
        let files = [makeGridTestFile("next-single-a.ARW"), makeGridTestFile("next-single-b.ARW")]
        let model = makeRawCullViewModel()
        model.catalog.selectedSource = ARWSourceCatalog(name: "Singles", url: URL(fileURLWithPath: "/tmp/next-singles"))
        model.catalog.files = files
        model.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: [files[0].id]), BurstGroup(id: 1, fileIDs: [files[1].id])
        ]
        model.burstWorkflow.openSingleImages()
        #expect(model.burstWorkflow.activeBurstComparisonGroupID == -1)
        model.culling.updateRatingAndAdvance(for: files[0], rating: 3, in: files)
        #expect(model.burstWorkflow.burstGroupReviewState(groupID: -1) == .none)
        #expect(model.selection.selectedFileID == files[1].id)
    }

    @Test
    func `P photos are keepers, but unrated, rejected and hidden ones are not`() {
        let names = ["p.ARW", "two.ARW", "five.ARW", "rejected.ARW", "unrated.ARW", "scored.ARW"]
        let model = makeRawCullViewModel()
        model.catalog.selectedSource = ARWSourceCatalog(name: "Keepers", url: catalog)
        model.catalog.files = names.map { makeGridTestFile($0) }
        model.catalog.scanning = false
        let store = model.ratings.cullingModel
        store.applyRatings(
            ["p.ARW": 0, "two.ARW": 2, "five.ARW": 5, "rejected.ARW": -1, "gone.ARW": 4], in: catalog,
        )
        // A sharpness score makes a record without a rating.
        store.mergeScoringResults([CullingScoringResult(fileName: "scored.ARW", score: 1, saliencySubject: nil)], in: catalog)
        model.catalogController.rebuildRatingCache()

        #expect(Set(model.catalogController.extractKeeperFileNames()) == ["p.ARW", "two.ARW", "five.ARW"])
        #expect(model.nextStepState.keeperCount == 3)
        // Tagged photos, used as input for AI Review, still need stars.
        #expect(Set(model.catalogController.extractTaggedfilenames()) == ["two.ARW", "five.ARW"])
    }
}
