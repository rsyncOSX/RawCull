import Foundation
import PhotoAIContracts
@testable import RawCull
import RawCullCore
import Testing

@Suite("RawCull AI model runtime", .tags(.smoke))
struct RawCullAIModelRuntimeTests {
    @Test
    func `AI paths retain RawCull's canonical data namespaces`() {
        let root = isolatedRoot()
        let paths = RawCullAIPaths(
            applicationSupportRoot: root.appendingPathComponent("Application Support"),
            cachesRoot: root.appendingPathComponent("Caches"),
        )

        #expect(paths.applicationSupportDirectory.lastPathComponent == "RawCull")
        #expect(paths.modelsDirectory.path.hasSuffix("RawCull/Models"))
        #expect(paths.sam3ModelDirectory.path.hasSuffix("RawCull/Models/SAM3"))

        #expect(paths.clipDataCompModelDirectory.path.hasSuffix(
            "RawCull/Models/CLIP-DataComp",
        ))
        #expect(paths.clipOpenAIModelDirectory.path.hasSuffix(
            "RawCull/Models/CLIP-OpenAI",
        ))
        #expect(paths.modelLicenceAcceptancesURL.path.hasSuffix(
            "RawCull/ModelLicenceAcceptances.json",
        ))
        #expect(
            paths.clipModelDirectory(for: .dataComp)
                == paths.clipDataCompModelDirectory,
        )
        #expect(
            paths.clipModelDirectory(for: .openAI)
                == paths.clipOpenAIModelDirectory,
        )
        #expect(paths.subjectMaskDirectory.path.hasSuffix("no.blogspot.RawCull/SAM3Masks"))
        #expect(paths.objectMaskDirectory.path.hasSuffix("no.blogspot.RawCull/SAM3ObjectMasks"))
        #expect(paths.objectMaskDirectory != paths.subjectMaskDirectory)
        #expect(paths.burstAnalysisDirectory.path.hasSuffix("RawCull/BurstAnalysis"))
    }

    @MainActor
    @Test
    func `Model runtime reports the complete Phase 1 capability surface`() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = isolatedPaths(root: root)
        let modelRuntime = RawCullAIModelRuntime(paths: paths)
        let initialCapabilities = modelRuntime.capabilities()
        #expect(modelRuntime.clipInputCapabilities().isEmpty)

        #expect(initialCapabilities.segmentationModelStatus(for: .sam3) == .checking(
            expectedLocations: [],
        ))

        #expect(initialCapabilities.clipModelStatus(for: .dataComp) == .checking(
            expectedLocations: [],
        ))
        #expect(initialCapabilities.clipModelStatus(for: .openAI) == .checking(
            expectedLocations: [],
        ))
        #expect(initialCapabilities.semanticSearchStatus(for: .dataComp) == .checking(
            expectedLocations: [],
        ))
        #expect(initialCapabilities.semanticSearchStatus(for: .openAI) == .checking(
            expectedLocations: [],
        ))

        let capabilities = try await modelRuntime.refreshCapabilities()
        #expect(modelRuntime.clipInputCapabilities().isEmpty)

        #expect(capabilities.segmentationModelStatus(for: .sam3) == .missing(
            expectedLocations: [],
        ))

        #expect(capabilities.clipModelStatus(for: .dataComp) == .missing(
            expectedLocations: [],
        ))
        #expect(capabilities.clipModelStatus(for: .openAI) == .missing(
            expectedLocations: [],
        ))
        #expect(capabilities.semanticSearchStatus(for: .dataComp) == .unavailable(
            reason: "Semantic search requires a valid CLIP model.",
            expectedLocations: [],
        ))
        #expect(capabilities.semanticSearchStatus(for: .openAI) == .unavailable(
            reason: "Semantic search requires a valid CLIP model.",
            expectedLocations: [],
        ))
        #expect(modelRuntime.semanticSearchService(clipModel: .dataComp) == nil)
        #expect(modelRuntime.semanticSearchService(clipModel: .openAI) == nil)
        #expect(modelRuntime.similarityService(
            prefersCLIP: false,
            clipModel: .dataComp,
        ).backendDescriptor.backend == "vision-feature-print")
        #expect(modelRuntime.similarityService(
            prefersCLIP: true,
            clipModel: .openAI,
        ).backendDescriptor.backend == "vision-feature-print")
        #expect(capabilities.visionFeaturePrint == .available(location: nil))
        #expect(capabilities.subjectMaskStorage == .available(
            location: paths.subjectMaskDirectory,
        ))

        #expect(FileManager.default.fileExists(atPath: paths.subjectMaskDirectory.path))

        // A provider's declared input contract is available without loading
        // compiled models. Exercise installation, snapshot identity, and removal.
        let bundle = root.appendingPathComponent("clip-contract")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("tokenizer"),
                                                withIntermediateDirectories: true)
        try Data([1]).write(to: bundle.appendingPathComponent("clip.aimodel"))
        try Data("{}".utf8).write(to: bundle.appendingPathComponent("tokenizer/tokenizer.json"))
        let metadata = ModelBundleMetadata(
            name: "fixture", family: "clip", embeddingDimensions: 512,
            assets: ["main": "clip.aimodel"], assetFingerprints: nil,
            preprocessing: ModelImagePreprocessingMetadata(
                version: "fixture-v1", width: 256, height: 256,
                resize: "shortest-side", crop: "center", interpolation: "bicubic",
                mean: [0.4, 0.5, 0.6], standardDeviation: [0.2, 0.3, 0.4],
            ),
            tokenizer: ModelTokenizerMetadata(version: "fixture-tokenizer", type: "clip-bpe",
                                              contextLength: 77, paddingTokenID: 0),
            normalizationVersion: "l2-v1", configurationVersion: "fixture-config",
        )
        try JSONEncoder().encode(metadata).write(to: bundle.appendingPathComponent("metadata.json"))
        _ = try await modelRuntime.applyManagedModelLocations([.clipDataComp: bundle])
        _ = try await modelRuntime.refreshCapabilities()
        let input = try #require(modelRuntime.clipInputCapabilities()[.dataComp])
        #expect(input.configuredWidth == 256 && input.configuredHeight == 256)
        #expect(input.crop == "center" && input.resize == "shortest-side")
        #expect(input.mean == [0.4, 0.5, 0.6])
        #expect(input.standardDeviation == [0.2, 0.3, 0.4])
        #expect(input.configuredEmbeddingDimensions == 512)
        #expect(input.tokenizerContextLength == 77 && input.tokenizerPaddingTokenID == 0)
        #expect(input.configurationVersion == "fixture-config")
        #expect(input.tensorLayout == "NCHW" && input.channelOrder == "RGB")
        #expect(!input.encoderGeometryVerified)
        #expect(input.modelFingerprint == modelRuntime.similarityService(
            prefersCLIP: true, clipModel: .dataComp,
        ).backendDescriptor.modelFingerprint)
        _ = try await modelRuntime.applyManagedModelLocations([:])
        _ = try await modelRuntime.refreshCapabilities()
        #expect(modelRuntime.clipInputCapabilities().isEmpty)
    }

    @Test
    func `Saved burst scan reads existing Vision cache evidence`() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDirectory = root.appendingPathComponent("BurstAnalysis", isDirectory: true)
        try FileManager.default.createDirectory(
            at: cacheDirectory,
            withIntermediateDirectories: true,
        )
        let backend = RawCullVisionSimilarityService().backendDescriptor
        let firstID = UUID()
        let secondID = UUID()
        let thirdID = UUID()
        let sources = [
            AIImageSource(
                id: firstID,
                url: root.appendingPathComponent("first.ARW"),
                displayName: "first.ARW",
            ),
            AIImageSource(
                id: secondID,
                url: root.appendingPathComponent("second.ARW"),
                displayName: "second.ARW",
            )
        ]
        let validPayload = SavedBurstEvidencePayload(
            schemaVersion: BurstAnalysisCache.schemaVersion,
            similaritySignature: BurstSimilaritySignature(
                groupingConfig: BurstGroupingConfig(),
                backendDescriptor: backend,
                artifactSchemaVersion: SimilarityArtifactDescriptor.currentSchemaVersion,
                embeddingThumbnailMaxPixelSize: SimilarityScoringModel.embeddingThumbnailMaxPixelSize,
                embeddingPipelineVersion: SimilarityScoringModel.embeddingPipelineVersion,
            ),
            embeddings: Dictionary(uniqueKeysWithValues: sources.enumerated().map { offset, source in
                (
                    source.id,
                    SimilarityArtifact(
                        descriptor: SimilarityArtifactDescriptor(
                            backend: backend,
                            dimensions: nil,
                            sourceFingerprint: SourceFingerprint(source: source),
                        ),
                        payload: Data([UInt8(offset + 1)]),
                    ),
                )
            }),
            groups: [
                SavedBurstEvidenceGroup(fileIDs: [firstID, secondID]),
                SavedBurstEvidenceGroup(fileIDs: [thirdID])
            ],
        )
        let validData = try JSONEncoder().encode(validPayload)
        try validData.write(to: cacheDirectory.appendingPathComponent("valid.json"))
        try Data("not-json".utf8).write(
            to: cacheDirectory.appendingPathComponent("invalid.json"),
        )

        let result = try await RawCullSavedBurstEvidenceScanner(
            cacheDirectory: cacheDirectory,
        ).scan()
        let evidence = try #require(result.evidence)

        #expect(evidence.cacheFileCount == 2)
        #expect(evidence.decodedCatalogCount == 1)
        #expect(evidence.burstGroupCount == 1)
        #expect(evidence.clipEmbeddingCount == 0)
        #expect(evidence.visionEmbeddingCount == 2)
        #expect(evidence.skippedCacheFileCount == 1)
        #expect(evidence.backend == .visionFeaturePrint)
    }

    @Test
    func `Model validation is reused until candidate metadata changes`() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
        )

        let assetURL = root.appendingPathComponent("model.aimodel")
        try Data([1]).write(to: assetURL)
        let metadata = ModelBundleMetadata(
            name: "Test Model",
            family: "test",
            assets: ["main": assetURL.lastPathComponent],
        )
        try JSONEncoder().encode(metadata).write(
            to: root.appendingPathComponent("metadata.json"),
        )

        let descriptor = ModelResourceDescriptor(
            kind: "test",
            bundleDescriptor: ModelBundleDescriptor(
                family: "test",
                fallbackName: "Test Model",
                requiredRelativePaths: [],
                acceptedAssetExtensions: ["aimodel"],
            ),
            preprocessingVersion: "test-v1",
            configurationVersion: "test-v1",
        )
        let manager = RawCullAIModelResourceManager(
            candidateURLs: [root],
            factory: ModelProviderFactory(descriptor: descriptor) { _ in
                CachedTestModelProvider()
            },
        )

        let first = try await manager.load()
        let second = try await manager.load()
        let firstProvider = try #require(first.provider)
        let secondProvider = try #require(second.provider)
        #expect(firstProvider === secondProvider)

        try Data([1, 2]).write(to: assetURL)
        let changed = try await manager.load()
        let changedProvider = try #require(changed.provider)
        #expect(changedProvider !== firstProvider)
    }

    @Test
    func `Failed provider setup is tried again for unchanged files`() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let assetURL = root.appendingPathComponent("model.aimodel")
        try Data([1]).write(to: assetURL)
        try JSONEncoder().encode(ModelBundleMetadata(
            name: "Transient Model",
            family: "test",
            assets: ["main": assetURL.lastPathComponent],
        )).write(to: root.appendingPathComponent("metadata.json"))
        let descriptor = ModelResourceDescriptor(
            kind: "test",
            bundleDescriptor: ModelBundleDescriptor(
                family: "test",
                fallbackName: "Transient Model",
                requiredRelativePaths: [],
                acceptedAssetExtensions: ["aimodel"],
            ),
            preprocessingVersion: "test-v1",
            configurationVersion: "test-v1",
        )
        // Outside the model folder, so creating it does not change the files.
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: ready) }
        let manager = RawCullAIModelResourceManager(
            candidateURLs: [root],
            factory: ModelProviderFactory(descriptor: descriptor) { _ in
                guard FileManager.default.fileExists(atPath: ready.path) else { throw RecoverableModelError.corrupt }
                return CachedTestModelProvider()
            },
        )

        #expect(try await manager.load().providerInitializationFailure != nil)
        try Data().write(to: ready)
        let recovered = try await manager.load()
        #expect(recovered.provider != nil)
        #expect(recovered.providerInitializationFailure == nil)
        #expect(try await manager.load().provider === recovered.provider)
    }

    @Test
    func `Missing and corrupt model resources recover after restoration`() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let assetURL = root.appendingPathComponent("model.aimodel")
        try Data([1]).write(to: assetURL)
        try JSONEncoder().encode(ModelBundleMetadata(
            name: "Recoverable Model",
            family: "test",
            assets: ["main": assetURL.lastPathComponent],
        )).write(to: root.appendingPathComponent("metadata.json"))
        let descriptor = ModelResourceDescriptor(
            kind: "test",
            bundleDescriptor: ModelBundleDescriptor(
                family: "test",
                fallbackName: "Recoverable Model",
                requiredRelativePaths: [],
                acceptedAssetExtensions: ["aimodel"],
            ),
            preprocessingVersion: "test-v1",
            configurationVersion: "test-v1",
        )
        let manager = RawCullAIModelResourceManager(
            candidateURLs: [root],
            factory: ModelProviderFactory(descriptor: descriptor) { _ in
                guard try Data(contentsOf: assetURL).first == 1 else {
                    throw RecoverableModelError.corrupt
                }
                return CachedTestModelProvider()
            },
        )

        #expect(try await manager.load().provider != nil)

        try Data([9, 9]).write(to: assetURL)
        let corrupt = try await manager.load()
        #expect(corrupt.provider == nil)
        #expect(corrupt.providerInitializationFailure != nil)

        try FileManager.default.removeItem(at: assetURL)
        let missing = try await manager.load()
        #expect(missing.provider == nil)
        #expect(missing.capability.resource == nil)

        try Data([1, 2, 3]).write(to: assetURL)
        let restored = try await manager.load()
        #expect(restored.provider != nil)
        #expect(restored.providerInitializationFailure == nil)
    }

    @MainActor
    @Test
    func `Cancelling Settings refresh cancels its evidence scan`() async {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = isolatedPaths(root: root)
        let modelRuntime = RawCullAIModelRuntime(paths: paths)
        let probe = SavedEvidenceCancellationProbe()
        let model = RawCullAISettingsModel(
            modelRuntime: modelRuntime,
            evidenceScan: {
                try await probe.scan()
            },
        )

        let refresh = Task {
            await model.refresh()
        }
        await probe.waitUntilStarted()
        refresh.cancel()
        await refresh.value

        #expect(await probe.didObserveCancellation())
        #expect(model.isScanningSavedBurstData == false)
        #expect(model.savedBurstEvidence == nil)
    }

    @MainActor
    @Test
    func `CLIP enablement and exclusive model selection persist`() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let defaultsSuite = "RawCullAIModelRuntimeTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { userDefaults.removePersistentDomain(forName: defaultsSuite) }
        userDefaults.set(
            RawCullCLIPModel.dataComp.rawValue,
            forKey: RawCullAISettingsModel.selectedCLIPModelPreferenceKey,
        )

        let paths = isolatedPaths(root: root)
        let modelRuntime = RawCullAIModelRuntime(paths: paths)
        let applicationState = RawCullApplicationState.make(
            modelRuntime: modelRuntime,
            similarityArtifactStore: PerFileAnalysisArtifactStore(
                storageDirectory: root.appendingPathComponent(
                    "SimilarityArtifacts",
                    isDirectory: true,
                ),
            ),
            userDefaults: userDefaults,
            evidenceScan: { .success(.empty) },
            modelDownloadCatalog: RawCullAIModelDownloadCatalog(models: []),
            rawCullVersion: "test",
        )
        let model = applicationState.intelligenceRuntime.settingsModel

        #expect(model.useCLIPForSimilarity)
        #expect(model.selectedCLIPModel == .dataComp)
        await model.refresh()
        #expect(model.qwenModelStatus == .missing(expectedLocations: []))
        #expect(
            applicationState.viewModel.similarityModel.backendDescriptor.backend
                == "vision-feature-print",
        )
        model.useCLIPForSimilarity = false
        #expect(!model.useCLIPForSimilarity)
        #expect(userDefaults.bool(forKey: RawCullAISettingsModel.useCLIPPreferenceKey) == false)
        #expect(
            applicationState.viewModel.similarityModel.backendDescriptor.backend
                == "vision-feature-print",
        )

        model.useCLIPForSimilarity = true
        model.selectedCLIPModel = .dataComp
        #expect(model.useCLIPForSimilarity)
        #expect(model.selectedCLIPModel == .dataComp)
        #expect(userDefaults.bool(forKey: RawCullAISettingsModel.useCLIPPreferenceKey))
        #expect(
            userDefaults.string(
                forKey: RawCullAISettingsModel.selectedCLIPModelPreferenceKey,
            ) == RawCullCLIPModel.dataComp.rawValue,
        )
        #expect(
            applicationState.viewModel.similarityModel.backendDescriptor.backend
                == "vision-feature-print",
        )
        let relaunchedModel = RawCullAISettingsModel(
            modelRuntime: modelRuntime,
            userDefaults: userDefaults,
        )
        #expect(relaunchedModel.useCLIPForSimilarity)
        #expect(relaunchedModel.selectedCLIPModel == .dataComp)
    }

    @MainActor
    @Test
    func `blocked segmenters are excluded and rejected`() throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let defaultsSuite = "RawCullAIModelRuntimeTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { userDefaults.removePersistentDomain(forName: defaultsSuite) }

        let modelRuntime = RawCullAIModelRuntime(paths: isolatedPaths(root: root))

        let model = RawCullAISettingsModel(
            modelRuntime: modelRuntime,
            userDefaults: userDefaults,
            modelDownloadCatalog: RawCullAIModelDownloadCatalog(models: []),
        )

        #expect(RawCullAIModelInclusion.segmentationModels == [.sam3])
        #expect(model.selectedSegmentationModel == .sam3)

        #expect(model.selectedSegmentationModel == .sam3)
        let relaunchedModel = RawCullAISettingsModel(
            modelRuntime: modelRuntime,
            userDefaults: userDefaults,
            modelDownloadCatalog: RawCullAIModelDownloadCatalog(models: []),
        )
        #expect(relaunchedModel.selectedSegmentationModel == .sam3)
    }

    @Test(arguments: [8, 15, 16, 24, 32, 48])
    @MainActor func `Review memory limits apply to the Qwen presets only`(gigabytes: UInt64) throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ReviewMemoryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = RawCullAIModelRuntime(paths: isolatedPaths(root: root))
        let model = RawCullAISettingsModel(
            modelRuntime: runtime, userDefaults: defaults,
            modelDownloadCatalog: RawCullAIModelDownloadCatalog(models: []),
            physicalMemory: gigabytes * 1024 * 1024 * 1024,
        )
        #expect(model.canRunQwenReview == (gigabytes >= 16))
        #expect(model.shouldWarnAboutQwenReviewMemory == (gigabytes < 32))
        #expect(model.memoryInGB == Double(gigabytes))
    }

    @Test @MainActor func `the obsolete Objects mask cache is removed at launch`() async throws {
        let root = isolatedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = isolatedPaths(root: root)
        try FileManager.default.createDirectory(at: paths.objectMaskDirectory, withIntermediateDirectories: true)
        try Data("old mask".utf8).write(to: paths.objectMaskDirectory.appendingPathComponent("mask.png"))
        _ = RawCullAIModelRuntime(paths: paths)
        for _ in 0 ..< 50 where FileManager.default.fileExists(atPath: paths.objectMaskDirectory.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!FileManager.default.fileExists(atPath: paths.objectMaskDirectory.path))
    }

    private func isolatedRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCullAIModelRuntimeTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func isolatedPaths(root: URL) -> RawCullAIPaths {
        RawCullAIPaths(
            applicationSupportRoot: root.appendingPathComponent(
                "Application Support",
                isDirectory: true,
            ),
            cachesRoot: root.appendingPathComponent("Caches", isDirectory: true),
        )
    }
}

private final class CachedTestModelProvider: Sendable {}

private enum RecoverableModelError: Error {
    case corrupt
}

private actor SavedEvidenceCancellationProbe {
    private var started = false
    private var observedCancellation = false

    func scan() async throws -> RawCullSavedBurstEvidenceScanResult {
        started = true
        do {
            try await Task.sleep(for: .seconds(30))
            return .success(.empty)
        } catch is CancellationError {
            observedCancellation = true
            throw CancellationError()
        }
    }

    func waitUntilStarted() async {
        while !started {
            await Task.yield()
        }
    }

    func didObserveCancellation() -> Bool {
        observedCancellation
    }
}

private nonisolated struct SavedBurstEvidencePayload: Encodable {
    let schemaVersion: Int
    let similaritySignature: BurstSimilaritySignature
    let embeddings: [UUID: SimilarityArtifact]
    let groups: [SavedBurstEvidenceGroup]
}

private nonisolated struct SavedBurstEvidenceGroup: Encodable {
    let fileIDs: [UUID]
}

private extension RawCullSavedBurstEvidenceScanResult {
    var evidence: RawCullSavedBurstEvidence? {
        guard case let .success(evidence) = self else { return nil }
        return evidence
    }
}
