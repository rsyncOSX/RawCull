import OSLog
import SwiftUI

struct BurstGroupsHomeView: View {
    @Environment(SelectionModel.self) private var selection
    @Environment(BurstWorkflowController.self) private var burstWorkflow
    @Environment(CatalogController.self) private var catalogController
    @Environment(SharpnessScoringModel.self) private var sharpnessModel
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(BurstBatchAssessment.self) private var burstBatch: BurstBatchAssessment?
    @Environment(SoftFrameCheck.self) private var softFrameCheck: SoftFrameCheck?
    @Environment(AIAssessmentNavigation.self) private var assessmentNavigation: AIAssessmentNavigation?
    let similarityFeature: RawCullSimilarityFeature
    let semanticSearchFeature: RawCullSemanticSearchFeature
    @Binding var analyzeBurstsRequested: Bool
    let similarityThresholdChanged: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            BurstGroupsSidebar(
                summary: summary,
                resultsAreAvailable: resultsAreAvailable,
                showResults: showResults,
            )
            .frame(width: 270)
            .disabled(aiWorkIsRunning)
            .help(aiWorkIsRunning ? "Available when the AI work finishes or is cancelled." : "")

            Divider()

            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        BurstGroupsHomeHeader(
                            maintenanceActionsAreDisabled: controlsAreBusy || burstBatch?.isRunning == true
                                || softFrameCheck?.isRunning == true,
                            reindex: reindex,
                            indexSimilarity: indexSimilarity,
                        )

                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 16) {
                                nextUpCard.frame(minWidth: 680)
                                reviewDataCard.frame(width: 290)
                            }
                            VStack(spacing: 16) {
                                nextUpCard
                                reviewDataCard
                            }
                        }

                        Text("Your queue")
                            .font(.headline)
                            .padding(.horizontal, 4)

                        queueCards

                        if let burstBatch {
                            BurstBatchAssessmentCard(
                                batch: burstBatch,
                                disabledReason: batchDisabledReason(burstBatch),
                                hasResults: !(assessmentNavigation?.sessionEntries.isEmpty ?? true),
                                ownsLastRun: burstBatch.runContext.map {
                                    isCurrent(catalog: $0.catalog, generation: $0.generation)
                                } ?? false,
                                closestCallCount: resultsAreAvailable ? BurstBatchAssessment.closestCallCount(
                                    groups: burstWorkflow.burstGroupsInActiveCatalogScope,
                                    results: burstWorkflow.burstAnalysisResults,
                                ) : 0,
                                start: startBatchAssessment,
                                resume: resumeBatchAssessment,
                                viewResults: viewBatchResults,
                            )
                        }

                        if let softFrameCheck {
                            let bursts = softFrameBursts
                            SoftFrameBatchCard(
                                check: softFrameCheck,
                                bursts: bursts,
                                disabledReason: softFrameDisabledReason(softFrameCheck),
                                ownsLastRun: softFrameCheck.batch.map {
                                    isCurrent(catalog: $0.catalog, generation: $0.generation)
                                } ?? false,
                                start: { startSoftFrameCheck($0, bursts: bursts) },
                            )
                            .task(id: softFrameRestoreID(softFrameCheck)) {
                                await softFrameCheck.restore(softFrameCandidates.flatMap(\.files))
                            }
                        }

                        Text("Recent groups")
                            .font(.headline)
                            .padding(.horizontal, 4)

                        recentGroupsCard
                    }
                    .frame(maxWidth: 1320, alignment: .leading)
                    .padding(32)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 760, minHeight: 560)
    }

    private var nextUpCard: some View {
        BurstNextUpCard(
            resultsAreAvailable: resultsAreAvailable,
            fileCount: catalogController.activeCatalogFiles.count,
            completedCount: completedCount,
            groupCount: burstGroupCount,
            controlsAreBusy: controlsAreBusy,
            catalogPreparation: catalogPreparationPresentation,
            analyzeBursts: analyzeBursts,
            openNeedsReview: { showResults(.needsReview) },
        )
    }

    private var reviewDataCard: some View {
        burstDataStatus
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
            .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(.separator.opacity(0.65), lineWidth: 1)
            }
            .accessibilityElement(children: .contain)
    }

    private var queueCards: some View {
        HStack(spacing: 16) {
            BurstQueueActionCard(
                title: "Needs review",
                detail: "Open bursts that need your decision.",
                count: summary.needsReview,
                color: .red,
                systemImage: "exclamationmark.triangle",
                action: { showResults(.needsReview) },
            )
            BurstQueueActionCard(
                title: "Saved for later",
                detail: "Bursts you’ve deferred for later.",
                count: summary.deferred,
                color: .orange,
                systemImage: "bookmark",
                action: { showResults(.deferred) },
            )
            BurstQueueActionCard(
                title: "Completed",
                detail: "Bursts you’ve finished reviewing.",
                count: completedCount,
                color: .green,
                systemImage: "checkmark.circle",
                action: { showResults(.reviewed) },
            )
        }
        .disabled(!resultsAreAvailable)
    }

    private var burstDataStatus: some View {
        let files = catalogController.activeCatalogFiles
        let sharpness = sharpnessModel
        let backend = similarityFeature.backend.kind
        return VStack(alignment: .leading, spacing: 12) {
            Text("Review data").font(.subheadline.weight(.semibold))
            BurstDataStatusRow(
                title: "Sharpness",
                detail: "Ranks frames by sharpness.",
                count: files.count { sharpness.scores[$0.id] != nil },
                total: files.count,
                isRunning: sharpness.isScoring || sharpness.isCalibratingSharpnessScoring,
            )
            BurstDataStatusRow(
                title: "CLIP index",
                detail: "Groups visually similar photos.",
                count: similarityFeature.indexedFileCount(for: files, backend: .clip),
                total: files.count,
                isRunning: backend == .clip && similarityFeature.indexing.isIndexing,
                isUsed: backend == .clip,
            )
            BurstDataStatusRow(
                title: "Vision",
                detail: backend == .clip ? "CLIP is used for similarity." : "Groups visually similar photos.",
                count: similarityFeature.indexedFileCount(for: files, backend: .vision),
                total: files.count,
                isRunning: backend == .vision && similarityFeature.indexing.isIndexing,
                isUsed: backend == .vision,
            )
            BurstDataStatusRow(
                title: "Subject evidence",
                detail: "Optional aid for subject-aware ranking.",
                count: files.count { sharpness.saliencyInfo[$0.id] != nil },
                total: files.count,
                isRunning: sharpness.isScoring,
                isOptional: true,
            )
            BurstDataStatusRow(
                title: "Burst groups",
                detail: "Combines similarity and capture order.",
                count: resultsAreAvailable ? files.count : 0,
                total: files.count,
                isRunning: similarityFeature.isGrouping || burstWorkflow.burstAnalysisProgress.isRunning,
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var recentGroupsCard: some View {
        if suggestedPicks.isEmpty {
            BurstRecentGroupsEmptyState(resultsAreAvailable: resultsAreAvailable)
        } else {
            BurstRecentGroupsCard(picks: suggestedPicks) { pick in
                burstWorkflow.burstReviewQueueFilter = .all
                similarityFeature.burstModeActive = true
                selection.selectedFileID = pick.file.id
            }
        }
    }

    private var summary: BurstReviewSummary {
        burstWorkflow.burstReviewSummary
    }

    private var resultsAreAvailable: Bool {
        burstWorkflow.hasCompletedBurstAnalysis
    }

    private var burstGroupCount: Int {
        summary.burstGroups
    }

    private var completedCount: Int {
        summary.completed
    }

    private var burstAnalysisIsBusy: Bool {
        analyzeBurstsRequested || burstWorkflow.burstAnalysisProgress.isRunning
    }

    /// Review, AI assessments and soft-frame checks hold the shared lease while they run.
    private var aiWorkIsRunning: Bool {
        CombinedReviewLease.shared.isHeld || burstBatch?.isRunning == true || softFrameCheck?.isRunning == true
            || controlsAreBusy
    }

    private var controlsAreBusy: Bool {
        burstWorkflow.isPreparingBurstCatalog
            || sharpnessModel.isCalibratingSharpnessScoring
            || sharpnessModel.isScoring
            || similarityFeature.isBusy
            || burstAnalysisIsBusy
    }

    private var catalogPreparationPresentation: BurstCatalogPreparationPresentation {
        let indexing = similarityFeature.indexing
        return BurstCatalogPreparationPresentation(
            isPreparingCatalog: burstWorkflow.isPreparingBurstCatalog,
            fileCount: catalogController.activeCatalogFiles.count,
            semanticIndexedCount: semanticSearchFeature.indexedFileCount,
            semanticCatalogCount: semanticSearchFeature.catalogFileCount,
            isIndexing: indexing.isIndexing,
            indexingProgress: indexing.completed,
            indexingTotal: indexing.total,
            indexingEstimatedSeconds: indexing.estimatedSeconds,
            isSavingIndex: indexing.phase == .saving,
            isCalibratingSharpness: sharpnessModel.isCalibratingSharpnessScoring,
            isScoringSharpness: sharpnessModel.isScoring,
            sharpnessScoreCount: sharpnessModel.scores.count,
            sharpnessProgress: sharpnessModel.scoringProgress,
            sharpnessTotal: sharpnessModel.scoringTotal,
            sharpnessEstimatedSeconds: sharpnessModel.scoringEstimatedSeconds,
            isFindingBurstGroups: similarityFeature.isGrouping
                || (burstWorkflow.isPreparingBurstCatalog
                    && burstWorkflow.burstAnalysisProgress.isRunning),
            burstAnalysisStep: burstWorkflow.burstAnalysisProgress.step,
            resultsAreAvailable: resultsAreAvailable,
            burstGroupCount: burstGroupCount,
        )
    }

    private var suggestedPicks: [BurstSuggestedPick] {
        let filesByID = Dictionary(
            uniqueKeysWithValues: catalogController.activeCatalogFiles.map { ($0.id, $0) },
        )
        return burstWorkflow.burstAnalysisResults.values
            .sorted { $0.groupID < $1.groupID }
            .compactMap { result in
                guard let id = result.recommendedFileID, let file = filesByID[id] else { return nil }
                return BurstSuggestedPick(
                    groupID: result.groupID,
                    file: file,
                    subject: sharpnessModel.saliencyInfo[id]?.subjectLabel,
                )
            }
            .prefix(3)
            .map { $0 }
    }

    /// Start is enabled only when every burst list is ready and no other heavy work runs.
    private func batchDisabledReason(_ batch: BurstBatchAssessment) -> String? {
        if let reason = batch.unavailableReason {
            return reason
        }
        if !resultsAreAvailable {
            return String(localized: "Available when the burst lists are ready.")
        }
        if controlsAreBusy {
            return String(localized: "Available when catalog preparation finishes.")
        }
        if batch.isBlockedByOtherAIWork {
            return String(localized: "Another AI task is running.")
        }
        if catalog.selectedSource == nil || burstGroupCount == 0 {
            return String(localized: "No bursts to assess.")
        }
        return nil
    }

    private func startBatchAssessment(_ scope: BurstBatchAssessment.Scope) {
        guard let burstBatch, let assessmentNavigation, let source = catalog.selectedSource,
              batchDisabledReason(burstBatch) == nil else { return }
        Logger.process.debugMessageOnly("BurstGroupsHomeView.startBatchAssessment(\(scope))")
        let generation = burstWorkflow.burstAnalysisGeneration
        let plan = BurstBatchAssessment.makePlan(
            catalog: source.url, catalogName: source.name, generation: generation,
            groups: burstWorkflow.burstGroupsInActiveCatalogScope,
            results: burstWorkflow.burstAnalysisResults,
            files: catalogController.activeCatalogFiles,
            scope: scope,
        )
        let workflow = burstWorkflow
        let catalog = catalog
        burstBatch.start(plan, navigation: assessmentNavigation) {
            workflow.burstAnalysisGeneration == generation && workflow.hasCompletedBurstAnalysis
                && catalog.selectedSource?.url.standardizedFileURL == source.url.standardizedFileURL
        }
    }

    private func resumeBatchAssessment() {
        guard let burstBatch, let assessmentNavigation, let plan = burstBatch.resumablePlan,
              batchDisabledReason(burstBatch) == nil else { return }
        Logger.process.debugMessageOnly("BurstGroupsHomeView.resumeBatchAssessment(\(burstBatch.remainingBursts) left)")
        let workflow = burstWorkflow
        let catalog = catalog
        let generation = plan.generation
        let catalogURL = plan.catalog.standardizedFileURL
        burstBatch.resume(navigation: assessmentNavigation) {
            workflow.burstAnalysisGeneration == generation && workflow.hasCompletedBurstAnalysis
                && catalog.selectedSource?.url.standardizedFileURL == catalogURL
        }
    }

    // MARK: Soft-frame check

    private struct SoftFrameRestoreID: Equatable {
        let catalog: URL?
        let generation: Int
        let photoCount: Int
        let model: String?
    }

    private func softFrameRestoreID(_ check: SoftFrameCheck) -> SoftFrameRestoreID {
        SoftFrameRestoreID(
            catalog: catalog.selectedSource?.url, generation: burstWorkflow.burstAnalysisGeneration,
            photoCount: resultsAreAvailable ? catalogController.activeCatalogFiles.count : 0, model: check.modelIdentity,
        )
    }

    private var softFrameCandidates: [SoftFrameBatchBursts.Candidate] {
        guard resultsAreAvailable else { return [] }
        return SoftFrameBatchBursts.candidates(
            groups: burstWorkflow.burstGroupsInActiveCatalogScope, results: burstWorkflow.burstAnalysisResults,
            files: catalogController.activeCatalogFiles,
        )
    }

    private var softFrameBursts: SoftFrameBatchBursts {
        let groups = burstWorkflow.burstGroupsInActiveCatalogScope
        return SoftFrameBatchBursts(
            candidates: softFrameCandidates,
            isReviewed: { groupID in
                switch burstWorkflow.burstReviewSession.reviewState(groupID: groupID, scopedGroups: groups) {
                case .reviewed, .decisionApplied, .manualWinnerOverride: true

                // A deferred burst still waits for a decision.
                case .none, .algorithmReviewed, .needsReview, .deferred: false
                }
            },
            isChecked: { BurstSoftFrames(burst: $0, check: softFrameCheck, sharpness: sharpnessModel).isChecked },
        )
    }

    private func isCurrent(catalog runCatalog: URL, generation: Int) -> Bool {
        burstWorkflow.burstAnalysisGeneration == generation && burstWorkflow.hasCompletedBurstAnalysis
            && catalog.selectedSource?.url.standardizedFileURL == runCatalog.standardizedFileURL
    }

    private func softFrameDisabledReason(_ check: SoftFrameCheck) -> String? {
        if check.isModelMissing {
            return String(localized: "Needs the SAM 3 model. Install it on the AI tab in Settings.")
        }
        if !resultsAreAvailable {
            return String(localized: "Available when the burst lists are ready.")
        }
        if controlsAreBusy {
            return String(localized: "Available when catalog preparation finishes.")
        }
        if check.isRunning || check.isBlockedByOtherAIWork {
            return String(localized: "Another AI task is running.")
        }
        if catalog.selectedSource == nil || burstGroupCount == 0 {
            return String(localized: "No bursts to check.")
        }
        return nil
    }

    private func startSoftFrameCheck(_ scope: SoftFrameBatchScope, bursts: SoftFrameBatchBursts) {
        guard let softFrameCheck, let source = catalog.selectedSource,
              softFrameDisabledReason(softFrameCheck) == nil else { return }
        Logger.process.debugMessageOnly("BurstGroupsHomeView.startSoftFrameCheck(\(scope))")
        let batch = SoftFrameCheck.Batch(
            scope: scope, catalog: source.url, generation: burstWorkflow.burstAnalysisGeneration,
        )
        let workflow = burstWorkflow
        let catalog = catalog
        softFrameCheck.start(bursts[scope], batch: batch, isBusy: controlsAreBusy) {
            workflow.burstAnalysisGeneration == batch.generation && workflow.hasCompletedBurstAnalysis
                && catalog.selectedSource?.url.standardizedFileURL == batch.catalog.standardizedFileURL
        }
    }

    private func viewBatchResults() {
        guard let assessmentNavigation, let first = assessmentNavigation.sessionEntries.first else { return }
        assessmentNavigation.openFromBurstList(first.id)
    }

    private func showResults(_ filter: BurstReviewQueueFilter) {
        burstWorkflow.burstReviewQueueFilter = filter
        similarityFeature.burstModeActive = true
    }

    private func analyzeBursts() {
        Logger.process.debugMessageOnly(
            "BurstGroupsHomeView.analyzeBursts(): Run button pressed",
        )
        analyzeBurstsRequested = true
        Task {
            defer { analyzeBurstsRequested = false }
            let restored = await burstWorkflow.restoreExistingFullCatalogBurstAnalysis()
            guard !Task.isCancelled else { return }
            if !restored {
                burstWorkflow.burstFullReindexRequest = .analyzeBursts
            }
        }
    }

    private func reindex() {
        Task {
            _ = await burstWorkflow.restoreExistingFullCatalogBurstAnalysis()
            guard !Task.isCancelled else { return }
            burstWorkflow.burstFullReindexRequest = .catalogTools
        }
    }

    private func indexSimilarity() {
        Task { await similarityFeature.indexCurrentCatalog() }
    }
}
