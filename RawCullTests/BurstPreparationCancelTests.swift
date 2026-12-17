import Foundation
import PhotoAIContracts
import PhotoAnalysisKit
@testable import RawCull
import RawCullCore
import Synchronization
import Testing

/// Records which photos are compared.
private final nonisolated class RecordingSimilarityService: RawCullSimilarityServicing {
    let backendDescriptor = similarityTestBackendDescriptor
    private let base: SuspendingSimilarityService
    private let names = Mutex<[String]>([])

    init(probe: SimilarityEmbeddingSuspensionProbe) {
        base = SuspendingSimilarityService(probe: probe)
    }

    func takeNames() -> [String] {
        names.withLock { recorded in
            defer { recorded = [] }
            return recorded
        }
    }

    func index(
        sources: [AIImageSource],
        maxPixelSize: Int,
        progress: (@Sendable (RawCullSimilarityIndexingProgress) async -> Void)?,
    ) async throws -> RawCullSimilarityIndexingOutput {
        names.withLock { $0 += sources.map(\.url.lastPathComponent) }
        return try await base.index(sources: sources, maxPixelSize: maxPixelSize, progress: progress)
    }

    func distance(from left: SimilarityArtifact, to right: SimilarityArtifact) throws -> Float? {
        try base.distance(from: left, to: right)
    }
}

private nonisolated struct CancelTestSearchService: RawCullSemanticSearchServicing {
    let backendDescriptor = similarityTestBackendDescriptor

    func rank(
        query _: String, candidates _: [RawCullSemanticSearchCandidate],
    ) async throws -> RawCullSemanticSearchOutput {
        throw RawCullSemanticSearchError.noCompatibleArtifacts
    }
}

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

    @Test(.timeLimit(.minutes(1)))
    func `finding bursts again compares only the photos left, and a re-index compares all`() async throws {
        let batch = SimilarityScoringModel.indexingBatchSize
        // Changed photos are recognised by their size and date on disk, so the files must exist.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCullReuse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func makeFile(_ name: String) throws -> FileItem {
            let url = folder.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return FileItem(
                url: url, name: name, size: 1, dateModified: Date(timeIntervalSince1970: 0),
                exifData: nil, afFocusNormalized: nil,
            )
        }
        let first = try (0 ..< batch).map { try makeFile("fast-\($0).ARW") }
        let rest = try [makeFile("slow.ARW"), makeFile("last.ARW")]
        let files = first + rest
        let probe = SimilarityEmbeddingSuspensionProbe()
        let service = RecordingSimilarityService(probe: probe)
        let model = makeRawCullViewModel(
            similarityService: service,
            semanticSearchCapability: .ready(location: nil, backend: similarityTestBackendDescriptor),
            semanticSearchService: CancelTestSearchService(),
            similarityArtifactStore: makeIsolatedSimilarityArtifactStore(),
            burstAnalysisCacheRepository: TestBurstAnalysisCacheRepository(),
        )
        model.catalog.selectedSource = catalog
        model.catalog.files = files
        let workflow = model.burstWorkflow

        let run = Task { await workflow.reindexBurstAnalysis(reusesComparedPhotos: true) }
        await probe.waitUntilStarted(1)
        await workflow.cancelBurstPreparation()
        await probe.releaseAll()
        await run.value
        #expect(service.takeNames().count == files.count)

        await workflow.reindexBurstAnalysis(reusesComparedPhotos: true)
        #expect(service.takeNames() == rest.map(\.name))
        #expect(model.similarityModel.embeddings.count == files.count)
        #expect(workflow.hasCompletedBurstAnalysis)
        // Search covers the reused photos too.
        #expect(model.semanticSearchFeature.indexedFileCount == files.count)

        // A changed photo is compared again.
        try Data([1, 2]).write(to: files[0].url)
        await workflow.reindexBurstAnalysis(reusesComparedPhotos: true)
        #expect(service.takeNames() == ["fast-0.ARW"])

        await workflow.reindexBurstAnalysis()
        #expect(service.takeNames().count == files.count)
    }
}
