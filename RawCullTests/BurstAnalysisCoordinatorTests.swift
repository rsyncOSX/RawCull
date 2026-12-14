import Foundation
import PhotoAIContracts
@testable import RawCull
import RawCullCore
import Testing

@MainActor
@Suite(.tags(.smoke))
struct BurstAnalysisCoordinatorTests {
    @Test
    func `compatible cache hit returns remapped snapshot and review state`() async throws {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let files = [makeCoordinatorFile("A.raw"), makeCoordinatorFile("B.raw")]
        let group = BurstGroup(id: 7, fileIDs: files.map(\.id))
        let signature = try #require(BurstGroupSignature(files: files, catalog: catalog))
        let harness = makeCoordinatorHarness(
            catalog: catalog,
            files: files,
        )
        let coordinator = harness.coordinator
        let repository = harness.repository
        let request = harness.request
        repository.snapshot = makeCoordinatorSnapshot(
            request: request,
            groups: [group],
            reviewStates: [BurstReviewStateSnapshot(signature: signature, state: .reviewed)],
        )

        let result = await coordinator.prepareCache(
            for: request,
            importLegacyCandidate: false,
            isCurrent: { true },
        )

        #expect(result?.cacheOutcome == .hit)
        #expect(result?.compatibleSnapshot?.groups == [group])
        #expect(result?.restoredReviewStates == [group.id: .reviewed])
        #expect(repository.loadCount == 1)
        #expect(repository.migrationLoadCount == 0)
    }

    @Test
    func `artifact digest mismatch rejects derived cache`() async {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let files = [makeCoordinatorFile("A.raw")]
        let harness = makeCoordinatorHarness(
            catalog: catalog,
            files: files,
        )
        let coordinator = harness.coordinator
        let repository = harness.repository
        let request = harness.request
        var snapshot = makeCoordinatorSnapshot(request: request)
        snapshot.similarityArtifactSetDigest = "different-artifact-set"
        repository.snapshot = snapshot

        let result = await coordinator.prepareCache(
            for: request,
            importLegacyCandidate: false,
            isCurrent: { true },
        )

        #expect(result?.cacheOutcome == .rejectedArtifactSet)
        #expect(result?.compatibleSnapshot == nil)
    }

    @Test
    func `legacy candidate is remapped before import decision`() async {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let currentFiles = [makeCoordinatorFile("A.raw"), makeCoordinatorFile("B.raw")]
        let oldFiles = currentFiles.map { file in
            FileItem(
                url: file.url,
                name: file.name,
                size: file.size,
                dateModified: file.dateModified,
                captureDate: file.captureDate,
                exifData: nil,
                afFocusNormalized: nil,
            )
        }
        let oldGroup = BurstGroup(id: 3, fileIDs: oldFiles.map(\.id))
        let harness = makeCoordinatorHarness(
            catalog: catalog,
            files: currentFiles,
        )
        let coordinator = harness.coordinator
        let repository = harness.repository
        let request = harness.request
        var legacy = makeCoordinatorSnapshot(
            request: request,
            files: oldFiles,
            groups: [oldGroup],
        )
        legacy.schemaVersion = BurstAnalysisCache.legacyArtifactMigrationSchemaVersion
        repository.migrationCandidate = legacy

        let result = await coordinator.prepareCache(
            for: request,
            importLegacyCandidate: true,
            isCurrent: { true },
        )

        #expect(result?.cacheOutcome == .miss)
        #expect(result?.diagnostics == [.legacyMigrationCandidateFound])
        #expect(result?.migrationCandidate?.files.map(\.id) == currentFiles.map(\.id))
        #expect(result?.migrationCandidate?.groups.first?.fileIDs == currentFiles.map(\.id))
        #expect(repository.migrationLoadCount == 1)
    }

    @Test
    func `superseded cache preparation returns no result`() async {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let files = [makeCoordinatorFile("A.raw")]
        let harness = makeCoordinatorHarness(
            catalog: catalog,
            files: files,
        )
        let coordinator = harness.coordinator
        let repository = harness.repository
        let request = harness.request
        repository.snapshot = makeCoordinatorSnapshot(request: request)
        repository.invalidateOnLoad = true

        let result = await coordinator.prepareCache(
            for: request,
            importLegacyCandidate: false,
            isCurrent: { repository.isValid },
        )

        #expect(result == nil)
        #expect(repository.loadCount == 1)
    }

    @Test
    func `review restoration follows membership rather than group id`() throws {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let first = makeCoordinatorFile("A.raw")
        let second = makeCoordinatorFile("B.raw")
        let third = makeCoordinatorFile("C.raw")
        let signature = try #require(
            BurstGroupSignature(files: [first, second], catalog: catalog),
        )

        let restored = BurstAnalysisCoordinator.restoredReviewStates(
            snapshots: [BurstReviewStateSnapshot(signature: signature, state: .deferred)],
            groups: [
                BurstGroup(id: 1, fileIDs: [first.id, third.id]),
                BurstGroup(id: 9, fileIDs: [first.id, second.id])
            ],
            files: [first, second, third],
            catalog: catalog,
        )

        #expect(restored == [9: .deferred])

        let missingID = UUID()
        let snapshots = BurstReviewStateMapping.snapshots(
            states: [9: .deferred, 4: .reviewed, 5: .none, 6: .reviewed],
            groups: [
                BurstGroup(id: 9, fileIDs: [second.id, first.id, missingID]),
                BurstGroup(id: 4, fileIDs: [third.id]),
                BurstGroup(id: 5, fileIDs: [first.id]),
                BurstGroup(id: 6, fileIDs: [missingID]),
                BurstGroup(id: 7, fileIDs: [second.id])
            ],
            files: [first, second, third],
            catalog: catalog,
        )
        let thirdSignature = try #require(BurstGroupSignature(files: [third], catalog: catalog))
        #expect(snapshots == [
            BurstReviewStateSnapshot(signature: signature, state: .deferred),
            BurstReviewStateSnapshot(
                signature: thirdSignature,
                state: .reviewed,
            )
        ])
        let roundTrip = BurstReviewStateMapping.restore(
            snapshots: snapshots,
            groups: [
                BurstGroup(id: 20, fileIDs: [first.id, second.id]),
                BurstGroup(id: 21, fileIDs: [third.id, missingID]),
                BurstGroup(id: 22, fileIDs: [missingID])
            ],
            files: [first, second, third],
            catalog: catalog,
        )
        #expect(roundTrip == [20: .deferred, 21: .reviewed])
    }

    @Test
    func `fresh orchestration preserves progress ranks and saves an immutable snapshot`() async {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let file = makeCoordinatorFile("A.raw")
        let harness = makeCoordinatorComputeHarness(catalog: catalog, files: [file])
        harness.sharpnessModel.applyPreloadedScores(
            [file],
            preloadedScores: [file.id: 42],
            preloadedSaliency: [:],
        )
        var migration = makeCoordinatorSnapshot(request: harness.request)
        migration.schemaVersion = BurstAnalysisCache.legacyArtifactMigrationSchemaVersion
        migration.embeddings = [
            file.id: makeCoordinatorArtifact(
                file: file,
                backend: harness.request.similaritySignature.backendDescriptor,
            )
        ]
        harness.repository.migrationCandidate = migration
        var progressSteps: [BurstAnalysisStep] = []
        var appliedResults: [BurstAnalysisPipelineResult] = []

        let result = await harness.coordinator.run(
            request: harness.request,
            initialReviewStates: [:],
            fullCatalogFileIDs: Set([file.id]),
            callbacks: BurstAnalysisRunCallbacks(
                isCurrent: { true },
                updateProgress: { progressSteps.append($0.step) },
                didScoreSharpness: { _ in
                    Issue.record("preloaded sharpness should be reused")
                },
                applyResult: { result in
                    appliedResults.append(result)
                    return result
                },
            ),
        )

        #expect(
            progressSteps == [
                .loadingCache,
                .indexingSimilarity,
                .grouping,
                .ranking,
                .savingCache
            ],
        )
        #expect(result?.diagnostics == [
            .legacyMigrationCandidateFound,
            .reusedSharpnessScores,
            .indexedMissingSimilarityArtifacts,
            .cacheSaveRequested
        ])
        #expect(appliedResults.count == 1)
        #expect(harness.repository.savedSnapshots.count == 1)
        #expect(harness.repository.savedSnapshots.first?.files.map(\.id) == [file.id])
        #expect(harness.repository.savedSnapshots.first?.sharpnessScores == [file.id: 42])
        #expect(harness.repository.savedSnapshots.first?.results == result?.rankings)
    }

    @Test
    func `scores from another sharpness configuration are rescored, not reused`() async {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let file = makeCoordinatorFile("A.raw")
        let harness = makeCoordinatorHarness(
            catalog: catalog,
            files: [file],
            sharpnessAdapter: makeCoordinatorSharpnessAdapter(),
        )
        // Scores produced under the default (.fast) configuration.
        harness.sharpnessModel.applyPreloadedScores(
            [file],
            preloadedScores: [file.id: 42],
            preloadedSaliency: [:],
        )
        // The user changes scoring parameters before running Analyze Bursts.
        harness.sharpnessModel.scoringQuality = .highPrecision
        let newSignature = harness.sharpnessModel.scoringSignature
        #expect(newSignature != harness.request.sharpnessSignature)
        let request = harness.request.withSharpnessSignature(newSignature)
        var migration = makeCoordinatorSnapshot(request: request)
        migration.embeddings = [
            file.id: makeCoordinatorArtifact(
                file: file,
                backend: request.similaritySignature.backendDescriptor,
            )
        ]
        harness.repository.migrationCandidate = migration

        let result = await harness.coordinator.run(
            request: request,
            initialReviewStates: [:],
            fullCatalogFileIDs: Set([file.id]),
            callbacks: BurstAnalysisRunCallbacks(
                isCurrent: { true },
                updateProgress: { _ in },
                didScoreSharpness: { _ in },
                applyResult: { $0 },
            ),
        )

        #expect(result?.diagnostics.contains(.scoredMissingSharpness) == true)
        #expect(result?.diagnostics.contains(.reusedSharpnessScores) == false)
        let saved = harness.repository.savedSnapshots.first
        #expect(saved?.sharpnessSignature == newSignature)
        #expect(saved?.sharpnessScores[file.id] != 42)
        #expect(saved?.sharpnessScores == harness.sharpnessModel.scores)
        #expect(harness.sharpnessModel.scoresSignature == newSignature)
    }

    @Test(.timeLimit(.minutes(1)))
    func `sensitivity change during an active run is applied after it finishes`() async throws {
        let gate = CoordinatorIndexGate()
        let backend = SimilarityBackendDescriptor(
            backend: "clip",
            modelFingerprint: "coordinator-test-v1",
            representation: "coordinator-test-representation",
            preprocessingVersion: "coordinator-test-preprocessing-v1",
            normalizationVersion: "coordinator-test-normalization-v1",
            configurationVersion: "coordinator-test-configuration-v1",
        )
        let viewModel = makeRawCullViewModel(
            similarityService: CoordinatorGatedSimilarityService(backendDescriptor: backend, gate: gate),
            burstAnalysisCacheRepository: CoordinatorCacheRepository(),
        )
        let catalog = ARWSourceCatalog(
            name: "Catalog",
            url: URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)"),
        )
        let files = (0 ..< 4).map { makeCoordinatorFile("R\($0).raw") }
        viewModel.catalog.selectedSource = catalog
        viewModel.catalog.files = files

        let run = Task { await viewModel.startBurstAnalysis(catalog: catalog.url, files: files) }
        while await !gate.hasStarted {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(viewModel.burstAnalysisProgress.isRunning)
        viewModel.similarityModel.burstGrouping.burstSensitivity = 0.5
        await viewModel.burstWorkflow.reGroupBursts()
        await gate.release()
        _ = await run.value

        #expect(viewModel.burstWorkflow.completedBurstAnalysisContext != nil)
        #expect(
            viewModel.burstWorkflow.completedBurstAnalysisContext?.similaritySignature
                == viewModel.currentBurstSimilaritySignature,
        )
        #expect(!viewModel.burstAnalysisProgress.isRunning)
    }

    @Test(arguments: [
        (live: BurstReviewState.reviewed, saved: BurstReviewState?.none, expected: BurstReviewState?.some(.reviewed)),
        (live: BurstReviewState.none, saved: BurstReviewState?.some(.reviewed), expected: BurstReviewState?.none)
    ])
    func `unsaved in-memory review states win over the saved cache`(
        live: BurstReviewState,
        saved: BurstReviewState?,
        expected: BurstReviewState?,
    ) async throws {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let files = [makeCoordinatorFile("A.raw"), makeCoordinatorFile("B.raw")]
        let group = BurstGroup(id: 4, fileIDs: files.map(\.id))
        let signature = try #require(BurstGroupSignature(files: files, catalog: catalog))
        let harness = makeCoordinatorHarness(catalog: catalog, files: files)
        harness.repository.snapshot = makeCoordinatorSnapshot(
            request: harness.request,
            groups: [group],
            reviewStates: saved.map { [BurstReviewStateSnapshot(signature: signature, state: $0)] } ?? [],
        )
        // A current-schema file is also returned as the migration candidate.
        harness.repository.migrationCandidate = harness.repository.snapshot
        harness.similarityModel.burstGrouping.burstGroups = [group]

        let result = await harness.coordinator.run(
            request: harness.request,
            initialReviewStates: [group.id: live],
            fullCatalogFileIDs: Set(files.map(\.id)),
            callbacks: BurstAnalysisRunCallbacks(
                isCurrent: { true },
                updateProgress: { _ in },
                didScoreSharpness: { _ in },
                applyResult: { $0 },
            ),
        )

        #expect(result?.cacheOutcome == .hit)
        #expect(result?.restoredReviewStates[group.id] == expected)
        #expect(result?.diagnostics.contains(.legacyMigrationCandidateFound) == false)
    }

    @Test
    func `stale generation cannot apply or save a computed result`() async {
        let catalog = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let harness = makeCoordinatorComputeHarness(catalog: catalog, files: [])
        var isValid = true
        var applied = false

        let result = await harness.coordinator.run(
            request: harness.request,
            initialReviewStates: [:],
            fullCatalogFileIDs: Set<UUID>(),
            callbacks: BurstAnalysisRunCallbacks(
                isCurrent: { isValid },
                updateProgress: { progress in
                    if progress.step == .grouping {
                        isValid = false
                    }
                },
                didScoreSharpness: { _ in },
                applyResult: { result in
                    applied = true
                    return result
                },
            ),
        )

        #expect(result == nil)
        #expect(!applied)
        #expect(harness.repository.savedSnapshots.isEmpty)
    }

    @Test
    func `coordinator owns generation task and progress lifecycle`() async {
        let harness = makeCoordinatorHarness(
            catalog: URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)"),
            files: [],
        )
        let generation = harness.coordinator.beginGeneration()
        let task = Task<Void, Never> {}
        harness.coordinator.register(task, generation: generation)
        harness.coordinator.updateProgress(BurstAnalysisProgress(step: .ranking))

        #expect(generation == 1)
        #expect(harness.coordinator.hasActiveTask)
        #expect(harness.coordinator.progress.step == .ranking)
        #expect(harness.coordinator.isCurrent(generation: generation))

        harness.coordinator.cancel()
        await task.value

        #expect(harness.coordinator.generation == 2)
        #expect(!harness.coordinator.hasActiveTask)
        #expect(!harness.coordinator.progress.isRunning)
        #expect(!harness.coordinator.isCurrent(generation: generation))
    }
}
