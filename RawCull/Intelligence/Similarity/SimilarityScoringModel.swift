//
//  SimilarityScoringModel.swift
//  RawCull
//

import Foundation
import Observation
import OSLog
import PhotoAIContracts
import RawCullCore

// MARK: - Constants

/// Blend weight applied to the saliency-subject mismatch penalty.
/// 0 = ignore subject mismatch, 1 = equal weight with visual distance.
/// Keep small so the visual artifact remains the dominant signal.
private nonisolated let kSubjectMismatchPenalty: Float = 0.10

nonisolated enum SimilarityIndexingPhase: Equatable, Sendable {
    case idle
    case generating
    case saving
}

private nonisolated struct DurableSimilarityIndexingOutput: Sendable {
    var artifactCount = 0
    var failures: [RawCullSimilarityIndexingFailure] = []
    var persistenceFailures: [PerFileAnalysisArtifactWriteFailure] = []
    var diagnostics: [String] = []
    var usedWholeBatchFallback = false
}

private nonisolated enum SimilarityIndexingTaskResult: Sendable {
    case success(DurableSimilarityIndexingOutput)
    case failure(String)
    case cancelled
}

private nonisolated struct SimilarityDistanceComputation: Sendable {
    let distances: [UUID: Float]
    let failureCount: Int
}

// MARK: - Model

@Observable @MainActor
final class SimilarityScoringModel {
    nonisolated static let artifactSchemaVersion = SimilarityArtifactDescriptor.currentSchemaVersion
    nonisolated static let embeddingThumbnailMaxPixelSize = 512
    nonisolated static let embeddingPipelineVersion = 3
    /// Photos indexed between saves.
    nonisolated static let indexingBatchSize = 64

    /// Changes whenever burst groups or semantic results change, so the grid
    /// projection knows to rebuild.
    var gridContentRevision: UInt64 {
        burstGrouping.contentRevision &+ semanticSearchModel.gridContentRevision
    }

    // MARK: State

    /// Descriptor-complete PhotoAIKit artifacts keyed by FileItem.id.
    var embeddings: [UUID: SimilarityArtifact] = [:]

    /// Raw distances from the current anchor image (lower = more similar).
    /// Populated by rankSimilar(to:using:saliencyInfo:).
    var distances: [UUID: Float] = [:]

    /// UUID of the image used as the similarity anchor.
    var anchorFileID: UUID?

    // MARK: Semantic search

    let semanticSearchModel: RawCullSemanticSearchModel

    // MARK: Burst grouping

    /// Burst groups and their state. Grouping reads this model's embeddings
    /// and similarity service, so it is started through `groupBursts`.
    let burstGrouping = SimilarityBurstGroupingModel()

    // MARK: Indexing progress

    var isIndexing = false
    var indexingProgress = 0
    var indexingTotal = 0
    var indexingEstimatedSeconds = 0
    private(set) var indexingPhase = SimilarityIndexingPhase.idle
    private(set) var indexingFailures: [RawCullSimilarityIndexingFailure] = []
    private(set) var indexingPersistenceFailures: [PerFileAnalysisArtifactWriteFailure] = []
    private(set) var indexingOperationFailure: String?

    // MARK: Sort flag

    /// When true, applyFilters sorts the file list by ascending distance.
    var sortBySimilarity = false

    var backendDescriptor: SimilarityBackendDescriptor {
        similarityService.backendDescriptor
    }

    var artifactBackendDescriptors: [SimilarityBackendDescriptor] {
        similarityService.artifactBackendDescriptors
    }

    func hasCompleteSimilarityIndex(for files: [FileItem]) -> Bool {
        !files.isEmpty && files.allSatisfy { embeddings[$0.id] != nil }
    }

    var canIndexSemanticSearchArtifacts: Bool {
        guard let semanticBackend = semanticSearchModel.semanticSearchBackendDescriptor else {
            return false
        }
        return artifactBackendDescriptors.contains(semanticBackend)
    }

    // MARK: Private

    @ObservationIgnored private var _indexingTask: Task<SimilarityIndexingTaskResult, Never>?
    @ObservationIgnored private var _indexingGeneration = 0
    /// Bumped only by explicit cancellation/reset, never by a newer request,
    /// so a superseded caller can tell "replaced" from "abandoned".
    @ObservationIgnored private var _indexingCancellationEpoch = 0
    @ObservationIgnored private var _indexingIdleWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var similarityService: any RawCullSimilarityServicing
    @ObservationIgnored private let artifactStore: any SimilarityArtifactStoring
    @ObservationIgnored private var _artifactHydrationGeneration = 0
    @ObservationIgnored private var _indexingStartedAt: Date?
    @ObservationIgnored private var _rankingTask: Task<SimilarityDistanceComputation, Never>?
    @ObservationIgnored private var _rankingGeneration = 0

    init(
        similarityService: any RawCullSimilarityServicing = RawCullVisionSimilarityService(),
        semanticSearchCapability: RawCullSemanticSearchCapabilityStatus = .unavailable(
            reason: "Semantic search requires a valid CLIP model.",
            expectedLocations: [],
        ),
        semanticSearchService: (any RawCullSemanticSearchServicing)? = nil,
        artifactStore: any SimilarityArtifactStoring,
    ) {
        self.similarityService = similarityService
        semanticSearchModel = RawCullSemanticSearchModel(
            capability: semanticSearchCapability,
            service: semanticSearchService,
            artifactStore: artifactStore,
        )
        self.artifactStore = artifactStore
    }

    // MARK: - Public API

    func reset() {
        resetImageSimilarityState()
        semanticSearchModel.reset()
    }

    private func resetImageSimilarityState() {
        cancelIndexing()
        burstGrouping.reset()
        _rankingTask?.cancel()
        _rankingTask = nil
        _rankingGeneration &+= 1
        _artifactHydrationGeneration &+= 1
        embeddings = [:]
        distances = [:]
        anchorFileID = nil
        sortBySimilarity = false
        indexingFailures = []
        indexingPersistenceFailures = []
        indexingOperationFailure = nil
        indexingPhase = .idle
    }

    func cancelIndexing() {
        _indexingTask?.cancel()
        _indexingTask = nil
        _indexingGeneration &+= 1
        _indexingCancellationEpoch &+= 1
        _indexingStartedAt = nil
        isIndexing = false
        indexingProgress = 0
        indexingTotal = 0
        indexingEstimatedSeconds = 0
        indexingPhase = .idle
        resumeIndexingIdleWaiters()
    }

    func setSimilarityService(_ service: any RawCullSimilarityServicing) {
        guard backendDescriptor != service.backendDescriptor
            || artifactBackendDescriptors != service.artifactBackendDescriptors
        else { return }

        resetImageSimilarityState()
        similarityService = service
    }

    nonisolated static var artifactPipelineSignature: SimilarityArtifactPipelineSignature {
        SimilarityArtifactPipelineSignature(
            thumbnailMaxPixelSize: embeddingThumbnailMaxPixelSize,
            pipelineVersion: embeddingPipelineVersion,
        )
    }

    /// Restore descriptor- and payload-valid artifacts for the current
    /// in-memory FileItem identifiers.
    @discardableResult
    func hydrateArtifacts(_ files: [FileItem]) async -> Int {
        guard !files.isEmpty else { return 0 }

        _artifactHydrationGeneration &+= 1
        let generation = _artifactHydrationGeneration
        let service = similarityService
        let descriptors = service.artifactBackendDescriptors
        let sources = files.map(Self.source(for:))
        let loadResult = await artifactStore.load(
            sources: sources,
            allowedBackends: descriptors,
            pipeline: Self.artifactPipelineSignature,
        )

        guard generation == _artifactHydrationGeneration,
              service.backendDescriptor == similarityService.backendDescriptor,
              descriptors == similarityService.artifactBackendDescriptors,
              !Task.isCancelled
        else { return 0 }

        let sourcesByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        var validated: [UUID: SimilarityArtifact] = [:]
        var invalidEntries: [(AIImageSource, SimilarityBackendDescriptor)] = []
        for (id, artifact) in loadResult.artifacts {
            guard let source = sourcesByID[id],
                  Self.isUsable(
                      artifact,
                      for: source,
                      backends: descriptors,
                      service: service,
                  )
            else {
                if let source = sourcesByID[id],
                   let backend = descriptors.first(where: {
                       $0.backend == artifact.descriptor.backend
                           && $0.modelFingerprint == artifact.descriptor.modelFingerprint
                   }) {
                    invalidEntries.append((source, backend))
                }
                continue
            }
            validated[id] = artifact
        }

        for (source, backend) in invalidEntries {
            await artifactStore.remove(
                source: source,
                backend: backend,
                pipeline: Self.artifactPipelineSignature,
            )
        }
        guard generation == _artifactHydrationGeneration,
              !Task.isCancelled
        else { return 0 }

        for file in files {
            if let existing = embeddings[file.id],
               !Self.isUsable(
                   existing,
                   for: Self.source(for: file),
                   backends: descriptors,
                   service: service,
               ) {
                embeddings.removeValue(forKey: file.id)
            }
        }
        embeddings.merge(validated) { _, cached in cached }
        return validated.count
    }

    /// Import compatible artifacts retained by the catalog-wide legacy cache.
    /// UUID remapping is performed by RawCull before this boundary.
    @discardableResult
    func importLegacyArtifacts(
        _ artifacts: [UUID: SimilarityArtifact],
        files: [FileItem],
        signature: BurstSimilaritySignature,
    ) async -> Int {
        guard signature.artifactSchemaVersion
            == SimilarityArtifactDescriptor.currentSchemaVersion,
            signature.embeddingThumbnailMaxPixelSize
            == Self.embeddingThumbnailMaxPixelSize,
            signature.embeddingPipelineVersion == Self.embeddingPipelineVersion
        else { return 0 }

        let service = similarityService
        let descriptors = service.artifactBackendDescriptors
        let sources = files.map(Self.source(for:))
        let sourcesByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        let validated = artifacts.filter { id, artifact in
            guard embeddings[id] == nil,
                  let source = sourcesByID[id]
            else { return false }
            return Self.isUsable(
                artifact,
                for: source,
                backends: descriptors,
                service: service,
            )
        }
        guard !validated.isEmpty else { return 0 }

        let commitResult = await artifactStore.upsert(
            artifacts: validated,
            sources: sourcesByID,
            pipeline: Self.artifactPipelineSignature,
        )
        guard service.backendDescriptor == similarityService.backendDescriptor,
              descriptors == similarityService.artifactBackendDescriptors,
              !Task.isCancelled
        else { return 0 }

        embeddings.merge(validated) { current, _ in current }
        semanticSearchModel.acceptArtifacts(
            validated,
            sources: sourcesByID,
            preservingExisting: true,
            catalogFileCount: files.count,
        )
        return commitResult.committedSourceIDs.count
    }

    /// Generate descriptor-complete PhotoAIKit similarity artifacts from
    /// RawCull's thumbnail-resolution RAW decoding pipeline. Current artifacts
    /// are reused when they match the selected backend or its batch fallback.
    func indexFiles(
        _ files: [FileItem],
        thumbnailMaxPixelSize: Int = SimilarityScoringModel.embeddingThumbnailMaxPixelSize,
        forceRefresh: Bool = false,
    ) async {
        Logger.process.debugMessageOnly(
            "SimilarityScoringModel.indexFiles(): requested indexing for \(files.count) files",
        )
        guard !files.isEmpty else {
            Logger.process.debugMessageOnly(
                "SimilarityScoringModel.indexFiles(): skipped because no files were supplied",
            )
            return
        }
        semanticSearchModel.noteCatalogFileCount(files.count)

        let service = similarityService
        let descriptors = service.artifactBackendDescriptors
        var toIndex = files.filter { file in
            guard let artifact = embeddings[file.id] else { return true }
            guard Self.isUsable(
                artifact,
                for: Self.source(for: file),
                backends: descriptors,
                service: service,
            ) else {
                embeddings.removeValue(forKey: file.id)
                return true
            }
            return false
        }
        if forceRefresh {
            toIndex = files
        }
        if service.requiresHomogeneousBatch, !toIndex.isEmpty {
            toIndex = files
        }
        if toIndex.isEmpty, isIndexing {
            // Nothing to do for this request, so leave the running one alone.
            Logger.process.debugMessageOnly(
                "SimilarityScoringModel.indexFiles(): requested artifacts are current; another request keeps running",
            )
            return
        }

        _indexingTask?.cancel()
        _indexingGeneration &+= 1
        let generation = _indexingGeneration
        let cancellationEpoch = _indexingCancellationEpoch
        isIndexing = true
        indexingProgress = 0
        indexingTotal = files.count
        indexingEstimatedSeconds = 0
        indexingPhase = .generating
        indexingFailures = []
        indexingPersistenceFailures = []
        indexingOperationFailure = nil
        _indexingStartedAt = Date()

        if toIndex.isEmpty {
            Logger.process.debugMessageOnly(
                "SimilarityScoringModel.indexFiles(): all similarity artifacts are current",
            )
            _indexingTask = nil
            _indexingStartedAt = nil
            indexingProgress = files.count
            isIndexing = false
            indexingPhase = .idle
            resumeIndexingIdleWaiters()
            return
        }
        indexingTotal = toIndex.count

        let sources = toIndex.map(Self.source(for:))
        let sourcesByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        let store = artifactStore
        let pipeline = SimilarityArtifactPipelineSignature(
            thumbnailMaxPixelSize: thumbnailMaxPixelSize,
            pipelineVersion: Self.embeddingPipelineVersion,
        )
        let access = RawCullCatalogAccess.shared.retainAccess(for: toIndex.map(\.url))
        // Each batch is saved and published when it finishes, so a cancel loses
        // at most one batch. A homogeneous service must see all sources at once.
        let batchSize = service.requiresHomogeneousBatch ? sources.count : Self.indexingBatchSize
        let batches = stride(from: 0, to: sources.count, by: batchSize).map {
            Array(sources[$0 ..< min($0 + batchSize, sources.count)])
        }
        let workTask = Task<SimilarityIndexingTaskResult, Never> {
            @concurrent [weak self] in
            defer { withExtendedLifetime(access) {} }
            do {
                var result = DurableSimilarityIndexingOutput()
                var finishedCount = 0
                for (batchIndex, batch) in batches.enumerated() {
                    try Task.checkCancellation()
                    let finishedBefore = finishedCount
                    let output = try await service.index(
                        sources: batch,
                        maxPixelSize: thumbnailMaxPixelSize,
                    ) { update in
                        await MainActor.run {
                            guard let self,
                                  self._indexingGeneration == generation
                            else { return }
                            self.recordIndexingProgress(RawCullSimilarityIndexingProgress(
                                completed: finishedBefore + update.completed,
                                total: sources.count,
                                currentSourceID: update.currentSourceID,
                            ))
                        }
                    }
                    finishedCount += batch.count

                    var artifacts: [UUID: SimilarityArtifact] = [:]
                    for (id, artifact) in output.artifacts {
                        guard let source = sourcesByID[id] else { continue }
                        guard Self.isUsable(
                            artifact,
                            for: source,
                            backends: descriptors,
                            service: service,
                        ) else {
                            result.failures.append(
                                RawCullSimilarityIndexingFailure(
                                    source: source,
                                    message: "PhotoAIKit returned an incompatible or invalid similarity artifact.",
                                ),
                            )
                            continue
                        }
                        artifacts[id] = artifact
                    }

                    if batchIndex == batches.count - 1 {
                        await MainActor.run {
                            guard let self,
                                  self._indexingGeneration == generation
                            else { return }
                            self.indexingPhase = .saving
                        }
                    }
                    let commitResult = await store.upsert(
                        artifacts: artifacts,
                        sources: sourcesByID,
                        pipeline: pipeline,
                    )
                    guard !Task.isCancelled, !commitResult.wasCancelled else {
                        return .cancelled
                    }
                    await MainActor.run {
                        guard let self,
                              self._indexingGeneration == generation
                        else { return }
                        self.publishIndexedArtifacts(artifacts, sources: sourcesByID)
                    }
                    result.artifactCount += artifacts.count
                    result.failures += output.failures
                    result.persistenceFailures += commitResult.failures
                    result.diagnostics += [output.primaryFailureDiagnostic].compactMap(\.self)
                    result.usedWholeBatchFallback = result.usedWholeBatchFallback || output.usedWholeBatchFallback
                }
                return .success(result)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failure(String(describing: error))
            }
        }

        _indexingTask = workTask
        let result = await withTaskCancellationHandler {
            await workTask.value
        } onCancel: {
            workTask.cancel()
        }
        guard _indexingGeneration == generation else {
            // A newer request cancelled this one. Its caller still needs these
            // files indexed, so coalesce instead of returning empty-handed.
            await indexAfterSupersedingRequest(
                files,
                thumbnailMaxPixelSize: thumbnailMaxPixelSize,
                forceRefresh: forceRefresh,
                cancellationEpoch: cancellationEpoch,
            )
            return
        }
        _indexingTask = nil
        _indexingStartedAt = nil

        guard !workTask.isCancelled else {
            finishIndexing()
            return
        }

        switch result {
        case let .success(output):
            for diagnostic in output.diagnostics {
                Logger.process.warning(
                    "SimilarityScoringModel: \(diagnostic, privacy: .public)",
                )
            }
            indexingFailures = output.failures
            indexingPersistenceFailures = output.persistenceFailures
            if !indexingPersistenceFailures.isEmpty {
                indexingOperationFailure = "Could not save \(indexingPersistenceFailures.count) similarity artifact(s)."
                Logger.process.warning(
                    "SimilarityScoringModel: \(self.indexingPersistenceFailures.count) artifacts could not be saved",
                )
            }
            if !indexingFailures.isEmpty {
                Logger.process.warning(
                    "SimilarityScoringModel: \(self.indexingFailures.count) artifacts failed validation or generation",
                )
            }
            Logger.process.debugMessageOnly(
                "SimilarityScoringModel.indexFiles(): indexed \(output.artifactCount)/\(toIndex.count) files with PhotoAIKit"
                    + (output.usedWholeBatchFallback ? " using Vision fallback" : ""),
            )

        case let .failure(message):
            indexingOperationFailure = message
            Logger.process.warning(
                "SimilarityScoringModel: PhotoAIKit indexing failed: \(message)",
            )

        case .cancelled:
            break
        }

        finishIndexing()
        Logger.process.debugMessageOnly(
            "SimilarityScoringModel.indexFiles(): indexing finished with \(embeddings.count) stored artifacts",
        )
    }

    /// Compute and store distances from `anchorID` to all other artifacts.
    /// PhotoAIKit owns backend distance semantics; RawCull retains the small
    /// subject-label mismatch policy adjustment.
    func rankSimilar(
        to anchorID: UUID,
        using _: [FileItem],
        saliencyInfo: [UUID: SaliencyInfo] = [:],
    ) async {
        _rankingTask?.cancel()
        _rankingTask = nil
        _rankingGeneration &+= 1
        let generation = _rankingGeneration

        guard let anchorArtifact = embeddings[anchorID] else {
            clearSimilarityRanking()
            return
        }

        let anchorLabel = saliencyInfo[anchorID]?.subjectLabel
        let snapshot = embeddings
        let service = similarityService
        let mismatchPenalty = kSubjectMismatchPenalty

        let work = Task { @concurrent in
            await Self.computeDistances(
                anchorID: anchorID,
                anchorArtifact: anchorArtifact,
                artifacts: snapshot,
                service: service,
                anchorLabel: anchorLabel,
                saliencyInfo: saliencyInfo,
                mismatchPenalty: mismatchPenalty,
            )
        }
        _rankingTask = work
        let computation = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }

        if _rankingTask == work {
            _rankingTask = nil
        }

        guard _rankingGeneration == generation,
              !work.isCancelled,
              !Task.isCancelled
        else { return }
        if computation.failureCount > 0 {
            Logger.process.warning(
                "SimilarityScoringModel: \(computation.failureCount) PhotoAIKit distance comparisons failed",
            )
        }
        anchorFileID = anchorID
        distances = computation.distances
        sortBySimilarity = true
    }

    /// Stop only the current image-to-image ranking operation while retaining
    /// the last completed distances and their displayed order.
    func cancelSimilarityRanking() {
        _rankingTask?.cancel()
        _rankingTask = nil
        _rankingGeneration &+= 1
    }

    // MARK: - Burst grouping

    /// Cluster `files` into burst groups from this model's current embeddings.
    /// `files` must be sorted by effective capture time before calling.
    func groupBursts(
        files: [FileItem],
        configuration: BurstGroupingConfig? = nil,
    ) async {
        await burstGrouping.group(
            files: files,
            artifacts: embeddings,
            service: similarityService,
            configuration: configuration,
        )
    }

    // MARK: - Private state helpers

    /// Wait for the request(s) that superseded this one, then index whatever
    /// they did not cover. Explicit cancellation or reset abandons the request.
    private func indexAfterSupersedingRequest(
        _ files: [FileItem],
        thumbnailMaxPixelSize: Int,
        forceRefresh: Bool,
        cancellationEpoch: Int,
    ) async {
        while isIndexing, !Task.isCancelled, _indexingCancellationEpoch == cancellationEpoch {
            await waitForIndexingIdle()
        }
        guard !Task.isCancelled, _indexingCancellationEpoch == cancellationEpoch else { return }
        let remaining = forceRefresh ? files : files.filter { embeddings[$0.id] == nil }
        guard !remaining.isEmpty else { return }
        Logger.process.debugMessageOnly(
            "SimilarityScoringModel.indexFiles(): indexing \(remaining.count) files left by a superseding request",
        )
        await indexFiles(
            remaining,
            thumbnailMaxPixelSize: thumbnailMaxPixelSize,
            forceRefresh: forceRefresh,
        )
    }

    private func waitForIndexingIdle() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || !isIndexing {
                    continuation.resume()
                } else {
                    _indexingIdleWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?._indexingIdleWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    private func resumeIndexingIdleWaiters() {
        let waiters = _indexingIdleWaiters
        _indexingIdleWaiters = [:]
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    private func finishIndexing() {
        isIndexing = false
        indexingProgress = 0
        indexingTotal = 0
        indexingEstimatedSeconds = 0
        indexingPhase = .idle
        resumeIndexingIdleWaiters()
    }

    private nonisolated static func isUsable(
        _ artifact: SimilarityArtifact,
        for source: AIImageSource,
        backends: [SimilarityBackendDescriptor],
        service: any RawCullSimilarityServicing,
    ) -> Bool {
        guard RawCullSimilarityArtifactValidation.isCurrent(
            artifact,
            for: source,
            backends: backends,
        ) else { return false }
        do {
            guard let distance = try service.distance(
                from: artifact,
                to: artifact,
            ) else { return false }
            return distance.isFinite
        } catch {
            return false
        }
    }

    private func clearSimilarityRanking() {
        distances = [:]
        anchorFileID = nil
        sortBySimilarity = false
    }

    private func publishIndexedArtifacts(
        _ artifacts: [UUID: SimilarityArtifact],
        sources: [UUID: AIImageSource],
    ) {
        embeddings.merge(artifacts) { _, new in new }
        semanticSearchModel.acceptArtifacts(
            artifacts,
            sources: sources,
            preservingExisting: false,
        )
    }

    private func recordIndexingProgress(
        _ progress: RawCullSimilarityIndexingProgress,
    ) {
        indexingProgress = progress.completed
        indexingTotal = progress.total
        guard progress.completed > 0,
              let startedAt = _indexingStartedAt
        else { return }
        let average = Date().timeIntervalSince(startedAt) / Double(progress.completed)
        indexingEstimatedSeconds = max(
            0,
            Int(average * Double(progress.total - progress.completed)),
        )
    }

    // MARK: - Static helpers

    nonisolated static func source(for file: FileItem) -> AIImageSource {
        AIImageSource(id: file.id, url: file.url, displayName: file.name)
    }

    @concurrent
    private nonisolated static func computeDistances(
        anchorID: UUID,
        anchorArtifact: SimilarityArtifact,
        artifacts: [UUID: SimilarityArtifact],
        service: any RawCullSimilarityServicing,
        anchorLabel: String?,
        saliencyInfo: [UUID: SaliencyInfo],
        mismatchPenalty: Float,
    ) async -> SimilarityDistanceComputation {
        var result: [UUID: Float] = [:]
        var failureCount = 0
        for (id, artifact) in artifacts where id != anchorID {
            if result.count & 0x3F == 0, Task.isCancelled {
                break
            }
            do {
                guard var distance = try service.distance(
                    from: anchorArtifact,
                    to: artifact,
                ) else {
                    failureCount += 1
                    continue
                }
                if let anchorLabel,
                   let candidateLabel = saliencyInfo[id]?.subjectLabel,
                   anchorLabel != candidateLabel {
                    distance += mismatchPenalty
                }
                result[id] = distance
            } catch {
                failureCount += 1
            }
        }
        return SimilarityDistanceComputation(
            distances: result,
            failureCount: failureCount,
        )
    }
}
