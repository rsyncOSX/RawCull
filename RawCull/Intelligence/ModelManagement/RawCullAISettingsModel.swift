import Foundation

/// Settings-facing state for AI model-runtime readiness.
///
/// This model is the narrow boundary consumed by SwiftUI. It intentionally does
/// not expose PhotoAIKit providers, repositories, or the composition root.
@Observable @MainActor
final class RawCullAISettingsModel: RawCullAIManagedModelLocationsApplying {
    static let useCLIPPreferenceKey = "RawCullAI.useCLIPForSimilarity"
    static let selectedCLIPModelPreferenceKey = "RawCullAI.selectedCLIPModel"
    static let selectedSegmentationModelPreferenceKey =
        "RawCullAI.selectedSegmentationModel"

    private(set) var capabilities: RawCullAICapabilities
    private(set) var savedBurstEvidence: RawCullSavedBurstEvidence?
    private(set) var savedBurstScanFailure: String?
    private(set) var isScanningSavedBurstData = false
    private(set) var qwenModelStatus: RawCullAICapabilityStatus = .checking(
        expectedLocations: [],
    )
    let modelDownloadsModel: RawCullAIModelDownloadsModel
    let physicalMemory: UInt64

    /// Describe and Full load Qwen next to SAM 3 and CLIP; below 16 GB only Focus check runs.
    var canRunQwenReview: Bool {
        physicalMemory >= 16 * 1024 * 1024 * 1024
    }

    var shouldWarnAboutQwenReviewMemory: Bool {
        physicalMemory < 32 * 1024 * 1024 * 1024
    }

    var memoryInGB: Double {
        Double(physicalMemory) / (1024 * 1024 * 1024)
    }

    var useCLIPForSimilarity: Bool {
        get { prefersCLIPForSimilarity }
        set { setUseCLIPForSimilarity(newValue) }
    }

    var selectedCLIPModel: RawCullCLIPModel {
        get { selectedModel }
        set { setSelectedCLIPModel(newValue) }
    }

    var selectedCLIPModelStatus: RawCullAICapabilityStatus {
        capabilities.clipModelStatus(for: selectedModel)
    }

    var selectedSemanticSearchStatus: RawCullSemanticSearchCapabilityStatus {
        capabilities.semanticSearchStatus(for: selectedModel)
    }

    var selectedSegmentationModel: RawCullSegmentationModel {
        get { selectedSegmenter }
        set { setSelectedSegmentationModel(newValue) }
    }

    var selectedSegmentationModelStatus: RawCullAICapabilityStatus {
        capabilities.segmentationModelStatus(for: selectedSegmenter)
    }

    private var prefersCLIPForSimilarity: Bool
    private var selectedModel: RawCullCLIPModel
    private var selectedSegmenter: RawCullSegmentationModel
    @ObservationIgnored private let modelRuntime: RawCullAIModelRuntime
    @ObservationIgnored private let userDefaults: UserDefaults
    /// The installed Qwen model as Review's Describe and Full presets see it.
    @ObservationIgnored private(set) var currentQwenStatus: QwenModelStatus = .notConfigured
    @ObservationIgnored private weak var configurationConsumer:
        (any RawCullIntelligenceConfigurationApplying)?
    @ObservationIgnored private var configurationRevision: UInt64 = 0
    @ObservationIgnored private let evidenceScan: @Sendable () async throws
        -> RawCullSavedBurstEvidenceScanResult
    @ObservationIgnored private var refreshGeneration = 0
    /// The managed model locations last handed to the model runtime.
    @ObservationIgnored private var appliedModelLocations: [RawCullAIModelDownloadID: URL]?
    @ObservationIgnored private let lease: CombinedReviewLease

    init(
        modelRuntime: RawCullAIModelRuntime,
        evidenceScanner: RawCullSavedBurstEvidenceScanner? = nil,
        evidenceScan: (@Sendable () async throws -> RawCullSavedBurstEvidenceScanResult)? = nil,
        userDefaults: UserDefaults = .standard,
        modelDownloadsModel: RawCullAIModelDownloadsModel? = nil,
        modelDownloadCatalog: RawCullAIModelDownloadCatalog = .production,
        modelDownloadCoordinator: RawCullAIModelDownloadCoordinator? = nil,
        rawCullVersion: String? = nil,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        lease: CombinedReviewLease = .shared,
    ) {
        self.modelRuntime = modelRuntime
        self.lease = lease
        self.userDefaults = userDefaults
        self.physicalMemory = physicalMemory
        self.prefersCLIPForSimilarity = userDefaults.object(
            forKey: Self.useCLIPPreferenceKey,
        ) == nil ? true : userDefaults.bool(forKey: Self.useCLIPPreferenceKey)
        let savedCLIPModel = userDefaults.string(
            forKey: Self.selectedCLIPModelPreferenceKey,
        )
        .flatMap(RawCullCLIPModel.init(rawValue:))
        self.selectedModel = savedCLIPModel.flatMap { model in
            RawCullAIModelInclusion.clipModels.contains(model) ? model : nil
        }
            ?? RawCullAIModelInclusion.clipModels.first
            ?? .defaultSelection
        let savedSegmentationModel = userDefaults.string(
            forKey: Self.selectedSegmentationModelPreferenceKey,
        )
        .flatMap(RawCullSegmentationModel.init(rawValue:))
        self.selectedSegmenter = savedSegmentationModel.flatMap { model in
            RawCullAIModelInclusion.segmentationModels.contains(model) ? model : nil
        }
            ?? RawCullAIModelInclusion.segmentationModels.first
            ?? .defaultSelection
        let scanner = evidenceScanner ?? RawCullSavedBurstEvidenceScanner(
            cacheDirectory: modelRuntime.paths.burstAnalysisDirectory,
        )
        self.evidenceScan = evidenceScan ?? {
            try await scanner.scan()
        }
        self.modelDownloadsModel = modelDownloadsModel
            ?? RawCullAIModelDownloadsModel(
                paths: modelRuntime.paths,
                catalog: modelDownloadCatalog,
                coordinator: modelDownloadCoordinator,
                rawCullVersion: rawCullVersion,
            )
        self.capabilities = modelRuntime.capabilities()
        self.modelDownloadsModel.bindLocationsConsumer(self)
    }

    func subjectMaskCacheSize() async -> Int {
        await modelRuntime.subjectMaskDiskStore?.diskUsage() ?? 0
    }

    func clearSubjectMasks() async {
        await modelRuntime.subjectMaskMemoryStore.removeAll()
        await modelRuntime.subjectMaskDiskStore?.removeAll()
    }

    func sharesModelRuntimeIdentity(_ modelRuntime: RawCullAIModelRuntime) -> Bool {
        self.modelRuntime === modelRuntime
    }

    func applyManagedModelLocations(
        _ locations: [RawCullAIModelDownloadID: URL],
    ) async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        isScanningSavedBurstData = true
        defer {
            if refreshGeneration == generation {
                isScanningSavedBurstData = false
            }
        }

        // Settings tabs refresh every time they appear. Reapplying unchanged
        // models would stop the AI task holding the lease and unload Qwen, so
        // only the saved burst evidence is rescanned until that task ends.
        if lease.shouldDeferUnchangedModelRefresh, locations == appliedModelLocations {
            await rescanSavedBurstEvidence(generation: generation)
            return
        }

        do {
            if let qwenURL = locations[.qwen3VL2B] {
                applyQwenStatus(.checking(qwenURL.standardizedFileURL))
            }
            let qwenStatus = try await modelRuntime.applyManagedModelLocations(locations)
            appliedModelLocations = locations
            try Task.checkCancellation()
            guard refreshGeneration == generation else { return }
            applyQwenStatus(qwenStatus)

            async let refreshedCapabilities = modelRuntime.refreshCapabilities()
            async let savedEvidence = evidenceScan()
            let (capabilities, result) = try await (
                refreshedCapabilities,
                savedEvidence,
            )
            try Task.checkCancellation()
            guard refreshGeneration == generation else { return }

            self.capabilities = capabilities
            publishConfiguration()
            switch result {
            case let .success(evidence):
                savedBurstEvidence = evidence
                savedBurstScanFailure = nil

            case let .failure(reason):
                savedBurstEvidence = nil
                savedBurstScanFailure = reason
            }
        } catch is CancellationError {
            return
        } catch {
            guard refreshGeneration == generation else { return }
            savedBurstEvidence = nil
            savedBurstScanFailure = String(describing: error)
        }
    }

    private func rescanSavedBurstEvidence(generation: Int) async {
        do {
            let result = try await evidenceScan()
            try Task.checkCancellation()
            guard refreshGeneration == generation else { return }
            switch result {
            case let .success(evidence):
                savedBurstEvidence = evidence
                savedBurstScanFailure = nil

            case let .failure(reason):
                savedBurstEvidence = nil
                savedBurstScanFailure = reason
            }
        } catch is CancellationError {
            return
        } catch {
            guard refreshGeneration == generation else { return }
            savedBurstEvidence = nil
            savedBurstScanFailure = String(describing: error)
        }
    }

    func configurationSnapshot(
        revision: UInt64 = 0,
    ) -> RawCullIntelligenceConfiguration {
        RawCullIntelligenceConfiguration(
            revision: revision,
            similarity: RawCullSimilarityConfiguration(
                service: modelRuntime.similarityService(
                    prefersCLIP: prefersCLIPForSimilarity,
                    clipModel: selectedModel,
                ),
            ),
            semanticSearch: RawCullSemanticSearchConfiguration(
                capability: selectedSemanticSearchStatus,
                service: modelRuntime.semanticSearchService(clipModel: selectedModel),
            ),
            segmentationModel: selectedSegmenter,
        )
    }

    func bindConfigurationConsumer(
        _ consumer: any RawCullIntelligenceConfigurationApplying,
    ) {
        precondition(
            configurationConsumer == nil,
            "RawCullAISettingsModel configuration consumer may only be bound once.",
        )
        configurationConsumer = consumer
        publishConfiguration()
    }

    func refresh() async {
        await modelDownloadsModel.refresh()
    }

    func setUseCLIPForSimilarity(_ enabled: Bool) {
        guard prefersCLIPForSimilarity != enabled else { return }
        prefersCLIPForSimilarity = enabled
        userDefaults.set(enabled, forKey: Self.useCLIPPreferenceKey)
        publishConfiguration()
    }

    func setSelectedCLIPModel(_ model: RawCullCLIPModel) {
        guard RawCullAIModelInclusion.clipModels.contains(model), selectedModel != model else { return }
        selectedModel = model
        userDefaults.set(model.rawValue, forKey: Self.selectedCLIPModelPreferenceKey)
        publishConfiguration()
    }

    func setSelectedSegmentationModel(_ model: RawCullSegmentationModel) {
        guard RawCullAIModelInclusion.segmentationModels.contains(model), selectedSegmenter != model else { return }
        selectedSegmenter = model
        userDefaults.set(
            model.rawValue,
            forKey: Self.selectedSegmentationModelPreferenceKey,
        )
        publishConfiguration()
    }

    private func publishConfiguration() {
        guard let configurationConsumer else { return }
        configurationRevision &+= 1
        capabilities = configurationConsumer.apply(
            configuration: configurationSnapshot(
                revision: configurationRevision,
            ),
        )
    }

    private func applyQwenStatus(_ status: QwenModelStatus) {
        currentQwenStatus = status
        qwenModelStatus = status.capabilityStatus
        if case let .available(_, modelName) = status {
            EyeStateQwenSource.shared.publish(modelRuntime.qwenInference, modelName: modelName)
        } else {
            EyeStateQwenSource.shared.publish(nil, modelName: nil)
        }
    }
}

private nonisolated extension QwenModelStatus {
    var capabilityStatus: RawCullAICapabilityStatus {
        switch self {
        case .notConfigured:
            .missing(expectedLocations: [])

        case let .checking(url):
            .checking(expectedLocations: [url])

        case let .available(url, _):
            .available(location: url)

        case let .missing(url):
            .missing(expectedLocations: [url])

        case let .invalid(url, reason):
            .invalid(location: url, reason: reason)
        }
    }
}
