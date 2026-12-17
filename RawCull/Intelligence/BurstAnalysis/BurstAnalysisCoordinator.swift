import Foundation
import Observation
import OSLog
import PhotoAIContracts
import RawCullCore

/// Owns burst worker orchestration; review state and culling commands live in
/// `BurstWorkflowController`, which owns this coordinator.
@MainActor
struct BurstAnalysisRunCallbacks {
    let isCurrent: () -> Bool
    let updateProgress: (BurstAnalysisProgress) -> Void
    let didScoreSharpness: ([FileItem]) async -> Void
    let applyResult: (BurstAnalysisPipelineResult) -> BurstAnalysisPipelineResult?
}

@MainActor
@Observable
final class BurstAnalysisCoordinator {
    private let sharpnessModel: SharpnessScoringModel
    private let similarityFeature: RawCullSimilarityFeature
    private let similarityModel: SimilarityScoringModel
    private let cacheRepository: any BurstAnalysisCacheRepository
    var progress = BurstAnalysisProgress()
    var generation = 0
    @ObservationIgnored var cancelTask: (() -> Void)?
    /// Set when the user changes grouping sensitivity while a run is active.
    /// The run groups with the threshold captured at its start, so the newer
    /// threshold must be applied after it finishes.
    @ObservationIgnored var hasPendingRegroup = false
    var hasActiveTask: Bool {
        cancelTask != nil
    }

    init(
        sharpnessModel: SharpnessScoringModel,
        similarityFeature: RawCullSimilarityFeature,
        similarityModel: SimilarityScoringModel,
        cacheRepository: any BurstAnalysisCacheRepository,
    ) {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.init()")
        self.sharpnessModel = sharpnessModel
        self.similarityFeature = similarityFeature
        self.similarityModel = similarityModel
        self.cacheRepository = cacheRepository
    }

    /// Run cache preparation and every burst worker step from one immutable
    /// request. Application state is published only through `applyResult`, after
    /// the caller's generation/catalog validity check succeeds.
    func run(
        request: BurstAnalysisPipelineRequest,
        initialReviewStates: [Int: BurstReviewState],
        fullCatalogFileIDs: Set<UUID>,
        callbacks: BurstAnalysisRunCallbacks,
    ) async -> BurstAnalysisPipelineResult? {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.run()")
        let files = request.orderedFiles
        guard callbacks.isCurrent() else { return nil }
        // Unsaved in-memory review marks win over states read from disk.
        let liveReviewStates = BurstReviewStateMapping.liveStates(
            states: initialReviewStates,
            groups: similarityModel.burstGrouping.burstGroups,
            files: files,
            catalog: request.catalogIdentity,
        )

        callbacks.updateProgress(BurstAnalysisProgress(step: .loadingCache))
        guard let preparation = await prepareCache(
            for: request,
            importLegacyCandidate: true,
            isCurrent: { callbacks.isCurrent() },
        ) else { return nil }

        var diagnostics = preparation.diagnostics
        if let snapshot = preparation.compatibleSnapshot {
            return applyCachedResult(
                snapshot: snapshot,
                preparation: preparation,
                reviewStates: BurstReviewStateMapping.restore(
                    savedStates: BurstReviewStateMapping.merged(
                        saved: snapshot.reviewStateSnapshots,
                        live: liveReviewStates,
                    ),
                    groups: snapshot.groups,
                    files: files,
                    catalog: request.catalogIdentity,
                ),
                files: files,
                callbacks: callbacks,
            )
        }

        await diagnostics.append(prepareSharpness(
            files: files,
            signature: request.sharpnessSignature,
            callbacks: callbacks,
        ))
        guard callbacks.isCurrent() else { return nil }
        await diagnostics.append(prepareSimilarity(files: files, callbacks: callbacks))

        guard callbacks.isCurrent() else { return nil }
        callbacks.updateProgress(BurstAnalysisProgress(step: .grouping))
        await similarityModel.groupBursts(
            files: files,
            configuration: request.configuration.grouping,
        )

        guard callbacks.isCurrent() else { return nil }
        let restoredReviewStates = BurstReviewStateMapping.restore(
            savedStates: BurstReviewStateMapping.merged(
                saved: preparation.migrationCandidate?.reviewStateSnapshots ?? [],
                live: liveReviewStates,
            ),
            groups: similarityModel.burstGrouping.burstGroups,
            files: files,
            catalog: request.catalogIdentity,
        )

        callbacks.updateProgress(BurstAnalysisProgress(step: .ranking))
        let filesByID = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) })
        let rankings = SharpnessScoringModel.rankBursts(
            groups: similarityModel.burstGrouping.burstGroups.filter { $0.fileIDs.count > 1 },
            filesByID: filesByID,
            scores: sharpnessModel.scores,
            saliencyInfo: sharpnessModel.saliencyInfo,
            boundaryEvidence: similarityModel.burstGrouping.burstBoundaryEvidence,
            reviewStates: restoredReviewStates,
        )
        let workerResult = BurstAnalysisPipelineResult(
            groups: similarityModel.burstGrouping.burstGroups,
            rankings: rankings,
            restoredReviewStates: restoredReviewStates,
            cacheOutcome: preparation.cacheOutcome,
            diagnostics: diagnostics,
        )

        guard callbacks.isCurrent(),
              let appliedResult = callbacks.applyResult(workerResult)
        else { return nil }
        callbacks.updateProgress(BurstAnalysisProgress(step: .savingCache))
        // Outline scoring can fall back to standard scores during the run; those don't belong
        // under this request's signature.
        if Set(files.map(\.id)) == fullCatalogFileIDs, sharpnessModel.scoresSignature == request.sharpnessSignature {
            let snapshot = makeCacheSnapshot(
                request: request,
                result: appliedResult,
            )
            guard callbacks.isCurrent() else { return nil }
            let saved = await cacheRepository.save(snapshot, catalog: request.catalogIdentity)
            diagnostics.append(.cacheSaveRequested)
            if !saved {
                diagnostics.append(.cacheSaveFailed)
            }
        }
        return BurstAnalysisPipelineResult(
            groups: appliedResult.groups,
            rankings: appliedResult.rankings,
            restoredReviewStates: appliedResult.restoredReviewStates,
            cacheOutcome: appliedResult.cacheOutcome,
            diagnostics: diagnostics,
        )
    }

    private func applyCachedResult(
        snapshot: BurstAnalysisCacheSnapshot,
        preparation: BurstAnalysisCachePreparation,
        reviewStates: [Int: BurstReviewState],
        files: [FileItem],
        callbacks: BurstAnalysisRunCallbacks,
    ) -> BurstAnalysisPipelineResult? {
        Logger.process.debugMessageOnly(
            "BurstAnalysisCoordinator.applyCachedResult()",
        )
        applyCachedWorkerState(snapshot, files: files)
        guard callbacks.isCurrent() else { return nil }
        let result = BurstAnalysisPipelineResult(
            groups: snapshot.groups,
            rankings: snapshot.results.map { ranking in
                var updated = ranking
                updated.reviewState = reviewStates[ranking.groupID] ?? .none
                return updated
            }.sorted { $0.groupID < $1.groupID },
            restoredReviewStates: reviewStates,
            cacheOutcome: preparation.cacheOutcome,
            diagnostics: preparation.diagnostics,
        )
        return callbacks.applyResult(result)
    }

    private func prepareSharpness(
        files: [FileItem],
        signature: BurstSharpnessSignature,
        callbacks: BurstAnalysisRunCallbacks,
    ) async -> BurstAnalysisDiagnostic {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.prepareSharpness()")
        // Scores from another configuration must never be stamped with this
        // request's signature in the saved snapshot.
        guard !sharpnessModel.hasScores(for: files, signature: signature) else {
            return .reusedSharpnessScores
        }

        callbacks.updateProgress(
            BurstAnalysisProgress(step: .scoringSharpness, total: files.count),
        )
        let shouldScore = await sharpnessModel.calibrateFromBurst(files)
        guard callbacks.isCurrent(), shouldScore else { return .scoredMissingSharpness }
        await sharpnessModel.scoreFiles(files)
        guard callbacks.isCurrent() else { return .scoredMissingSharpness }
        await callbacks.didScoreSharpness(files)
        return .scoredMissingSharpness
    }

    private func prepareSimilarity(
        files: [FileItem],
        callbacks: BurstAnalysisRunCallbacks,
    ) async -> BurstAnalysisDiagnostic {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.prepareSimilarity()")
        guard files.contains(where: { similarityModel.embeddings[$0.id] == nil }) else {
            return .reusedSimilarityArtifacts
        }

        callbacks.updateProgress(
            BurstAnalysisProgress(step: .indexingSimilarity, total: files.count),
        )
        await similarityFeature.indexBurstFiles(files)
        return .indexedMissingSimilarityArtifacts
    }

    /// Hydrate current per-file artifacts, import a compatible legacy candidate
    /// when requested, and decide whether the derived cache is reusable.
    ///
    /// The validity callback preserves the view model's generation and catalog
    /// checks at every suspension point without giving the coordinator ownership
    /// of application selection state.
    func prepareCache(
        for request: BurstAnalysisPipelineRequest,
        importLegacyCandidate: Bool,
        isCurrent: @MainActor () -> Bool,
    ) async -> BurstAnalysisCachePreparation? {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.prepareCache()")
        guard isCurrent() else { return nil }
        await similarityFeature.hydrateBurstArtifacts(request.orderedFiles)
        guard isCurrent() else { return nil }

        var diagnostics: [BurstAnalysisDiagnostic] = []
        var migrationCandidate: BurstAnalysisCacheSnapshot?
        if importLegacyCandidate,
           let loadedCandidate = await cacheRepository.loadMigrationCandidate(
               catalog: request.catalogIdentity,
           ),
           BurstAnalysisCache.hasUniqueRestoreKeys(loadedCandidate)
        {
            guard isCurrent() else { return nil }
            let remappedCandidate = Self.remap(
                loadedCandidate,
                to: request.orderedFiles,
            )
            // A current-schema file supplies saved review states only; its
            // artifacts already live in the per-file store, so re-importing
            // them on every run is pure cost.
            migrationCandidate = remappedCandidate
            if loadedCandidate.schemaVersion != BurstAnalysisCache.schemaVersion {
                diagnostics.append(.legacyMigrationCandidateFound)
                _ = await similarityModel.importLegacyArtifacts(
                    remappedCandidate.embeddings,
                    files: request.orderedFiles,
                    signature: remappedCandidate.similaritySignature,
                )
                guard isCurrent() else { return nil }
            }
        }

        let loadedSnapshot = await cacheRepository.load(
            catalog: request.catalogIdentity,
            files: request.orderedFiles,
            thumbnailMaxPixelSize: request.configuration.thumbnailMaxPixelSize,
            sharpnessSignature: request.sharpnessSignature,
            similaritySignature: request.similaritySignature,
        )
        guard isCurrent() else { return nil }
        guard let loadedSnapshot, BurstAnalysisCache.hasUniqueRestoreKeys(loadedSnapshot) else {
            return BurstAnalysisCachePreparation(
                compatibleSnapshot: nil,
                migrationCandidate: migrationCandidate,
                restoredReviewStates: [:],
                cacheOutcome: .miss,
                diagnostics: diagnostics,
            )
        }

        let snapshot = Self.remap(loadedSnapshot, to: request.orderedFiles)
        let currentDigest = BurstAnalysisCache.artifactSetDigest(
            files: request.orderedFiles,
            artifacts: similarityModel.embeddings,
        )
        guard snapshot.similarityArtifactSetDigest == currentDigest else {
            return BurstAnalysisCachePreparation(
                compatibleSnapshot: nil,
                migrationCandidate: migrationCandidate,
                restoredReviewStates: [:],
                cacheOutcome: .rejectedArtifactSet,
                diagnostics: diagnostics,
            )
        }

        return BurstAnalysisCachePreparation(
            compatibleSnapshot: snapshot,
            migrationCandidate: migrationCandidate,
            restoredReviewStates: Self.restoredReviewStates(
                snapshots: snapshot.reviewStateSnapshots,
                groups: snapshot.groups,
                files: request.orderedFiles,
                catalog: request.catalogIdentity,
            ),
            cacheOutcome: .hit,
            diagnostics: diagnostics,
        )
    }

    func save(_ snapshot: BurstAnalysisCacheSnapshot, catalog: URL) async {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.save()")
        _ = await cacheRepository.save(snapshot, catalog: catalog)
    }

    func applyCachedWorkerState(
        _ snapshot: BurstAnalysisCacheSnapshot,
        files: [FileItem],
    ) {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.applyCachedWorkerState()")
        similarityModel.burstGrouping.applyCachedBurstAnalysis(snapshot)
        sharpnessModel.applyPreloadedScores(
            files,
            preloadedScores: snapshot.sharpnessScores,
            preloadedSaliency: snapshot.saliencyInfo,
            signature: snapshot.sharpnessSignature,
        )
    }

    /// Review marks in the saved snapshot, whether or not its analysis is still usable.
    func cachedReviewStates(catalog: URL) async -> [BurstReviewStateSnapshot] {
        await cacheRepository.loadMigrationCandidate(catalog: catalog)?.reviewStateSnapshots ?? []
    }

    /// The saved groups, if this version can write them back unchanged.
    func savedSnapshot(catalog: URL) async -> BurstAnalysisCacheSnapshot? {
        guard let snapshot = await cacheRepository.loadMigrationCandidate(catalog: catalog),
              snapshot.schemaVersion == BurstAnalysisCache.schemaVersion
        else { return nil }
        return snapshot
    }

    func deleteCache(catalog: URL) async {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.deleteCache()")
        await cacheRepository.delete(catalog: catalog)
    }

    private func makeCacheSnapshot(
        request: BurstAnalysisPipelineRequest,
        result: BurstAnalysisPipelineResult,
    ) -> BurstAnalysisCacheSnapshot {
        Logger.process.debugMessageOnly("BurstAnalysisCoordinator.makeCacheSnapshot()")
        let files = request.orderedFiles
        return BurstAnalysisCacheSnapshot(
            schemaVersion: request.configuration.cacheSchemaVersion,
            algorithmVersion: request.configuration.groupingAlgorithmVersion,
            catalogPath: request.catalogIdentity.path,
            thumbnailMaxPixelSize: request.configuration.thumbnailMaxPixelSize,
            sharpnessSignature: request.sharpnessSignature,
            similaritySignature: request.similaritySignature,
            files: files.map {
                BurstAnalysisCacheFile(
                    id: $0.id,
                    path: $0.url.path,
                    size: $0.size,
                    modificationDate: $0.dateModified,
                )
            },
            embeddings: Self.scoped(similarityModel.embeddings, to: files),
            sharpnessScores: Self.scoped(sharpnessModel.scores, to: files),
            saliencyInfo: Self.scoped(sharpnessModel.saliencyInfo, to: files),
            groups: result.groups,
            boundaryEvidence: similarityModel.burstGrouping.burstBoundaryEvidence,
            results: result.rankings.sorted { $0.groupID < $1.groupID },
            reviewStateSnapshots: Self.reviewStateSnapshots(
                result.restoredReviewStates,
                groups: result.groups,
                files: files,
                catalog: request.catalogIdentity,
            ),
            similarityArtifactSetDigest: BurstAnalysisCache.artifactSetDigest(
                files: files,
                artifacts: similarityModel.embeddings,
            ),
        )
    }

    private nonisolated static func scoped<Value>(
        _ values: [UUID: Value],
        to files: [FileItem],
    ) -> [UUID: Value] {
        let ids = Set(files.map(\.id))
        return values.filter { ids.contains($0.key) }
    }

    private nonisolated static func reviewStateSnapshots(
        _ states: [Int: BurstReviewState],
        groups: [BurstGroup],
        files: [FileItem],
        catalog: URL,
    ) -> [BurstReviewStateSnapshot] {
        BurstReviewStateMapping.snapshots(
            states: states,
            groups: groups,
            files: files,
            catalog: catalog,
        )
    }
}
