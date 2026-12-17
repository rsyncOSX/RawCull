import OSLog
import RawCullCore
import SwiftUI
import UniformTypeIdentifiers

struct RawCullMainView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) var openWindow
    @Environment(BurstBatchAssessment.self) private var burstBatch: BurstBatchAssessment?
    @Environment(SoftFrameCheck.self) private var softFrameCheck: SoftFrameCheck?

    @Bindable var viewModel: RawCullViewModel
    let similarityFeature: RawCullSimilarityFeature
    let semanticSearchFeature: RawCullSemanticSearchFeature
    let combinedReviewFeature: CombinedReviewFeature
    let aiSettingsModel: RawCullAISettingsModel
    let assessmentNavigation: AIAssessmentNavigation
    let assessmentPhotoAccess: (AnalysisJobStore.FollowUpRequest) throws -> RawCullCatalogGrant

    @State private var memoryWarningOpacity: Double = 0.3
    @State private var dismissedMemoryPressureWarning = false
    @State var columnVisibility = NavigationSplitViewVisibility.doubleColumn

    @State private var cgImage: CGImage?
    @State private var nsImage: NSImage?
    @State private var showCandidateInspector = false

    private var showsJPGExtractionProgressOverlay: Bool {
        viewModel.fileOperations.currentExtractAndSaveJPGsActor != nil && viewModel.navigation.mainViewMode != .loupe
    }

    var body: some View {
        // The banner sits above the split view so it takes its own space
        // instead of overlapping the sidebar and the photo.
        VStack(spacing: 0) {
            if let banner = visibleXMPImportBanner {
                XMPImportBannerView(banner: banner) {
                    viewModel.presentation.activeSheet = .xmpImport
                }
                Divider()
            }
            if showsNextStep {
                NextStepBar(
                    viewModel: viewModel,
                    semanticSearchFeature: semanticSearchFeature,
                    isBlockedByAI: toolbarIsDisabled,
                )
                Divider()
            }
            mainContent
        }
        .animation(reduceMotion ? nil : .default, value: visibleXMPImportBanner)
        .sheet(item: Bindable(viewModel.presentation).activeSheet) { sheet in
            switch sheet {
            case .stats:
                ScanStatsSheetView()

            case .scoringParams:
                ScoringParametersSheetView(
                    config: Bindable(viewModel.sharpnessModel.focusMaskModel).config,
                    thumbnailMaxPixelSize: Bindable(viewModel.sharpnessModel).thumbnailMaxPixelSize,
                    scoringQuality: Bindable(viewModel.sharpnessModel).scoringQuality,
                    scoringSource: Bindable(viewModel.sharpnessModel).scoringSource,
                    usesOutline: Bindable(viewModel.sharpnessModel).usesOutline,
                    outlineIsUnavailable: viewModel.sharpnessModel.outlineAccess?.isUnavailable() ?? true,
                    photoCount: viewModel.catalog.files.count,
                    outlineSecondsPerPhoto: viewModel.sharpnessModel.outlineSecondsPerPhoto,
                    hasCurrentScores: viewModel.sharpnessModel.hasCurrentScores,
                )

            case .extractJPGs:
                ExtractJPGsSheetView()

            case .xmpExport:
                XMPExchangeSheet(direction: .export)

            case .xmpImport:
                XMPExchangeSheet(direction: .import)
            }
        }
        .sheet(isPresented: Bindable(viewModel.presentation).showCopyARWFilesView, onDismiss: {
            guard viewModel.presentation.openXMPExportAfterCopySheet else { return }
            viewModel.presentation.openXMPExportAfterCopySheet = false
            viewModel.presentation.activeSheet = .xmpExport
        }) {
            CopyARWFilesView(
                sheetType: Bindable(viewModel.presentation).sheetType,
                remoteDataNumbers: Bindable(viewModel.fileOperations).remoteDataNumbers,
                showcopytask: Bindable(viewModel.presentation).showCopyARWFilesView,
            )
        }
        .alert(item: Bindable(viewModel.presentation).operationFailurePresentation) { presentation in
            Alert(
                title: Text(presentation.title),
                message: Text(presentation.message),
                dismissButton: .default(Text("OK")),
            )
        }
        .alert(persistenceAlertTitle, isPresented: persistenceErrorIsPresented) {
            Button("Retry") {
                Task {
                    await viewModel.culling.retryCullingPersistence()
                }
            }
            if viewModel.ratings.cullingModel.hasRestorableBackup {
                Button("Restore Backup") {
                    Task {
                        await viewModel.culling.archiveCullingStoreAndRestoreBackup()
                    }
                }
            }
            if viewModel.ratings.cullingModel.persistenceLoadFailure != nil {
                Button("Archive Damaged File and Reset", role: .destructive) {
                    Task {
                        await viewModel.culling.archiveCullingStoreAndReset()
                    }
                }
            }
        } message: {
            Text(persistenceAlertMessage)
        }
        .alert(findsBurstsFirstTime ? "Find Burst Groups?" : "Full Burst Re-index?", isPresented: burstFullReindexIsPresented) {
            if viewModel.burstWorkflow.hasExistingBurstGroupIndex {
                Button("Use Existing Index") {
                    viewModel.burstWorkflow.burstFullReindexRequest = nil
                    viewModel.burstWorkflow.useExistingBurstGroupIndex()
                }
            }

            Button(findsBurstsFirstTime ? "Find Burst Groups" : "Full Re-index", role: findsBurstsFirstTime ? nil : .destructive) {
                let request = viewModel.burstWorkflow.burstFullReindexRequest
                viewModel.burstWorkflow.burstFullReindexRequest = nil
                Task {
                    let generation = viewModel.burstWorkflow.burstCatalogPreparationGeneration &+ 1
                    await viewModel.burstWorkflow.reindexBurstAnalysis(
                        reusesComparedPhotos: request == .analyzeBursts,
                    )
                    // Cancelling starts a new generation; then stay where the user is.
                    guard !Task.isCancelled,
                          viewModel.burstWorkflow.burstCatalogPreparationGeneration == generation,
                          request == .semanticReview,
                          viewModel.burstWorkflow.hasExistingBurstGroupIndex
                    else { return }
                    viewModel.burstWorkflow.useExistingBurstGroupIndex()
                }
            }

            Button("Scoring Parameters…") {
                viewModel.burstWorkflow.burstFullReindexRequest = nil
                // The sheet can open only after the alert is gone.
                Task { viewModel.presentation.activeSheet = .scoringParams }
            }

            Button("Cancel", role: .cancel) {
                viewModel.burstWorkflow.burstFullReindexRequest = nil
            }
        } message: {
            if findsBurstsFirstTime {
                Text("RawCull scores sharpness and compares all \(viewModel.catalog.files.count) photos on this Mac. Photos it has already compared are reused. \(burstPreparationTime)")
            } else {
                Text(
                    "This will rescore sharpness and recompute similarity for all \(viewModel.catalog.files.count) catalog files. \(burstPreparationTime) Clear Search never performs this operation.",
                )
            }
        }
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                memoryWarningOpacity = 0.8
            } else if viewModel.presentation.memoryPressureWarning {
                startMemoryWarningFlash()
            }
        }
        .onChange(of: viewModel.burstWorkflow.activeBurstComparisonGroupID) { oldGroupID, newGroupID in
            if oldGroupID != newGroupID {
                viewModel.burstWorkflow.showsDetailedBurstComparison = false
            }
        }
        .focusedSceneValue(\.extractJPGs, Bindable(viewModel.presentation).focusExtractJPGs)
        .focusedSceneValue(\.aborttask, Bindable(viewModel.presentation).focusAbortTask)
        .focusedSceneValue(\.addCatalog, Bindable(viewModel.presentation).isShowingPicker)
        .focusedSceneValue(\.copyTaggedFiles, Bindable(viewModel.presentation).focusCopyTaggedFiles)
        .focusedSceneValue(\.xmpExport, Bindable(viewModel.presentation).focusXMPExport)
        .focusedSceneValue(\.xmpImport, Bindable(viewModel.presentation).focusXMPImport)
        .focusedSceneValue(
            \.canCopyTaggedFiles,
            viewModel.catalog.selectedSource != nil && !viewModel.catalog.isCreatingThumbnails,
        )
        .onChange(of: viewModel.presentation.focusExtractJPGs) { _, shouldPresent in
            guard shouldPresent else { return }
            viewModel.presentation.focusExtractJPGs = false
            viewModel.fileOperations.presentExtractJPGsSheet()
        }
        .onChange(of: viewModel.presentation.focusCopyTaggedFiles) { _, shouldPresent in
            guard shouldPresent else { return }
            viewModel.presentation.focusCopyTaggedFiles = false
            viewModel.presentation.sheetType = .copytasksview
            viewModel.presentation.showCopyARWFilesView = true
        }
        .onChange(of: viewModel.presentation.focusXMPExport) { _, shouldPresent in
            guard shouldPresent else { return }
            viewModel.presentation.focusXMPExport = false
            viewModel.presentation.activeSheet = .xmpExport
        }
        .onChange(of: viewModel.presentation.focusXMPImport) { _, shouldPresent in
            guard shouldPresent else { return }
            viewModel.presentation.focusXMPImport = false
            viewModel.presentation.activeSheet = .xmpImport
        }
    }

    private var showsNextStep: Bool {
        assessmentNavigation.presentedID == nil && !viewModel.zoomOverlay.isVisible
    }

    private var visibleXMPImportBanner: XMPImportBanner? {
        guard assessmentNavigation.presentedID == nil,
              let banner = viewModel.xmpExchange.banner,
              banner.folder == viewModel.catalog.selectedSource?.url
        else { return nil }
        return banner
    }

    private var mainContent: some View {
        ZStack {
            if assessmentNavigation.presentedID != nil {
                AIAssessmentWorkspace(
                    navigation: assessmentNavigation,
                    photoAccess: assessmentPhotoAccess,
                )
                .navigationTitle("AI Assessment")
            } else {
                switch viewModel.navigation.mainViewMode {
                case .loupe:
                    loupeSplit

                case .grid:
                    gridSplit

                case .similarityGrid:
                    similarityGridSplit

                case .ratedGrid:
                    ratedGridSplit

                case .comparisonGrid:
                    comparisonGridSplit

                case .combinedReview:
                    combinedReviewSplit
                }
            }

            if viewModel.zoomOverlay.isVisible {
                ZoomOverlayView()
                    .transition(.opacity)
                    .zIndex(10)
            }

            if showsJPGExtractionProgressOverlay {
                VStack {
                    Spacer()

                    ProgressCount(
                        completed: viewModel.fileOperations.fileOperationCompleted,
                        total: viewModel.fileOperations.fileOperationTotal,
                        estimatedSeconds: viewModel.fileOperations.fileOperationEstimatedSeconds,
                        statusText: "Extracting JPGs",
                    )
                    .frame(maxWidth: 480)
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1),
                    )
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                    .padding(.bottom, 24)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(12)
            }
        }
    }

    private var persistenceErrorIsPresented: Binding<Bool> {
        Binding(
            get: { !viewModel.ratings.cullingModel.isTerminationPending && viewModel.ratings.cullingModel.persistenceError != nil },
            set: { _ in },
        )
    }

    private var persistenceAlertTitle: String {
        viewModel.ratings.cullingModel.persistenceLoadFailure == nil
            ? "Changes Not Saved"
            : "Saved Culling Data Is Damaged"
    }

    private var persistenceAlertMessage: String {
        if viewModel.ratings.cullingModel.persistenceLoadFailure != nil {
            let backup = viewModel.ratings.cullingModel.hasRestorableBackup
                ? " A backup is available; it may lack the most recent changes. Restoring it keeps the damaged file in an archive."
                : ""
            return "RawCull preserved the damaged file and blocked rating changes so it cannot be overwritten.\(backup) Retry after repairing the file, or archive it and start with an empty saved-data store.\n\n\(viewModel.ratings.cullingModel.persistenceError ?? "Unknown error")"
        }
        return "RawCull could not save ratings and culling changes. Your changes remain in memory. Retry before quitting.\n\n\(viewModel.ratings.cullingModel.persistenceError ?? "Unknown error")"
    }

    /// Nothing is replaced, so the alert doesn't warn about a re-index.
    private var findsBurstsFirstTime: Bool {
        viewModel.burstWorkflow.burstFullReindexRequest == .analyzeBursts
            && !viewModel.burstWorkflow.hasExistingBurstGroupIndex
    }

    /// Only Subject Outline has a known speed, so the estimate names it.
    private var burstPreparationTime: String {
        guard let seconds = viewModel.sharpnessModel.outlineSeconds(photoCount: viewModel.catalog.files.count) else {
            return String(localized: "It may take several minutes.")
        }
        return String(localized: "Subject Outline takes \(ScoringTime.text(seconds: seconds)).")
    }

    private var burstFullReindexIsPresented: Binding<Bool> {
        Binding(
            get: { viewModel.burstWorkflow.burstFullReindexRequest != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.burstWorkflow.burstFullReindexRequest = nil
                }
            },
        )
    }

    // MARK: - Loupe mode (3-column split)

    private var loupeSplit: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            RAWCatalogSidebarView(
                sources: Bindable(viewModel.catalog).sources,
                selectedSource: Bindable(viewModel.catalog).selectedSource,
                cullingModel: viewModel.ratings.cullingModel,
            )
        } content: {
            SidebarARWCatalogFileView(
                selectedSource: Bindable(viewModel.catalog).selectedSource,
                scanning: Bindable(viewModel.catalog).scanning,
                creatingThumbnails: Bindable(viewModel.catalog).isCreatingThumbnails,
                nsImage: $nsImage,
                cgImage: $cgImage,
                isSorting: viewModel.catalog.isSorting,
            )
            .navigationTitle((viewModel.catalog.selectedSource?.name ?? "Files") +
                " (\(viewModel.catalog.filteredFiles.count) files)")
            .toolbar { toolbarContent }
            .alert(viewModel.presentation.alertTitle, isPresented: Bindable(viewModel.presentation).showingAlert) {
                switch viewModel.presentation.alertType {
                case .createJPGDiskCache:
                    Button("Create Cache") {
                        viewModel.fileOperations.startScanAndExtractJPGs()
                    }
                    .frame(width: 100)

                case .clearRatedFiles:
                    Button("Clear", role: .destructive) {
                        viewModel.culling.clearCurrentCatalogCullingState()
                    }
                    .frame(width: 100)

                case .none:
                    EmptyView()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(viewModel.presentation.alertMessage(catalogFileCount: viewModel.catalog.files.count))
            }
        } detail: {
            RawCullDetailContainerView(semanticSearchFeature: semanticSearchFeature,
                                       aiSettingsModel: aiSettingsModel,
                                       cgImage: $cgImage,
                                       nsImage: $nsImage,
                                       selectedFileID: Bindable(viewModel.selection).selectedFileID,
                                       abort: abort)
        }
        .toolbar(removing: .sidebarToggle)
        .task {
            columnVisibility = .doubleColumn
        }
        .task {
            let handlers = CreateFileHandlers().createFileHandlers(
                fileHandler: { _ in },
                maxfilesHandler: { _ in },
                estimatedTimeHandler: { _ in },
                memorypressurewarning: viewModel.catalogController.setMemoryPressureWarning,
                onExtractionNeeded: {},
            )
            await SharedMemoryCache.shared.setFileHandlers(handlers)
        }
        .fileImporter(isPresented: Bindable(viewModel.presentation).isShowingPicker, allowedContentTypes: [.folder]) { result in
            handlePickerResult(result)
        }
        .task(id: viewModel.catalog.selectedSource) {
            viewModel.catalogController.startCatalogLoad(for: viewModel.catalog.selectedSource)
        }
        .onChange(of: viewModel.catalog.sortOrder) { _, _ in
            Task(priority: .background) {
                await viewModel.catalogController.handleSortOrderChange()
            }
        }
        .overlay(alignment: .bottom) {
            if viewModel.presentation.memoryPressureWarning, !dismissedMemoryPressureWarning {
                MemoryWarningLabelView(
                    memoryWarningOpacity: $memoryWarningOpacity,
                    onAppearAction: startMemoryWarningFlash,
                    onClose: {
                        dismissedMemoryPressureWarning = true
                    },
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onChange(of: viewModel.presentation.memoryPressureWarning) { _, newValue in
            if newValue {
                startMemoryWarningFlash()
            } else {
                dismissedMemoryPressureWarning = false
            }
        }
    }

    // MARK: - Grid mode

    private var gridSplit: some View {
        GridThumbnailView(
            similarityFeature: similarityFeature,
            semanticSearchFeature: semanticSearchFeature,
            nsImage: $nsImage,
            cgImage: $cgImage,
        )
        .navigationTitle((viewModel.catalog.selectedSource?.name ?? "Files") +
            " (\(viewModel.catalog.filteredFiles.count) files)")
        .toolbar { toolbarContent }
    }

    // MARK: - Similarity grid mode

    private var similarityGridSplit: some View {
        SimilarityGridView(
            similarityFeature: similarityFeature,
            semanticSearchFeature: semanticSearchFeature,
            nsImage: $nsImage,
            cgImage: $cgImage,
        )
        .navigationTitle((viewModel.catalog.selectedSource?.name ?? "Files") +
            " (\(viewModel.catalog.filteredFiles.count) files)")
        .toolbar { toolbarContent }
    }

    // MARK: - Rated grid mode

    private var ratedGridSplit: some View {
        RatedPhotoGridView(
            catalogURL: viewModel.catalog.selectedSource?.url,
            onPhotoSelected: { file in
                viewModel.selection.selectedFileID = file.id
            },
        )
        .navigationTitle("Rated images")
        .toolbar { toolbarContent }
    }

    // MARK: - Comparison grid mode

    @ViewBuilder
    private var comparisonGridSplit: some View {
        if let groupID = viewModel.burstWorkflow.activeBurstComparisonGroupID,
           !viewModel.burstWorkflow.showsDetailedBurstComparison
        {
            BurstCullingWorkspaceView(
                groupID: groupID,
                onCompare: { viewModel.burstWorkflow.showsDetailedBurstComparison = true },
            )
            .navigationTitle((viewModel.catalog.selectedSource?.name ?? "Catalog") + " — Burst")
            .toolbar { toolbarContent }
        } else {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                RAWCatalogSidebarView(
                    sources: Bindable(viewModel.catalog).sources,
                    selectedSource: Bindable(viewModel.catalog).selectedSource,
                    cullingModel: viewModel.ratings.cullingModel,
                )
            } detail: {
                ComparisonGridView(
                    sharpnessModel: viewModel.sharpnessModel,
                    selection: viewModel.selection,
                    showCandidateInspector: $showCandidateInspector,
                )
                .navigationTitle("Compare images")
                .toolbar { toolbarContent }
                .inspector(isPresented: $showCandidateInspector) {
                    CandidateInspectorView(context: candidateInspectorContext)
                }
            }
            .toolbar(removing: .sidebarToggle)
            .task {
                columnVisibility = .detailOnly
            }
            .fileImporter(isPresented: Bindable(viewModel.presentation).isShowingPicker, allowedContentTypes: [.folder]) { result in
                handlePickerResult(result)
            }
            .task(id: viewModel.catalog.selectedSource) {
                viewModel.catalogController.startCatalogLoad(for: viewModel.catalog.selectedSource)
            }
        }
    }

    // MARK: - Review mode

    private var combinedReviewSplit: some View {
        CombinedReviewWorkspaceView(feature: combinedReviewFeature)
            .navigationTitle("Review")
            .toolbar { toolbarContent }
    }

    private var candidateInspectorContext: CandidateInspectorContext? {
        guard let groupID = viewModel.burstWorkflow.activeBurstComparisonGroupID else { return nil }
        return CandidateInspectorContext.make(
            selectedFile: viewModel.selectedFile,
            result: viewModel.burstWorkflow.burstAnalysisResult(for: groupID),
            files: viewModel.catalog.files,
            saliencyInfo: viewModel.sharpnessModel.saliencyInfo,
            // An outline score isn't a percentage; its share of the burst is shown instead.
            sharpnessScores: viewModel.sharpnessModel.currentScoresUseOutline ? [:] : viewModel.sharpnessModel.scores,
            sharpnessBreakdowns: viewModel.sharpnessModel.breakdowns,
            focusPoints: viewModel.catalog.focusPoints,
            rating: viewModel.selectedFile.map { viewModel.ratings.getRating(for: $0) } ?? 0,
        )
    }

    /// True while AI Review, the burst AI assessment or the soft-frame check runs, so the main toolbar is disabled.
    var toolbarIsDisabled: Bool {
        combinedReviewFeature.isRunning || burstBatch?.isRunning == true || softFrameCheck?.isRunning == true
    }

    // MARK: - Actions

    func abort() {
        viewModel.catalogController.abort()
    }

    private func startMemoryWarningFlash() {
        guard !reduceMotion else {
            memoryWarningOpacity = 0.8
            return
        }
        withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
            memoryWarningOpacity = 0.8
        }
    }
}
