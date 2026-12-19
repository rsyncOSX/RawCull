import Foundation
import PhotoAIContracts

nonisolated struct RawCullIntelligenceConfigurationIdentity: Equatable, Sendable {
    let similarityBackend: SimilarityBackendDescriptor
    let similarityArtifactBackends: [SimilarityBackendDescriptor]
    let semanticSearchCapability: RawCullSemanticSearchCapabilityStatus
    let semanticSearchBackend: SimilarityBackendDescriptor?
    let segmentationModel: RawCullSegmentationModel
}

@MainActor
struct RawCullSimilarityConfiguration {
    let service: any RawCullSimilarityServicing
}

@MainActor
struct RawCullSemanticSearchConfiguration {
    let capability: RawCullSemanticSearchCapabilityStatus
    let service: (any RawCullSemanticSearchServicing)?
}

/// One complete, ordered settings decision for RawCull's intelligence runtime.
///
/// Service values stay on the main actor. Only the descriptor-based identity is
/// `Sendable`, which prevents concrete providers from crossing isolation domains.
@MainActor
struct RawCullIntelligenceConfiguration {
    let revision: UInt64
    let similarity: RawCullSimilarityConfiguration
    let semanticSearch: RawCullSemanticSearchConfiguration
    let segmentationModel: RawCullSegmentationModel

    var identity: RawCullIntelligenceConfigurationIdentity {
        RawCullIntelligenceConfigurationIdentity(
            similarityBackend: similarity.service.backendDescriptor,
            similarityArtifactBackends: similarity.service.artifactBackendDescriptors,
            semanticSearchCapability: semanticSearch.capability,
            semanticSearchBackend: semanticSearch.service?.backendDescriptor,
            segmentationModel: segmentationModel,
        )
    }
}

@MainActor
protocol RawCullIntelligenceConfigurationApplying: AnyObject {
    @discardableResult
    func apply(
        configuration: RawCullIntelligenceConfiguration,
    ) -> RawCullAICapabilities
}

/// Stable application-owned lifetime for RawCull's intelligence models.
@MainActor
final class RawCullIntelligenceRuntime: RawCullIntelligenceConfigurationApplying {
    let modelRuntime: RawCullAIModelRuntime
    let similarityFeature: RawCullSimilarityFeature
    let semanticSearchFeature: RawCullSemanticSearchFeature
    let combinedReviewFeature: CombinedReviewFeature
    /// Which review the record window shows; shared by Review and that window.
    let reviewRecordNavigation = CombinedReviewRecordNavigation()
    let settingsModel: RawCullAISettingsModel
    let modelDownloadsModel: RawCullAIModelDownloadsModel
    private(set) var lastAppliedConfigurationIdentity:
        RawCullIntelligenceConfigurationIdentity?
    private(set) var lastAcceptedConfigurationRevision: UInt64?

    init(
        modelRuntime: RawCullAIModelRuntime,
        similarityFeature: RawCullSimilarityFeature,
        semanticSearchFeature: RawCullSemanticSearchFeature,
        settingsModel: RawCullAISettingsModel,
        applicationContext: any RawCullSimilarityApplicationContext,
    ) {
        self.modelRuntime = modelRuntime
        self.similarityFeature = similarityFeature
        self.semanticSearchFeature = semanticSearchFeature
        combinedReviewFeature = CombinedReviewFeature { [weak modelRuntime, weak settingsModel] in
            guard let modelRuntime else { throw ReviewRunError.modelUnavailable }
            // Without Qwen only Focus check can run; the run checks the models its preset needs.
            let url: URL? = if case let .available(url, _) = settingsModel?.currentQwenStatus {
                url
            } else {
                nil
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let identity = try String(decoding: encoder.encode(modelRuntime.sam3Configuration.modelIdentity), as: UTF8.self)
            return try CombinedReviewLiveBackend(qwen: modelRuntime.qwenInference, qwenURL: url,
                                                 segmentation: modelRuntime.combinedSegmentationService(), samIdentity: identity,
                                                 clipProvider: modelRuntime.clipSimilarityProviders[.dataComp] ?? modelRuntime.clipSimilarityProviders[.openAI],
                                                 clipURL: modelRuntime.clipSimilarityModelLocations[.dataComp] ?? modelRuntime.clipSimilarityModelLocations[.openAI])
        }
        self.settingsModel = settingsModel
        self.modelDownloadsModel = settingsModel.modelDownloadsModel
        if !settingsModel.canRunQwenReview {
            combinedReviewFeature.qwenUnavailableReason = String(
                localized: "Describe and Full need at least 16 GB of unified memory. Focus check runs on this Mac.",
            )
        } else if settingsModel.shouldWarnAboutQwenReviewMemory {
            combinedReviewFeature.qwenMemoryNotice = String(
                localized: "Describe and Full use a lot of memory. Under 32 GB, close other demanding apps.",
            )
        }
        similarityFeature.bindApplicationContext(applicationContext)

        assert(
            self.semanticSearchFeature.sharesSimilarityFeatureIdentity(
                with: similarityFeature,
            ),
        )
        assert(settingsModel.sharesModelRuntimeIdentity(modelRuntime))
    }

    @discardableResult
    func apply(
        configuration: RawCullIntelligenceConfiguration,
    ) -> RawCullAICapabilities {
        let incomingIdentity = configuration.identity

        if let lastAcceptedConfigurationRevision {
            guard configuration.revision > lastAcceptedConfigurationRevision else {
                assert(
                    configuration.revision < lastAcceptedConfigurationRevision
                        || incomingIdentity == lastAppliedConfigurationIdentity,
                    "One configuration revision described multiple identities.",
                )
                return modelRuntime.capabilities()
            }
        }

        let previousIdentity = lastAppliedConfigurationIdentity
        guard previousIdentity != incomingIdentity else {
            lastAcceptedConfigurationRevision = configuration.revision
            return modelRuntime.capabilities()
        }

        if previousIdentity?.segmentationModel != incomingIdentity.segmentationModel {
            modelRuntime.setSelectedSegmentationModel(configuration.segmentationModel)
        }

        if previousIdentity?.similarityBackend != incomingIdentity.similarityBackend
            || previousIdentity?.similarityArtifactBackends
            != incomingIdentity.similarityArtifactBackends {
            similarityFeature.replaceSimilarityService(configuration.similarity.service)
        }

        if previousIdentity?.semanticSearchCapability
            != incomingIdentity.semanticSearchCapability
            || previousIdentity?.semanticSearchBackend
            != incomingIdentity.semanticSearchBackend {
            similarityFeature.replaceSemanticSearchConfiguration(
                capability: configuration.semanticSearch.capability,
                service: configuration.semanticSearch.service,
            )
        }

        lastAppliedConfigurationIdentity = incomingIdentity
        lastAcceptedConfigurationRevision = configuration.revision
        return modelRuntime.capabilities()
    }
}

/// The two stable roots retained by `RawCullApp`.
///
/// Keeping assembly here makes duplicate intelligence models difficult to create
/// while leaving general application state outside the intelligence runtime.
@MainActor
struct RawCullApplicationState {
    let intelligenceRuntime: RawCullIntelligenceRuntime
    let viewModel: RawCullViewModel
    let softFrameCheck: SoftFrameCheck

    static func live() -> RawCullApplicationState {
        make(modelRuntime: RawCullAIModelRuntime())
    }

    static func make(
        modelRuntime: RawCullAIModelRuntime,
        similarityArtifactStore: any SimilarityArtifactStoring = PerFileAnalysisArtifactStore.shared,
        userDefaults: UserDefaults = .standard,
        evidenceScan: (@Sendable () async throws -> RawCullSavedBurstEvidenceScanResult)? = nil,
        modelDownloadCatalog: RawCullAIModelDownloadCatalog = .production,
        modelDownloadCoordinator: RawCullAIModelDownloadCoordinator? = nil,
        rawCullVersion: String? = nil,
    ) -> RawCullApplicationState {
        let modelDownloadsModel = RawCullAIModelDownloadsModel(
            paths: modelRuntime.paths,
            catalog: modelDownloadCatalog,
            coordinator: modelDownloadCoordinator,
            rawCullVersion: rawCullVersion,
        )
        let settingsModel = RawCullAISettingsModel(
            modelRuntime: modelRuntime,
            evidenceScan: evidenceScan,
            userDefaults: userDefaults,
            modelDownloadsModel: modelDownloadsModel,
        )
        let initialConfiguration = settingsModel.configurationSnapshot()
        let similarityModel = SimilarityScoringModel(
            similarityService: initialConfiguration.similarity.service,
            semanticSearchCapability: initialConfiguration.semanticSearch.capability,
            semanticSearchService: initialConfiguration.semanticSearch.service,
            artifactStore: similarityArtifactStore,
        )
        let similarityFeature = RawCullSimilarityFeature(
            similarityModel: similarityModel,
        )
        let semanticSearchFeature = RawCullSemanticSearchFeature(
            similarityModel: similarityModel,
            similarityFeature: similarityFeature,
        )
        let subjectMasks = ReviewSubjectMasks()
        let viewModel = RawCullViewModel(
            similarityModel: similarityModel,
            similarityFeature: similarityFeature,
            semanticSearchFeature: semanticSearchFeature,
            subjectMasks: subjectMasks,
        )
        let intelligenceRuntime = RawCullIntelligenceRuntime(
            modelRuntime: modelRuntime,
            similarityFeature: similarityFeature,
            semanticSearchFeature: semanticSearchFeature,
            settingsModel: settingsModel,
            applicationContext: viewModel.catalogController,
        )
        semanticSearchFeature.bindApplicationTarget(viewModel.catalogController)
        settingsModel.bindConfigurationConsumer(intelligenceRuntime)
        subjectMasks.bind(intelligenceRuntime.combinedReviewFeature)
        let outlineAccess = SubjectOutlineAccess(
            // Reading the settings model's status makes views update when the models change;
            // the model runtime itself isn't observable.
            isUnavailable: { [weak modelRuntime, weak settingsModel] in
                _ = settingsModel?.capabilities
                return switch modelRuntime?.capabilities().segmentationModelStatus(for: .sam3) {
                case .available, .checking: false
                default: true
                }
            },
            finder: { [weak modelRuntime, weak settingsModel] in
                if let finder = modelRuntime?.subjectOutlineFinder() { return finder }
                // The first check of the installed models may not have finished yet.
                await settingsModel?.refresh()
                return modelRuntime?.subjectOutlineFinder()
            },
            modelIdentity: { [weak modelRuntime, weak settingsModel] in
                _ = settingsModel?.capabilities
                return modelRuntime?.subjectOutlineModelIdentity()
            },
        )

        let softFrameCheck = SoftFrameCheck(access: outlineAccess)
        viewModel.burstWorkflow.bind(softFrameCheck: softFrameCheck)

        assert(viewModel.similarityFeature === intelligenceRuntime.similarityFeature)
        assert(semanticSearchFeature.sharesSimilarityFeatureIdentity(with: similarityFeature))
        assert(viewModel.semanticSearchFeature === intelligenceRuntime.semanticSearchFeature)
        assert(
            settingsModel.modelDownloadsModel
                === intelligenceRuntime.modelDownloadsModel,
        )

        return RawCullApplicationState(
            intelligenceRuntime: intelligenceRuntime,
            viewModel: viewModel,
            softFrameCheck: softFrameCheck,
        )
    }
}
