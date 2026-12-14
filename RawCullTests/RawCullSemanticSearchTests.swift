import Foundation
import Observation
import PhotoAIContracts
@testable import RawCull
import RawCullCore
import Synchronization
import Testing

private nonisolated let semanticTestBackend = SimilarityBackendDescriptor(
    backend: "clip",
    modelFingerprint: "semantic-test-model-v1",
    representation: "float32-l2-normalized",
    preprocessingVersion: "semantic-test-preprocess-v1",
    normalizationVersion: "semantic-test-normalization-v1",
    configurationVersion: "semantic-test-config-v1",
)

private nonisolated let visionOnlyTestBackend = SimilarityBackendDescriptor(
    backend: "vision-feature-print",
    modelFingerprint: "vision-test-model-v1",
    representation: "vision-feature-print",
    preprocessingVersion: "vision-test-preprocess-v1",
    normalizationVersion: "vision-test-normalization-v1",
    configurationVersion: "vision-test-config-v1",
)

private nonisolated let semanticTestTextDescriptor = TextEmbeddingDescriptor(
    backend: semanticTestBackend,
    dimensions: 2,
    tokenizerVersion: "semantic-test-tokenizer-v1",
)

private enum SemanticTestError: Error {
    case textProviderFailed
    case artifactFailed
}

private actor SemanticTestTextProvider: TextEmbeddingProviding {
    nonisolated let backendDescriptor: SimilarityBackendDescriptor
    private let shouldFail: Bool
    private var recordedQueries: [String] = []

    init(
        backendDescriptor: SimilarityBackendDescriptor = semanticTestBackend,
        shouldFail: Bool = false,
    ) {
        self.backendDescriptor = backendDescriptor
        self.shouldFail = shouldFail
    }

    func embedding(for text: String) async throws -> TextEmbedding {
        recordedQueries.append(text)
        if shouldFail {
            throw SemanticTestError.textProviderFailed
        }
        return try TextEmbedding(
            descriptor: TextEmbeddingDescriptor(
                backend: backendDescriptor,
                dimensions: semanticTestTextDescriptor.dimensions,
                tokenizerVersion: semanticTestTextDescriptor.tokenizerVersion,
            ),
            values: [1, 0],
        )
    }

    func queries() -> [String] {
        recordedQueries
    }
}

private nonisolated struct SemanticPayloadComparator: ImageTextSimilarityComparing {
    let backendDescriptor: SimilarityBackendDescriptor

    init(backendDescriptor: SimilarityBackendDescriptor = semanticTestBackend) {
        self.backendDescriptor = backendDescriptor
    }

    func similarity(
        image: SimilarityArtifact,
        text _: TextEmbedding,
    ) throws -> Float {
        guard let value = image.payload.first else {
            throw SemanticTestError.artifactFailed
        }
        if value == .max {
            throw SemanticTestError.artifactFailed
        }
        return Float(value) / 100
    }
}

private actor SemanticSearchGate {
    private struct Pending {
        let candidates: [RawCullSemanticSearchCandidate]
        let continuation: CheckedContinuation<RawCullSemanticSearchOutput, Never>
    }

    private var pending: [String: Pending] = [:]

    func suspend(
        query: String,
        candidates: [RawCullSemanticSearchCandidate],
    ) async -> RawCullSemanticSearchOutput {
        await withCheckedContinuation { continuation in
            pending[query] = Pending(
                candidates: candidates,
                continuation: continuation,
            )
        }
    }

    func waitUntilStarted(_ query: String) async {
        while pending[query] == nil {
            await Task.yield()
        }
    }

    func release(_ query: String, score: Float) {
        guard let pending = pending.removeValue(forKey: query) else { return }
        let matches = pending.candidates.map {
            RawCullSemanticSearchMatch(fileID: $0.fileID, score: score)
        }
        pending.continuation.resume(
            returning: RawCullSemanticSearchOutput(
                query: query,
                textEmbeddingDescriptor: semanticTestTextDescriptor,
                matches: matches,
                compatibleArtifactCount: matches.count,
                incompatibleArtifactCount: 0,
                failures: [],
            ),
        )
    }
}

private nonisolated struct GatedSemanticSearchService: RawCullSemanticSearchServicing {
    let backendDescriptor = semanticTestBackend
    let gate: SemanticSearchGate

    func rank(
        query: String,
        candidates: [RawCullSemanticSearchCandidate],
    ) async throws -> RawCullSemanticSearchOutput {
        await gate.suspend(query: query, candidates: candidates)
    }
}

private struct SemanticCatalogFixture {
    let root: URL
    let store: PerFileAnalysisArtifactStore
    let files: [FileItem]

    init(names: [String]) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
        )
        self.root = root
        self.store = PerFileAnalysisArtifactStore(
            storageDirectory: root.appendingPathComponent(
                "Similarity",
                isDirectory: true,
            ),
        )
        self.files = try names.enumerated().map { offset, name in
            let url = root.appendingPathComponent(name)
            try Data([UInt8(offset + 1)]).write(to: url, options: .atomic)
            let values = try url.resourceValues(forKeys: [
                .fileSizeKey,
                .contentModificationDateKey
            ])
            return FileItem(
                url: url,
                name: name,
                size: Int64(values.fileSize ?? 0),
                dateModified: values.contentModificationDate ?? .distantPast,
                exifData: nil,
                afFocusNormalized: nil,
            )
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    func persistCLIPArtifacts(values: [UInt8]) async {
        var artifacts: [UUID: SimilarityArtifact] = [:]
        var sources: [UUID: AIImageSource] = [:]
        for (offset, value) in values.enumerated()
            where files.indices.contains(offset) {
            let file = files[offset]
            let source = SimilarityScoringModel.source(for: file)
            sources[file.id] = source
            artifacts[file.id] = semanticArtifact(
                source: source,
                backend: semanticTestBackend,
                value: value,
            )
        }
        _ = await store.upsert(
            artifacts: artifacts,
            sources: sources,
            pipeline: SimilarityScoringModel.artifactPipelineSignature,
        )
    }
}

private nonisolated func semanticArtifact(
    source: AIImageSource,
    backend: SimilarityBackendDescriptor,
    value: UInt8,
) -> SimilarityArtifact {
    SimilarityArtifact(
        descriptor: SimilarityArtifactDescriptor(
            backend: backend,
            dimensions: 2,
            sourceFingerprint: SourceFingerprint(source: source),
        ),
        payload: Data([value]),
    )
}

private nonisolated func semanticCandidate(
    id: UUID = UUID(),
    name: String,
    order: Int,
    backend: SimilarityBackendDescriptor = semanticTestBackend,
    value: UInt8,
) -> RawCullSemanticSearchCandidate {
    let source = AIImageSource(
        id: id,
        url: URL(fileURLWithPath: "/tmp/\(name)"),
        displayName: name,
    )
    return RawCullSemanticSearchCandidate(
        fileID: id,
        fileName: name,
        catalogOrder: order,
        artifact: semanticArtifact(
            source: source,
            backend: backend,
            value: value,
        ),
    )
}

private actor SemanticHydrationGateStore: SimilarityArtifactStoring {
    private var pending: CheckedContinuation<PerFileAnalysisArtifactLoadResult, Never>?
    private var startedWaiter: CheckedContinuation<Void, Never>?

    func waitUntilLoading() async {
        if pending != nil {
            return
        }
        await withCheckedContinuation { startedWaiter = $0 }
    }

    func load(
        sources _: [AIImageSource],
        allowedBackends _: [SimilarityBackendDescriptor],
        pipeline _: SimilarityArtifactPipelineSignature,
    ) async -> PerFileAnalysisArtifactLoadResult {
        await withCheckedContinuation {
            pending = $0
            startedWaiter?.resume()
            startedWaiter = nil
        }
    }

    func release(_ artifacts: [UUID: SimilarityArtifact]) {
        pending?.resume(returning: PerFileAnalysisArtifactLoadResult(artifacts: artifacts, misses: []))
        pending = nil
    }

    func upsert(
        artifacts _: [UUID: SimilarityArtifact],
        sources _: [UUID: AIImageSource],
        pipeline _: SimilarityArtifactPipelineSignature,
    ) async -> PerFileAnalysisArtifactCommitResult {
        PerFileAnalysisArtifactCommitResult(committedSourceIDs: [], failures: [], wasCancelled: false)
    }

    func remove(
        source _: AIImageSource,
        backend _: SimilarityBackendDescriptor,
        pipeline _: SimilarityArtifactPipelineSignature,
    ) async {}
}

@Suite("RawCull semantic search", .tags(.smoke))
struct RawCullSemanticSearchTests {
    @MainActor
    @Test
    func `Semantic artifact handoffs preserve merge rules and observable facade revisions`() async throws {
        let fixture = try SemanticCatalogFixture(names: ["one.raw"])
        defer { fixture.remove() }
        let service = RawCullCLIPSemanticSearchService(
            textProvider: SemanticTestTextProvider(), comparator: SemanticPayloadComparator(),
        )
        let model = SimilarityScoringModel(
            semanticSearchCapability: .ready(location: nil, backend: semanticTestBackend),
            semanticSearchService: service, artifactStore: fixture.store,
        )
        let semantic = model.semanticSearchModel
        let file = try #require(fixture.files.first)
        let source = SimilarityScoringModel.source(for: file)
        let sources = [file.id: source]
        func accept(_ value: UInt8, preserve: Bool, backend: SimilarityBackendDescriptor = semanticTestBackend) {
            semantic.acceptArtifacts(
                [file.id: semanticArtifact(source: source, backend: backend, value: value)],
                sources: sources, preservingExisting: preserve, catalogFileCount: 1,
            )
        }
        accept(50, preserve: false)
        accept(90, preserve: true)
        let observed = Mutex(false)
        withObservationTracking {
            _ = model.semanticSearchModel.semanticSearchState
        } onChange: {
            observed.withLock { $0 = true }
        }
        let revision = model.gridContentRevision
        await model.semanticSearchModel.rankSemantically(query: "bird", files: fixture.files)
        #expect(observed.withLock { $0 })
        #expect(model.gridContentRevision > revision)
        #expect(model.semanticSearchModel.semanticScores[file.id] == 0.5)
        accept(90, preserve: false)
        accept(10, preserve: false, backend: visionOnlyTestBackend)
        await model.semanticSearchModel.rankSemantically(query: "bird", files: fixture.files)
        #expect(model.semanticSearchModel.semanticScores[file.id] == 0.9)
        let state = model.semanticSearchModel.semanticSearchState
        let selection = model.semanticSearchModel.semanticResultOrder
        _ = await model.semanticSearchModel.classifySubjects(in: fixture.files)
        #expect(model.semanticSearchModel.semanticSearchState == state)
        #expect(model.semanticSearchModel.semanticResultOrder == selection)
        model.semanticSearchModel.clearSemanticSearch()
        #expect(model.semanticSearchModel.semanticIndexedFileCount == 1)
        model.reset()
        #expect(model.semanticSearchModel === semantic)
        #expect(model.semanticSearchModel.semanticIndexedFileCount == 0)
    }

    @MainActor
    @Test
    func `Semantic configuration replacement rejects an in-flight hydration completion`() async throws {
        let fixture = try SemanticCatalogFixture(names: ["one.raw"])
        defer { fixture.remove() }
        let store = SemanticHydrationGateStore()
        let service = RawCullCLIPSemanticSearchService(
            textProvider: SemanticTestTextProvider(), comparator: SemanticPayloadComparator(),
        )
        let model = SimilarityScoringModel(
            semanticSearchCapability: .ready(location: nil, backend: semanticTestBackend),
            semanticSearchService: service, artifactStore: store,
        )
        let task = Task { await model.semanticSearchModel.hydrateSemanticArtifacts(fixture.files) }
        await store.waitUntilLoading()
        model.semanticSearchModel.setSemanticSearchCapability(.unavailable(reason: "removed", expectedLocations: []), service: nil)
        let file = try #require(fixture.files.first)
        await store.release([file.id: semanticArtifact(
            source: SimilarityScoringModel.source(for: file), backend: semanticTestBackend, value: 90,
        )])
        #expect(await task.value == 0)
        #expect(model.semanticSearchModel.semanticIndexedFileCount == 0)
        #expect(model.semanticSearchModel.semanticCatalogFileCount == 0)
        #expect(model.semanticSearchModel.semanticSearchState == .idle)
        #expect(model.semanticSearchModel.semanticSearchBackendDescriptor == nil)
    }

    @Test
    func `Literal query encodes once, excludes Vision, isolates failures, and ranks deterministically`() async throws {
        let provider = SemanticTestTextProvider()
        let service = RawCullCLIPSemanticSearchService(
            textProvider: provider,
            comparator: SemanticPayloadComparator(),
        )
        let firstTie = semanticCandidate(name: "b.raw", order: 0, value: 50)
        let secondTie = semanticCandidate(name: "a.raw", order: 1, value: 50)
        let strongest = semanticCandidate(name: "c.raw", order: 2, value: 90)
        let vision = semanticCandidate(
            name: "vision.raw",
            order: 3,
            backend: visionOnlyTestBackend,
            value: 99,
        )
        let malformed = semanticCandidate(
            name: "malformed.raw",
            order: 4,
            value: .max,
        )

        let output = try await service.rank(
            query: "  red fox at dusk  ",
            candidates: [firstTie, secondTie, strongest, vision, malformed],
        )

        #expect(await provider.queries() == ["red fox at dusk"])
        #expect(output.query == "red fox at dusk")
        #expect(output.textEmbeddingDescriptor == semanticTestTextDescriptor)
        #expect(output.matches.map(\.fileID) == [
            strongest.fileID,
            firstTie.fileID,
            secondTie.fileID
        ])
        #expect(output.compatibleArtifactCount == 4)
        #expect(output.incompatibleArtifactCount == 1)
        #expect(output.failures.map(\.fileID) == [malformed.fileID])
    }

    @Test
    func `Empty query and Vision-only snapshots are distinct typed failures`() async {
        let provider = SemanticTestTextProvider()
        let service = RawCullCLIPSemanticSearchService(
            textProvider: provider,
            comparator: SemanticPayloadComparator(),
        )

        await #expect(throws: RawCullSemanticSearchError.emptyQuery) {
            try await service.rank(query: " \n ", candidates: [])
        }
        await #expect(throws: RawCullSemanticSearchError.noCompatibleArtifacts) {
            try await service.rank(
                query: "wildlife",
                candidates: [
                    semanticCandidate(
                        name: "vision.raw",
                        order: 0,
                        backend: visionOnlyTestBackend,
                        value: 90,
                    )
                ],
            )
        }
        #expect(await provider.queries().isEmpty)
    }

    @MainActor
    @Test
    func `Large searches show the top twenty and can expand all results`() async throws {
        let names = (1 ... 25).map {
            let suffix = $0 < 10 ? "0\($0)" : "\($0)"
            return "image-\(suffix).raw"
        }
        let fixture = try SemanticCatalogFixture(names: names)
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: Array(1 ... 25))
        let service = RawCullCLIPSemanticSearchService(
            textProvider: SemanticTestTextProvider(),
            comparator: SemanticPayloadComparator(),
        )
        let model = SimilarityScoringModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: service,
            artifactStore: fixture.store,
        )
        let feature = RawCullSemanticSearchFeature(similarityModel: model)
        #expect(await model.semanticSearchModel.hydrateSemanticArtifacts(fixture.files) == 25)

        await model.semanticSearchModel.rankSemantically(
            query: "bird in flight",
            files: fixture.files,
        )

        var summary = try #require(model.semanticSearchModel.semanticSearchState.resultSummary)
        #expect(summary.resultCount == 20)
        #expect(summary.rankedImageCount == 25)
        #expect(summary.hiddenRankedImageCount == 5)
        #expect(model.semanticSearchModel.semanticResultOrder.count == 20)
        #expect(model.semanticSearchModel.semanticSearchProgress == .scoring(
            query: "bird in flight",
            completedCount: 25,
            candidateCount: 25,
        ))
        #expect(feature.resultSummary == summary)
        #expect(feature.orderedResultIDs.count == 20)
        #expect(feature.presentation.activity == .results(summary))
        let strongestEvidence = try #require(
            feature.resultEvidence(for: feature.orderedResultIDs[0]),
        )
        #expect(strongestEvidence.rank == 1)
        #expect(strongestEvidence.score == 0.25)

        model.semanticSearchModel.setSemanticSearchShowsAllResults(true)
        summary = try #require(model.semanticSearchModel.semanticSearchState.resultSummary)
        #expect(summary.resultCount == 25)
        #expect(summary.hiddenRankedImageCount == 0)
        #expect(model.semanticSearchModel.semanticResultOrder.count == 25)

        model.semanticSearchModel.setSemanticSearchShowsAllResults(false)
        summary = try #require(model.semanticSearchModel.semanticSearchState.resultSummary)
        #expect(summary.resultCount == 20)
        #expect(summary.hiddenRankedImageCount == 5)
        #expect(model.semanticSearchModel.semanticResultOrder.count == 20)
    }

    @MainActor
    @Test
    func `Show all updates the admitted RawCull grid without rerunning CLIP`() async throws {
        let names = (1 ... 25).map { "catalog-\($0).raw" }
        let fixture = try SemanticCatalogFixture(names: names)
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: Array(1 ... 25))
        let provider = SemanticTestTextProvider()
        let service = RawCullCLIPSemanticSearchService(
            textProvider: provider,
            comparator: SemanticPayloadComparator(),
        )
        let viewModel = makeRawCullViewModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: service,
            similarityArtifactStore: fixture.store,
        )
        viewModel.catalog.files = fixture.files
        viewModel.catalog.filteredFiles = fixture.files
        await viewModel.semanticSearchFeature.search(for: " \n ")
        #expect(await provider.queries().isEmpty)
        #expect(viewModel.semanticSearchFeature.state == .idle)
        #expect(
            await viewModel.similarityModel.semanticSearchModel.hydrateSemanticArtifacts(
                fixture.files,
            ) == 25,
        )

        await viewModel.semanticSearchFeature.search(for: "wildlife")
        #expect(viewModel.catalog.filteredFiles.count == 20)
        #expect(await provider.queries() == ["wildlife"])

        await viewModel.semanticSearchFeature.setShowsAllResults(true)
        #expect(viewModel.catalog.filteredFiles.count == 25)
        #expect(await provider.queries() == ["wildlife"])

        await viewModel.semanticSearchFeature.setShowsAllResults(false)
        #expect(viewModel.catalog.filteredFiles.count == 20)
        #expect(await provider.queries() == ["wildlife"])
    }

    @MainActor
    @Test
    func `Clear restores the catalog without discarding the scoped burst index`() async throws {
        let names = (1 ... 25).map { "scope-\($0).raw" }
        let fixture = try SemanticCatalogFixture(names: names)
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: Array(1 ... 25))
        let provider = SemanticTestTextProvider()
        let service = RawCullCLIPSemanticSearchService(
            textProvider: provider,
            comparator: SemanticPayloadComparator(),
        )
        let viewModel = makeRawCullViewModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: service,
            similarityArtifactStore: fixture.store,
        )
        viewModel.catalog.files = fixture.files
        viewModel.catalog.filteredFiles = fixture.files
        #expect(
            await viewModel.similarityModel.semanticSearchModel.hydrateSemanticArtifacts(
                fixture.files,
            ) == 25,
        )

        await viewModel.semanticSearchFeature.search(for: "wildlife")
        #expect(viewModel.catalog.filteredFiles.count == 20)
        #expect(viewModel.catalogController.activeCatalogFiles.count == 20)

        await viewModel.semanticSearchFeature.adjustSelection(by: -13)

        let selectedIDs = Set(viewModel.catalog.filteredFiles.map(\.id))
        #expect(viewModel.catalog.filteredFiles.count == 7)
        #expect(Set(viewModel.catalogController.activeCatalogFiles.map(\.id)) == selectedIDs)
        #expect(Set(viewModel.burstWorkflow.burstAnalysisTargetFiles.map(\.id)) == selectedIDs)
        #expect(Set(viewModel.catalogController.sharpnessScoringTargetFiles.map(\.id)) == selectedIDs)
        #expect(viewModel.catalogController.sharpnessScoringTargetCount == selectedIDs.count)
        #expect(await provider.queries() == ["wildlife"])

        let selectedFile = try #require(viewModel.catalog.filteredFiles.first)
        let outsideFile = try #require(
            fixture.files.first { !selectedIDs.contains($0.id) },
        )
        viewModel.selection.selectedFileIDs = [selectedFile.id, outsideFile.id]
        viewModel.selection.selectedFileID = outsideFile.id
        viewModel.selection.comparisonFileIDs = [selectedFile.id, outsideFile.id]
        viewModel.navigation.mainViewMode = .comparisonGrid

        await viewModel.semanticSearchFeature.adjustSelection(by: -1)

        #expect(viewModel.catalog.filteredFiles.count == 6)
        #expect(viewModel.selection.selectedFileIDs == [selectedFile.id])
        #expect(viewModel.selection.selectedFileID == viewModel.catalog.filteredFiles.first?.id)
        #expect(viewModel.selection.comparisonFileIDs.isEmpty)
        #expect(viewModel.navigation.mainViewMode == .similarityGrid)
        #expect(await provider.queries() == ["wildlife"])

        await viewModel.semanticSearchFeature.adjustSelection(by: 1)

        #expect(viewModel.catalog.filteredFiles.count == 7)
        #expect(viewModel.catalogController.activeCatalogFiles.count == 7)
        #expect(await provider.queries() == ["wildlife"])

        let scopedFiles = viewModel.catalogController.activeCatalogFiles
        viewModel.burstWorkflow.completedBurstAnalysisContext = CompletedBurstAnalysisContext(
            catalog: fixture.root,
            orderedFileIDs: scopedFiles.map(\.id),
            orderedFilePaths: scopedFiles.map(\.url.path),
            similaritySignature: viewModel.currentBurstSimilaritySignature,
            generation: viewModel.burstAnalysisGeneration,
        )
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(id: 0, fileIDs: scopedFiles.map(\.id))
        ]

        await viewModel.semanticSearchFeature.clear()

        #expect(viewModel.catalogController.activeCatalogFiles.count == fixture.files.count)
        #expect(
            viewModel.burstWorkflow.completedBurstAnalysisContext
                == CompletedBurstAnalysisContext(
                    catalog: fixture.root,
                    orderedFileIDs: scopedFiles.map(\.id),
                    orderedFilePaths: scopedFiles.map(\.url.path),
                    similaritySignature: viewModel.currentBurstSimilaritySignature,
                    generation: viewModel.burstAnalysisGeneration,
                ),
        )
        #expect(
            viewModel.similarityModel.burstGrouping.burstGroups
                == [BurstGroup(id: 0, fileIDs: scopedFiles.map(\.id))],
        )
    }

    @MainActor
    @Test
    func `Semantic selection scopes existing burst groups`() async throws {
        let fixture = try SemanticCatalogFixture(
            names: ["one.raw", "two.raw", "three.raw", "four.raw"],
        )
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: [10, 20, 30, 40])
        let viewModel = makeRawCullViewModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: RawCullCLIPSemanticSearchService(
                textProvider: SemanticTestTextProvider(),
                comparator: SemanticPayloadComparator(),
            ),
            similarityArtifactStore: fixture.store,
        )
        viewModel.catalog.files = fixture.files
        viewModel.catalog.filteredFiles = fixture.files
        viewModel.catalog.selectedSource = ARWSourceCatalog(
            name: "Semantic fixture",
            url: fixture.root,
        )
        #expect(
            await viewModel.similarityModel.semanticSearchModel.hydrateSemanticArtifacts(
                fixture.files,
            ) == 4,
        )
        await viewModel.semanticSearchFeature.search(for: "wildlife")
        await viewModel.semanticSearchFeature.adjustSelection(by: -2)

        let selected = viewModel.catalog.filteredFiles
        let outside = try #require(
            fixture.files.first { candidate in
                !selected.contains(where: { $0.id == candidate.id })
            },
        )
        viewModel.similarityModel.burstGrouping.burstGroups = [
            BurstGroup(
                id: 1,
                fileIDs: [selected[0].id, outside.id],
            ),
            BurstGroup(
                id: 2,
                fileIDs: selected.map(\.id),
            ),
            BurstGroup(id: 3, fileIDs: [outside.id])
        ]
        viewModel.burstWorkflow.completedBurstAnalysisContext = CompletedBurstAnalysisContext(
            catalog: fixture.root,
            orderedFileIDs: fixture.files.map(\.id),
            orderedFilePaths: fixture.files.map(\.url.path),
            similaritySignature: viewModel.currentBurstSimilaritySignature,
            generation: viewModel.burstAnalysisGeneration,
        )

        #expect(viewModel.burstWorkflow.burstGroupsInActiveCatalogScope == [
            BurstGroup(id: 1, fileIDs: [selected[0].id]),
            BurstGroup(id: 2, fileIDs: selected.map(\.id))
        ])
        #expect(viewModel.burstWorkflow.canUseExistingBurstGroupIndexForActiveScope)
    }

    @MainActor
    @Test
    func `Preparing a reindex resets selection and restores the full catalog`() async throws {
        let names = (1 ... 25).map { "reindex-\($0).raw" }
        let fixture = try SemanticCatalogFixture(names: names)
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: Array(1 ... 25))
        let viewModel = makeRawCullViewModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: RawCullCLIPSemanticSearchService(
                textProvider: SemanticTestTextProvider(),
                comparator: SemanticPayloadComparator(),
            ),
            similarityArtifactStore: fixture.store,
        )
        viewModel.catalog.files = fixture.files
        viewModel.catalog.filteredFiles = fixture.files
        viewModel.selection.selectedFileIDs = Set(fixture.files.prefix(2).map(\.id))
        #expect(
            await viewModel.similarityModel.semanticSearchModel.hydrateSemanticArtifacts(
                fixture.files,
            ) == 25,
        )
        await viewModel.semanticSearchFeature.search(for: "wildlife")
        #expect(viewModel.catalogController.activeCatalogFiles.count == 20)

        viewModel.selection.selectedFileIDs = Set(fixture.files.prefix(2).map(\.id))
        await viewModel.burstWorkflow.prepareForFullCatalogReindex()

        #expect(viewModel.similarityModel.semanticSearchModel.semanticSearchState == .idle)
        #expect(viewModel.selection.selectedFileIDs.isEmpty)
        #expect(viewModel.catalogController.activeCatalogFiles.count == 25)
        #expect(viewModel.catalog.filteredFiles.count == 25)
        #expect(viewModel.fullCatalogBurstAnalysisFiles.count == 25)
    }

    @MainActor
    @Test
    func `A superseded query cannot overwrite the newer result`() async throws {
        let fixture = try SemanticCatalogFixture(names: ["one.raw"])
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: [50])
        let gate = SemanticSearchGate()
        let service = GatedSemanticSearchService(gate: gate)
        let viewModel = makeRawCullViewModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: service,
            similarityArtifactStore: fixture.store,
        )
        viewModel.catalog.files = fixture.files
        viewModel.catalog.filteredFiles = fixture.files
        #expect(await viewModel.similarityModel.semanticSearchModel.hydrateSemanticArtifacts(fixture.files) == 1)

        let oldTask = Task {
            await viewModel.semanticSearchFeature.search(for: "old")
        }
        await gate.waitUntilStarted("old")
        let newTask = Task {
            await viewModel.semanticSearchFeature.search(for: "new")
        }
        await gate.waitUntilStarted("new")

        await gate.release("new", score: 0.9)
        await newTask.value
        await gate.release("old", score: 0.1)
        await oldTask.value

        let summary = try #require(viewModel.semanticSearchFeature.resultSummary)
        #expect(summary.query == "new")
        #expect(
            viewModel.semanticSearchFeature
                .resultEvidence(for: fixture.files[0].id)?.score == 0.9,
        )
        #expect(viewModel.catalog.filteredFiles.map(\.id) == fixture.files.map(\.id))
    }

    @MainActor
    @Test
    func `Cancellation returns to idle and ignores a late provider response`() async throws {
        let fixture = try SemanticCatalogFixture(names: ["one.raw"])
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: [50])
        let gate = SemanticSearchGate()
        let service = GatedSemanticSearchService(gate: gate)
        let viewModel = makeRawCullViewModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: service,
            similarityArtifactStore: fixture.store,
        )
        viewModel.catalog.files = fixture.files
        viewModel.catalog.filteredFiles = fixture.files
        #expect(await viewModel.similarityModel.semanticSearchModel.hydrateSemanticArtifacts(fixture.files) == 1)

        let searchTask = Task {
            await viewModel.semanticSearchFeature.search(for: "cancel me")
        }
        await gate.waitUntilStarted("cancel me")
        #expect(
            viewModel.semanticSearchFeature.state == .searching(query: "cancel me"),
        )

        await viewModel.semanticSearchFeature.cancel()
        #expect(viewModel.semanticSearchFeature.state == .idle)
        #expect(viewModel.catalog.filteredFiles == fixture.files)

        await gate.release("cancel me", score: 0.9)
        await searchTask.value
        #expect(viewModel.semanticSearchFeature.state == .idle)
        #expect(viewModel.semanticSearchFeature.selectedFileIDs.isEmpty)
        #expect(viewModel.catalog.filteredFiles == fixture.files)
    }

    @MainActor
    @Test
    func `Cached-only ranking composes with rating filters and clear restores catalog order`() async throws {
        let fixture = try SemanticCatalogFixture(
            names: ["c.raw", "a.raw", "b.raw"],
        )
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: [90, 20, 70])
        let provider = SemanticTestTextProvider()
        let semanticService = RawCullCLIPSemanticSearchService(
            textProvider: provider,
            comparator: SemanticPayloadComparator(),
        )
        let viewModel = makeRawCullViewModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: semanticService,
            similarityArtifactStore: fixture.store,
        )
        viewModel.catalog.files = fixture.files
        viewModel.catalog.filteredFiles = fixture.files
        viewModel.selection.selectedFileID = fixture.files[1].id
        viewModel.ratings.ratingCache = [
            "c.raw": 5,
            "a.raw": 0,
            "b.raw": 5
        ]
        viewModel.ratings.ratingFilter = .stars(5)
        #expect(
            await viewModel.similarityModel.semanticSearchModel.hydrateSemanticArtifacts(
                fixture.files,
            ) == 3,
        )

        await viewModel.semanticSearchFeature.search(for: "night wildlife")

        #expect(viewModel.catalog.filteredFiles.map(\.name) == ["c.raw", "b.raw"])
        let semanticFocusedID = viewModel.catalog.filteredFiles.first?.id
        #expect(viewModel.selection.selectedFileID == semanticFocusedID)
        #expect(await provider.queries() == ["night wildlife"])

        viewModel.ratings.ratingFilter = .all
        await viewModel.semanticSearchFeature.clear()

        #expect(viewModel.catalog.filteredFiles.map(\.name) == ["a.raw", "b.raw", "c.raw"])
        #expect(viewModel.selection.selectedFileID == semanticFocusedID)
    }

    @MainActor
    @Test
    func `Partial index, empty index, provider failure, and model switch remain distinct`() async throws {
        let fixture = try SemanticCatalogFixture(
            names: ["one.raw", "two.raw", "three.raw"],
        )
        defer { fixture.remove() }
        await fixture.persistCLIPArtifacts(values: [90, 40])
        let provider = SemanticTestTextProvider()
        let service = RawCullCLIPSemanticSearchService(
            textProvider: provider,
            comparator: SemanticPayloadComparator(),
        )
        let model = SimilarityScoringModel(
            semanticSearchCapability: .ready(
                location: nil,
                backend: semanticTestBackend,
            ),
            semanticSearchService: service,
            artifactStore: fixture.store,
        )
        #expect(await model.semanticSearchModel.hydrateSemanticArtifacts(fixture.files) == 2)

        await model.semanticSearchModel.rankSemantically(query: "portrait", files: fixture.files)
        let partial = try #require(model.semanticSearchModel.semanticSearchState.resultSummary)
        #expect(partial.resultCount == 2)
        #expect(partial.indexedFileCount == 2)
        #expect(partial.excludedFileCount == 1)

        model.semanticSearchModel.setSemanticSearchCapability(
            .unavailable(
                reason: "CLIP is missing.",
                expectedLocations: [],
            ),
            service: nil,
        )
        #expect(model.semanticSearchModel.semanticSearchState == .idle)
        #expect(model.semanticSearchModel.semanticMatches.isEmpty)
        await model.semanticSearchModel.rankSemantically(query: "portrait", files: fixture.files)
        #expect(model.semanticSearchModel.semanticSearchState == .failed(
            query: "portrait",
            message: "CLIP is missing.",
        ))

        model.semanticSearchModel.setSemanticSearchCapability(
            .ready(location: nil, backend: semanticTestBackend),
            service: service,
        )
        await model.semanticSearchModel.rankSemantically(query: "portrait", files: fixture.files)
        #expect(model.semanticSearchModel.semanticSearchState == .emptyIndex(
            query: "portrait",
            excludedFileCount: 3,
        ))
        #expect(await model.semanticSearchModel.hydrateSemanticArtifacts(fixture.files) == 2)
        #expect(model.semanticSearchModel.semanticSearchState == .idle)

        let failingService = RawCullCLIPSemanticSearchService(
            textProvider: SemanticTestTextProvider(shouldFail: true),
            comparator: SemanticPayloadComparator(),
        )
        model.semanticSearchModel.setSemanticSearchCapability(
            .failed(location: nil, reason: "Provider replaced for test."),
            service: nil,
        )
        model.semanticSearchModel.setSemanticSearchCapability(
            .ready(location: nil, backend: semanticTestBackend),
            service: failingService,
        )
        #expect(await model.semanticSearchModel.hydrateSemanticArtifacts(fixture.files) == 2)
        await model.semanticSearchModel.rankSemantically(query: "portrait", files: fixture.files)
        guard case .failed(query: "portrait", _) = model.semanticSearchModel.semanticSearchState else {
            Issue.record("Expected the provider-failure semantic state.")
            return
        }
    }
}

private extension RawCullSemanticSearchState {
    var resultSummary: RawCullSemanticSearchResultSummary? {
        if case let .results(summary) = self {
            summary
        } else {
            nil
        }
    }
}
