import Foundation
import PhotoAnalysisKit
@testable import RawCull
import RawCullCore
import Testing

/// Cancelling burst preparation must stop the work, and lose no groups or review marks.
@MainActor
struct BurstPreparationCancelTests {
    private final class Store {
        var snapshot: BurstAnalysisCacheSnapshot?
    }

    private let catalog = ARWSourceCatalog(
        name: "Catalog", url: URL(fileURLWithPath: "/tmp/cancel-\(UUID().uuidString)", isDirectory: true),
    )

    private func makeModel(
        files: [FileItem], store: Store, probe: SimilarityEmbeddingSuspensionProbe,
        sharpnessModel: SharpnessScoringModel = SharpnessScoringModel(),
    ) -> RawCullViewModel {
        let model = makeRawCullViewModel(
            similarityService: SuspendingSimilarityService(probe: probe),
            similarityArtifactStore: makeIsolatedSimilarityArtifactStore(),
            burstAnalysisCacheRepository: TestBurstAnalysisCacheRepository(
                load: { _, _, _, _, _ in store.snapshot },
                migrationLoad: { _ in store.snapshot },
                save: { snapshot, _ in store.snapshot = snapshot },
                delete: { _ in store.snapshot = nil },
            ),
            sharpnessModel: sharpnessModel,
        )
        model.catalog.selectedSource = catalog
        model.catalog.files = files
        model.catalog.scanning = false
        return model
    }

    private func expectIdle(_ model: RawCullViewModel) {
        let workflow = model.burstWorkflow
        #expect(!workflow.isPreparingBurstCatalog)
        #expect(!workflow.isCancellingBurstPreparation)
        #expect(!workflow.isPreparingForReview)
        #expect(workflow.replacedBurstSnapshot == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling the first run leaves the catalog ready to try again`() async {
        let files = [makeCullingTestFile("slow-A.ARW"), makeCullingTestFile("B.ARW")]
        let store = Store()
        let probe = SimilarityEmbeddingSuspensionProbe()
        let model = makeModel(files: files, store: store, probe: probe)
        let workflow = model.burstWorkflow
        let run = Task { await workflow.reindexBurstAnalysis() }
        await probe.waitUntilStarted(1)
        #expect(NextStep.next(for: model.nextStepState) == .preparing(canCancel: true))

        await workflow.cancelBurstPreparation()
        expectIdle(model)
        await probe.releaseAll()
        await run.value
        // The stopped run must not publish anything when it ends.
        expectIdle(model)
        #expect(!workflow.hasCompletedBurstAnalysis)
        #expect(store.snapshot == nil)
        #expect(NextStep.next(for: model.nextStepState) == .findBursts(photos: 2, savedGroups: false, keepers: 0))
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling a re-index brings back the groups and their marks`() async {
        let files = [makeCullingTestFile("slow-A.ARW"), makeCullingTestFile("B.ARW")]
        let store = Store()
        var snapshot = makeBurstSnapshot(
            catalog: catalog.url, files: files, groups: [BurstGroup(id: 0, fileIDs: files.map(\.id))],
            results: [makeCullingBurstResult(groupID: 0, files: files)], reviewStateSnapshots: [],
        )
        snapshot.embeddings = [:]
        snapshot.similarityArtifactSetDigest = BurstAnalysisCache.artifactSetDigest(files: files, artifacts: [:])
        store.snapshot = snapshot
        let probe = SimilarityEmbeddingSuspensionProbe()
        let model = makeModel(files: files, store: store, probe: probe)
        let workflow = model.burstWorkflow
        #expect(await workflow.restoreExistingFullCatalogBurstAnalysis())
        workflow.markBurstGroupReviewed(groupID: 0)

        let run = Task { await workflow.reindexBurstAnalysis() }
        await probe.waitUntilStarted(1)
        #expect(store.snapshot == nil)
        await workflow.cancelBurstPreparation()
        expectIdle(model)
        #expect(store.snapshot != nil)
        #expect(workflow.hasCompletedBurstAnalysis)
        #expect(workflow.burstGroupReviewState(groupID: 0) == .reviewed)

        await probe.releaseAll()
        await run.value
        expectIdle(model)
        #expect(workflow.hasCompletedBurstAnalysis)
        #expect(workflow.burstGroupReviewState(groupID: 0) == .reviewed)
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling during sharpness scoring keeps the compared photos`() async {
        let files = [makeCullingTestFile("A.ARW"), makeCullingTestFile("B.ARW")]
        let store = Store()
        let scoring = SimilarityEmbeddingSuspensionProbe()
        let adapter = RawCullPhotoAnalysisAdapter(inputLoaderOverride: { _, _, _ in
            _ = await scoring.slowFilePayload()
            return nil
        })
        let model = makeModel(
            files: files, store: store, probe: SimilarityEmbeddingSuspensionProbe(),
            sharpnessModel: SharpnessScoringModel(analysisAdapterOverride: adapter),
        )
        let workflow = model.burstWorkflow
        let run = Task { await workflow.reindexBurstAnalysis() }
        await scoring.waitUntilStarted(1)
        await workflow.cancelBurstPreparation()
        expectIdle(model)
        #expect(model.similarityModel.embeddings.count == 2)
        await scoring.releaseAll()
        await run.value
        expectIdle(model)
        #expect(!workflow.hasCompletedBurstAnalysis)
        #expect(store.snapshot == nil)
    }
}
