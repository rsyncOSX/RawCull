import OSLog
import PhotoEvidenceContracts
import PhotoEvidenceUI
import RawCullCore
import SwiftUI

struct BurstCullingWorkspaceView: View {
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(SelectionModel.self) private var selection
    @Environment(RatingsModel.self) private var ratings
    @Environment(ZoomOverlayModel.self) private var zoomOverlay
    @Environment(BurstWorkflowController.self) private var burstWorkflow
    @Environment(WorkspaceNavigationModel.self) private var navigation
    @Environment(CatalogController.self) private var catalogController
    @Environment(CullingController.self) private var culling
    @Environment(SharpnessScoringModel.self) private var sharpnessModel
    @Environment(RawCullSimilarityFeature.self) private var similarityFeature
    @Environment(ReviewSubjectMasks.self) private var subjectMasks
    @Environment(SoftFrameCheck.self) private var softFrameCheck: SoftFrameCheck?
    let groupID: Int
    /// The next-step bar is disabled for the same reason, and so is the L key.
    let isBlockedByAI: Bool
    let onCompare: () -> Void
    @Environment(AIAssessmentNavigation.self) private var assessmentNavigation: AIAssessmentNavigation?
    @State private var keyboardScope = ReviewKeyboardScope()
    @State private var session = BurstWorkspaceSessionModel()
    @State private var sortBySharpness = false

    private struct PeopleRankingRequest: Equatable, Sendable {
        let groupID: Int
        let urls: [URL]
    }

    @State private var peopleFailure: String?
    @State private var peopleProgress = 0
    @State private var peopleRequest: PeopleRankingRequest?
    @State private var peopleCheckID = UUID()
    @State private var peopleCandidate: [URL]?
    @State private var mostFaceDetail: URL?
    @State private var faceSizesVary = false
    /// Frames People Ranking moved last because their face has closed eyes.
    @State private var closedEyeFrameCount = 0

    private var currentPeopleRequest: PeopleRankingRequest {
        PeopleRankingRequest(groupID: groupID, urls: bestFrameFiles.map(\.url))
    }

    @State private var showsSoftFrameModelHelp = false
    /// Stays on while moving between bursts.
    @State private var highlightedMark: BurstFrameMarkKind?
    @State private var showCloseUps = false
    @AppStorage(BurstMapSettings.showsMapKey) private var showsBurstMap = true
    @State private var showsBurstOverview = false
    /// Below this width the soft-frame check shows symbols only, and People Ranking and the image source move into a "⋯" menu.
    private static let compactToolbarWidth: CGFloat = 1620
    @State private var isToolbarCompact = false
    @State private var closeUpSelection: Set<URL> = []
    @State private var closeUps = CloseUpModel(storage: BurstCloseUpRegionStore())
    @State private var closeUpRenderer = BurstCloseUpRenderer()

    @FocusState private var isFocused: Bool

    private var keyboardController: BurstKeyboardController {
        BurstKeyboardController(
            burstWorkflow: burstWorkflow,
            subjectMasks: subjectMasks,
            session: session,
            selectedFile: selectedFile, hasImage: imageState?.cgImage != nil,
            navigate: navigate(by:), applyRating: applyRating,
            checkSoftFrames: checkSoftFrames, showNextPossiblySoft: showNextPossiblySoft,
            keepTopFrame: keepTopFrame, saveForLater: saveForLater,
        )
    }

    private var imageCoordinator: BurstWorkspaceImageCoordinator {
        BurstWorkspaceImageCoordinator(session: session, sharpnessModel: sharpnessModel)
    }

    private var imageCache: [BurstFrameCacheKey: ComparisonImageState] {
        get { session.imageCache }
        nonmutating set { session.imageCache = newValue }
    }

    private var viewportState: ComparisonViewportInteractionState {
        get { session.viewportState }
        nonmutating set { session.viewportState = newValue }
    }

    private var sourceSelection: ImageSourceSelectionState {
        get { session.sourceSelection }
        nonmutating set { session.sourceSelection = newValue }
    }

    private var showSubjectOutline: Bool {
        get { session.showSubjectOutline }
        nonmutating set { session.showSubjectOutline = newValue }
    }

    private var subjectOutline: CGImage? {
        get { session.subjectOutline }
        nonmutating set { session.subjectOutline = newValue }
    }

    private var subjectOutlineFileID: FileItem.ID? {
        get { session.subjectOutlineFileID }
        nonmutating set { session.subjectOutlineFileID = newValue }
    }

    private var focusConfigurationRevision: Int {
        session.focusConfigurationRevision
    }

    private var subjectOutlineTaskID: ImageReviewSubjectOutlineRequestContext {
        ImageReviewSubjectOutlineRequestContext(
            fileID: selectedFile?.id,
            maskKey: selectedFile.flatMap(subjectMasks.mask)?.maskKey,
            isPresented: showSubjectOutline,
        )
    }

    private struct FocusMaskTaskID: Hashable {
        let imageKey: String
        let hasImage: Bool
        let isPresented: Bool
        let configurationRevision: Int
    }

    /// A new filmstrip for each burst. A scrolled lazy stack that is reused for
    /// a shorter burst can keep its old position and draw no thumbnails.
    private struct FilmstripID: Hashable {
        let groupID: Int
        let sortBySharpness: Bool
    }

    private var focusMaskTaskID: FocusMaskTaskID {
        FocusMaskTaskID(
            imageKey: imageLoadKey,
            hasImage: imageState?.cgImage != nil,
            isPresented: viewportState.showFocusMask,
            configurationRevision: focusConfigurationRevision,
        )
    }

    var body: some View {
        let displayedFiles = files
        let catalogURL = catalog.selectedSource?.url
        let assessment = catalogURL.flatMap { assessmentNavigation?.entry(matching: displayedFiles, catalog: $0) }
        let assessedFrame = selectedFile.flatMap { file in catalogURL.flatMap { assessment?.frame(for: file, in: $0) } }
        let softFrames = softFrames
        let sharpest = sharpnessLeader(in: displayedFiles, softFrames: softFrames)
        let frameMarks = marks(
            for: displayedFiles, assessment: assessment, catalog: catalogURL, sharpestID: sharpest?.id, softFrames: softFrames,
        )
        let compactToolbarWidth = Self.compactToolbarWidth
        let sharpestFrame = sharpest.flatMap { file in catalogURL.flatMap { assessment?.frame(for: file, in: $0) } }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                BurstWorkspaceHeader(
                    catalog: catalog, burstWorkflow: burstWorkflow,
                    similarityFeature: similarityFeature,
                    groupID: groupID, sortBySharpness: $sortBySharpness,
                )
                softFrameButton(softFrames)
                if softFrames.isChecked {
                    BurstMarkHighlightMenu(
                        marks: Array(frameMarks.values), isCompact: isToolbarCompact, selection: $highlightedMark,
                    )
                    .padding(.trailing, 12)
                }
                if isToolbarCompact {
                    if showsPeopleRanking || showCloseUps {
                        toolbarOverflowMenu
                            .padding(.trailing, 12)
                    }
                } else {
                    if showsPeopleRanking {
                        peopleRankingButton
                            .padding(.trailing, 12)
                    }
                    if showCloseUps {
                        BurstCloseUpSourcePicker(
                            selection: Binding(get: { sourceSelection }, set: { sourceSelection = $0 }),
                            urls: closeUpSourceURLs,
                        )
                        .padding(.trailing, 12)
                    }
                }
                Button { showCloseUps.toggle() } label: {
                    Label("Close-ups (\(closeUpFiles.count))", systemImage: "viewfinder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityValue(showCloseUps ? "Shown" : "Hidden")
                .padding(.trailing, 12)
                if groupID != -1 {
                    BurstGroupBrowser(burstWorkflow: burstWorkflow, groupID: groupID)
                        .padding(.trailing, 12)
                }
                HelpButton(topic: .burstReview)
                    .padding(.trailing, 16)
            }
            .background(.ultraThinMaterial)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.width < compactToolbarWidth
            } action: { isCompact in
                isToolbarCompact = isCompact
            }
            Divider()

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    BurstImageStage(
                        selectedFile: selectedFile, imageState: imageState,
                        focusPoints: selectedFile.flatMap(focusPoints(for:)),
                        viewportState: Binding(get: { viewportState }, set: { viewportState = $0 }),
                        useThumbnailSource: thumbnailSourceBinding,
                        rating: selectedFile.map(ratingDisplay(for:)) ?? .unrated,
                        ratingValue: selectedFile.map { ratings.getRating(for: $0) } ?? 0,
                        metadataImage: metadataImage, rank: selectedIndex + 1, frameCount: files.count,
                        sharpness: selectedCandidate?.sharpnessComponent, overallScore: selectedCandidate?.overallScore,
                        assessmentSummary: assessment.flatMap { assessedFrame?.summary(for: $0.request.rubric) },
                        compareWithSharpest: comparisonAction(assessment: assessment, sharpest: sharpestFrame),
                        showSubjectOutline: showSubjectOutline, subjectOutlineFileID: subjectOutlineFileID,
                        subjectOutline: subjectOutline,
                        isSuggested: selectedFile.map { analysis?.recommendedFileID == $0.id } ?? false,
                        subjectLabel: selectedFile.flatMap { sharpnessModel.saliencyInfo[$0.id]?.subjectLabel },
                        canNavigatePrevious: navigationDestination(by: -1) != nil,
                        canNavigateNext: navigationDestination(by: 1) != nil,
                        navigate: navigate(by:), applyRating: applyRating,
                        sourceChanged: { sourceSelection.select(thumbnailSourceBinding.wrappedValue ? .thumbnail : .embeddedJPG) },
                        onTryRAW: sourceSelection.selected == .embeddedJPG
                            ? { sourceSelection.select(.developedRAW) } : nil,
                        softFrame: selectedFile.flatMap { softFrames.evidence(for: $0.id) },
                        showsSoftFrameKeys: softFrameCheck != nil && groupID != -1 && displayedFiles.count > 1,
                    )
                    .overlay(alignment: .bottom) {
                        if showsBurstOverview, showsBurstMap, groupID != -1 {
                            BurstMapOverview(
                                items: burstMapItems, currentID: groupID, mode: .bursts,
                                select: { burstWorkflow.openBurstGroup(groupID: $0.id) },
                                close: { showsBurstOverview = false },
                            )
                        }
                    }
                    if showCloseUps {
                        Divider()
                        BurstCloseUpsView(
                            urls: closeUpFiles.map(\.url),
                            recordedAFPoints: Dictionary(uniqueKeysWithValues: files.compactMap { file in
                                file.afFocusNormalized.map { (file.url, $0) }
                            }), evidence: closeUpEvidence, currentURL: selectedFile?.url,
                            isIndexing: similarityFeature.isIndexing,
                            raw: sourceSelection.selected == .developedRAW,
                            model: closeUps, renderer: closeUpRenderer,
                            activate: { url in
                                guard let file = files.first(where: { $0.url == url }) else { return }
                                selection.selectedFileID = file.id
                                navigation.openZoomOverlay(
                                    navigationIDs: files.map(\.id),
                                    initialSource: sourceSelection.selected,
                                )
                            }, onUseAFPoint: { url in
                                guard let file = files.first(where: { $0.url == url }) else { return }
                                selection.selectedFileID = file.id
                                viewportState.showFocusPoints = true
                            }, onClose: { showCloseUps = false },
                        )
                    }
                }
                Divider()
                BurstFramePicksBar(
                    picks: picks(in: displayedFiles, marks: frameMarks, sharpestID: sharpest?.id),
                    showsTrailing: showsBurstMap && groupID != -1,
                ) {
                    BurstMapBar(
                        items: burstMapItems, currentID: groupID, mode: .bursts,
                        select: { burstWorkflow.openBurstGroup(groupID: $0.id) },
                        showsOverview: $showsBurstOverview,
                    )
                }
                BurstWorkspaceFilmstrip(
                    selection: selection, files: files, analysis: analysis,
                    canNavigatePrevious: navigationDestination(by: -1) != nil,
                    canNavigateNext: navigationDestination(by: 1) != nil,
                    navigate: navigate,
                    closeUpSelection: Set(closeUpFiles.map(\.url)),
                    mostFaceDetail: mostFaceDetail,
                    marks: frameMarks,
                    faceSizesVary: faceSizesVary,
                    highlightedMark: highlightedMark,
                    selectCloseUp: { url, modifiers in
                        closeUpSelection = BurstCloseUpSelection.select(
                            url, in: files.map(\.url), current: selectedFile?.url,
                            selection: Set(closeUpFiles.map(\.url)), modifiers: modifiers,
                        )
                    },
                )
                .id(FilmstripID(groupID: groupID, sortBySharpness: sortBySharpness))
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled(true)
        .background(ReviewKeyboardScopeReader(scope: keyboardScope))
        .onAppear {
            isFocused = true
            selectFirstFileIfNeeded()
            installOverlayKeyMonitor()
        }
        .onDisappear {
            session.cancel()
            // The check belongs to the burst on screen. Measured frames are kept for next time.
            softFrameCheck?.cancelCheckOfBurstOnScreen()
        }
        .onKeyPress(.leftArrow) {
            guard !ReviewKeyboardScope.controlOwnsKeys(NSApp.keyWindow?.firstResponder) else { return .ignored }
            navigate(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard !ReviewKeyboardScope.controlOwnsKeys(NSApp.keyWindow?.firstResponder) else { return .ignored }
            navigate(by: 1)
            return .handled
        }
        .onKeyPress(.escape) {
            guard !ReviewKeyboardScope.controlOwnsKeys(NSApp.keyWindow?.firstResponder) else { return .ignored }
            burstWorkflow.returnToActiveBurstGroupView()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "+-jJfFsSaAxXpPnN012345tTcCvVbBlL")) { press in
            guard !ReviewKeyboardScope.controlOwnsKeys(NSApp.keyWindow?.firstResponder) else { return .ignored }
            // A held B or L must not go on to decide the following bursts.
            if press.phase == .repeat, ["b", "l"].contains(press.characters.lowercased()) {
                return .handled
            }
            return keyboardController.handle(press.characters)
        }
        .task(id: subjectOutlineTaskID) {
            await loadSubjectOutline()
        }
        .task(id: SoftFrameRestoreID(files: bestFrameFiles.map(\.url), model: softFrameCheck?.modelIdentity)) {
            guard groupID != -1 else { return }
            await softFrameCheck?.restore(bestFrameFiles)
        }
        .alert("Soft-frame check stopped", isPresented: Binding(
            get: {
                // A run over many bursts reports on its card in Burst Groups.
                softFrameCheck?.failureMessage != nil && softFrameCheck?.batch == nil
                    && softFrameCheck?.covers(bestFrameFiles) == true
            },
            set: {
                if !$0 {
                    softFrameCheck?.dismissStatus()
                }
            },
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: softFrameCheck?.failureMessage ?? "")
        }
        .task(id: sortBySharpness && groupID != -1 ? groupID : nil) {
            guard sortBySharpness, groupID != -1 else { return }
            selection.selectedFileID = files.first?.id
        }
        .task(id: imageLoadKey) {
            await imageCoordinator.loadWindow(files: files, selectedFile: selectedFile, selectedIndex: selectedIndex)
        }
        .task(id: focusMaskTaskID) {
            guard viewportState.showFocusMask, let selectedFile else { return }
            await imageCoordinator.analyzeFocusIfNeeded(for: selectedFile, source: sourceSelection.selected)
        }
        .task(id: peopleCheckID) {
            guard let request = peopleRequest, peopleProgress > 0 else { return }
            do {
                let candidate = try await PeopleRankingPreview.analyzeAndRank(request.urls) { frame in
                    guard !Task.isCancelled, request == currentPeopleRequest else { return }
                    peopleProgress = frame
                }
                guard !Task.isCancelled, request == currentPeopleRequest else { return }
                peopleCandidate = candidate.order
                mostFaceDetail = candidate.mostFaceDetail
                closedEyeFrameCount = candidate.closedEyeFrames.count
            } catch {
                guard !Task.isCancelled, request == currentPeopleRequest else { return }
                peopleRequest = nil
                if case .faceSizesDiffer? = error as? PeopleRankingPreview.Failure {
                    faceSizesVary = true
                }
                peopleFailure = error.localizedDescription
            }
            peopleProgress = 0
        }
        .alert("People ranking unavailable", isPresented: Binding(
            get: { peopleFailure != nil },
            set: {
                if !$0 {
                    peopleFailure = nil
                }
            },
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(peopleFailure ?? "")
        }
        .onChange(of: currentPeopleRequest) {
            peopleCheckID = UUID()
            peopleRequest = nil
            peopleCandidate = nil
            mostFaceDetail = nil
            faceSizesVary = false
            closedEyeFrameCount = 0
            peopleProgress = 0
            peopleFailure = nil
        }
        .onChange(of: sharpnessModel.effectiveFocusConfig) { _, _ in
            session.invalidateFocusAnalysis()
        }
        .onChange(of: sortBySharpness) { _, _ in
            selection.selectedFileID = files.first?.id
        }
        .onChange(of: viewportState.showFocusPoints, initial: true) { _, enabled in
            if closeUps.usesAFPoint != enabled {
                closeUps.usesAFPoint = enabled
            }
        }
        .onChange(of: closeUps.usesAFPoint) { _, enabled in
            if viewportState.showFocusPoints != enabled {
                viewportState.showFocusPoints = enabled
            }
        }
        .onChange(of: groupID) { _, _ in
            installOverlayKeyMonitor()
            softFrameCheck?.cancelCheckOfBurstOnScreen()
            session.resetForGroupChange()
            closeUpSelection = []
            let newCloseUps = CloseUpModel(storage: BurstCloseUpRegionStore())
            newCloseUps.usesAFPoint = viewportState.showFocusPoints
            closeUps = newCloseUps
            selectFirstFileIfNeeded()
        }
    }

    // MARK: - Burst decisions

    /// The B key, with the same effect as in the burst list and the comparison view.
    private func keepTopFrame() {
        guard groupID != -1,
              analysis?.canApplyOneClickCulling(hasSharpnessScores: !sharpnessModel.scores.isEmpty) == true
        else { return }
        burstWorkflow.keepBestInGroup(from: bestFrameFiles)
    }

    private func saveForLater() {
        guard !isBlockedByAI else { return }
        burstWorkflow.saveActiveBurstForLater()
    }

    // MARK: - Soft-frame check

    private struct SoftFrameRestoreID: Equatable {
        let files: [URL]
        let model: String?
    }

    private var softFrames: BurstSoftFrames {
        groupID == -1 ? BurstSoftFrames()
            : BurstSoftFrames(burst: bestFrameFiles, check: softFrameCheck)
    }

    private func softFrameButtonState(_ softFrames: BurstSoftFrames) -> SoftFrameButtonState? {
        guard groupID != -1, let softFrameCheck else { return nil }
        return SoftFrameButtonState(
            burst: bestFrameFiles, softFrames: softFrames, check: softFrameCheck, isCatalogBusy: isCatalogBusy,
        )
    }

    private var isCatalogBusy: Bool {
        burstWorkflow.isDeepAIReviewBlockedByOtherWork || burstWorkflow.isPreparingBurstCatalog
            || sharpnessModel.isCalibratingSharpnessScoring
    }

    @ViewBuilder
    private func softFrameButton(_ softFrames: BurstSoftFrames) -> some View {
        if let state = softFrameButtonState(softFrames) {
            SoftFrameCheckButton(
                state: state, isCompact: isToolbarCompact, showsModelHelp: $showsSoftFrameModelHelp,
                check: checkSoftFrames, cancel: { softFrameCheck?.cancel() }, showNext: showNextPossiblySoft,
            )
            .padding(.trailing, 12)
        }
    }

    /// The button and the C key. Does nothing while a check runs or when the burst is checked.
    private func checkSoftFrames() {
        guard let softFrameCheck else { return }
        switch softFrameButtonState(softFrames) {
        case .modelMissing:
            showsSoftFrameModelHelp = true

        case .ready:
            let workflow = burstWorkflow
            let catalog = catalog
            let generation = workflow.burstAnalysisGeneration
            let catalogURL = catalog.selectedSource?.url.standardizedFileURL
            softFrameCheck.start([bestFrameFiles], isBusy: isCatalogBusy) {
                workflow.burstAnalysisGeneration == generation
                    && catalog.selectedSource?.url.standardizedFileURL == catalogURL
            }

        default:
            break
        }
    }

    private func showNextPossiblySoft() {
        let files = files
        guard let next = softFrames.nextPossiblySoft(after: selectedFile?.id, in: files),
              let index = files.firstIndex(where: { $0.id == next.id }) else { return }
        navigate(by: index - selectedIndex)
    }

    private func sharpnessLeader(in files: [FileItem], softFrames: BurstSoftFrames) -> FileItem? {
        let scores = softFrames.sharpnessScores(standard: sharpnessModel.scores)
        guard groupID != -1, let id = BurstFrameMarks.sharpestID(in: files, scores: scores) else { return nil }
        return files.first { $0.id == id }
    }

    private func marks(
        for files: [FileItem], assessment: AIAssessmentEntry?, catalog: URL?, sharpestID: FileItem.ID?,
        softFrames: BurstSoftFrames,
    ) -> [FileItem.ID: BurstFrameMarks] {
        let topID = assessment?.aiTopFrameID
        return Dictionary(uniqueKeysWithValues: files.map { file in
            let frame = catalog.flatMap { assessment?.frame(for: file, in: $0) }
            return (file.id, BurstFrameMarks(
                isSharpest: file.id == sharpestID,
                aiScore: frame?.aiScore,
                isAITop: frame != nil && frame?.id == topID,
                isPossiblySoft: softFrames.isPossiblySoft(file.id),
                hasNoSubject: softFrames.hasNoSubject(file.id),
                isFocusOffSubject: softFrames.isFocusOffSubject(file.id),
            ))
        })
    }

    private func picks(
        in files: [FileItem], marks: [FileItem.ID: BurstFrameMarks], sharpestID: FileItem.ID?,
    ) -> [BurstFramePick] {
        let candidates: [(BurstFramePick.Kind, FileItem.ID?)] = [
            (.aiTop, files.first { marks[$0.id]?.isAITop == true }?.id),
            (.suggested, analysis?.recommendedFileID),
            (.sharpest, sharpestID)
        ]
        return candidates.compactMap { kind, id in
            guard let file = files.first(where: { $0.id == id }) else { return nil }
            return BurstFramePick(kind: kind, fileName: file.name) { selection.selectedFileID = file.id }
        }
    }

    private func comparisonAction(
        assessment: AIAssessmentEntry?, sharpest: AIAssessmentEntry.Frame?,
    ) -> (() -> Void)? {
        guard let assessmentNavigation, let assessment, let sharpest,
              let recommended = assessment.recommendation, recommended != sharpest.id,
              assessment.frames.contains(where: { $0.id == recommended && $0.outcome?.findings != nil })
        else { return nil }
        return {
            assessmentNavigation.compareSharpness(in: assessment, recommended: recommended, sharpest: sharpest.id)
        }
    }

    private var showsPeopleRanking: Bool {
        groupID != -1 && !sortBySharpness
    }

    private var peopleRankingTitle: String {
        if peopleProgress > 0 {
            String(localized: "Checking faces \(peopleProgress) of \(peopleRequest?.urls.count ?? 0)…")
        } else if peopleCandidate != nil {
            String(localized: "Restore Ranked Order")
        } else {
            String(localized: "Apply People Ranking")
        }
    }

    private var peopleRankingHelp: String {
        if peopleCandidate == nil {
            return String(localized: "Use for bursts with the same person in every frame. Frames with closed eyes move last.")
        }
        if closedEyeFrameCount > 0 {
            return String(localized: "Return to the original ranked order. People Ranking moved \(closedEyeFrameCount) frames with closed eyes last.")
        }
        return String(localized: "Return to the original ranked order.")
    }

    private var canTogglePeopleRanking: Bool {
        peopleProgress == 0 && currentPeopleRequest.urls.count >= 2
    }

    private func togglePeopleRanking() {
        if peopleCandidate != nil {
            peopleCandidate = nil
            peopleRequest = nil
        } else {
            mostFaceDetail = nil
            faceSizesVary = false
            closedEyeFrameCount = 0
            peopleRequest = currentPeopleRequest
            peopleProgress = 1
            peopleCheckID = UUID()
        }
    }

    private var peopleRankingButton: some View {
        Button(action: togglePeopleRanking) {
            Text(verbatim: peopleRankingTitle)
        }
        .disabled(!canTogglePeopleRanking)
        .help(peopleRankingHelp)
        .controlSize(.small)
        .fixedSize()
    }

    /// People Ranking and the image source, folded into one menu when the window is narrow.
    private var toolbarOverflowMenu: some View {
        Menu {
            if showsPeopleRanking {
                Button(action: togglePeopleRanking) {
                    Text(verbatim: peopleRankingTitle)
                }
                .disabled(!canTogglePeopleRanking)
            }
            if showCloseUps {
                Picker("Image source", selection: Binding(
                    get: { sourceSelection.selected == .developedRAW ? ImagePreviewSource.developedRAW : .embeddedJPG },
                    set: { sourceSelection.select($0) },
                )) {
                    Text("JPG").tag(ImagePreviewSource.embeddedJPG)
                    Text("RAW").tag(ImagePreviewSource.developedRAW)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .help("People Ranking and image source")
    }

    private var files: [FileItem] {
        let baseline = bestFrameFiles
        if groupID != -1, sortBySharpness {
            return SharpnessScoringModel.sortedBySharpness(
                baseline, scores: softFrames.sharpnessScores(standard: sharpnessModel.scores), burstGroupLookup: [:],
            )
        }
        if peopleRequest == PeopleRankingRequest(groupID: groupID, urls: baseline.map(\.url)),
           let peopleCandidate {
            let byURL = Dictionary(uniqueKeysWithValues: baseline.map { ($0.url, $0) })
            return peopleCandidate.compactMap { byURL[$0] }
        }
        return baseline
    }

    private var bestFrameFiles: [FileItem] {
        if groupID == -1 {
            return burstWorkflow.singleImageReviewFiles
        }
        guard let group = similarityFeature.burstGroups.first(where: { $0.id == groupID }) else { return [] }
        let filesByID = Dictionary(
            uniqueKeysWithValues: catalogController.activeCatalogFiles.map { ($0.id, $0) },
        )
        let rankedIDs = analysis?.candidates.map(\.fileID) ?? group.fileIDs
        return rankedIDs.compactMap { filesByID[$0] }
    }

    private var closeUpFiles: [FileItem] {
        let chosen = files.filter { closeUpSelection.contains($0.url) }
        return chosen.isEmpty ? selectedFile.map { [$0] } ?? [] : chosen
    }

    private var closeUpSourceURLs: [URL] {
        var urls = closeUpFiles.map(\.url)
        if let current = selectedFile?.url, !urls.contains(current) {
            urls.append(current)
        }
        if let reference = closeUps.reference?.id, !urls.contains(reference) {
            urls.append(reference)
        }
        return urls
    }

    /// Measurements behind the burst recommendation for every Close-up card,
    /// reference included. Values that do not compare across the cards shown
    /// are withheld with a reason.
    private var closeUpEvidence: [URL: CloseUpFrameEvidence] {
        guard groupID != -1 else { return [:] }
        var urls = closeUpFiles.map(\.url)
        let referenceURL = closeUps.reference?.id
        if let referenceURL, !urls.contains(referenceURL) {
            urls.append(referenceURL)
        }
        let results = burstWorkflow.burstAnalysisResults
        let frames = urls.compactMap { url -> BurstCloseUpEvidenceInput? in
            guard let file = files.first(where: { $0.url == url })
                ?? catalogController.activeCatalogFiles.first(where: { $0.url == url })
            else { return nil }
            let result = results[groupID].flatMap { $0.fileIDs.contains(file.id) ? $0 : nil }
                ?? results.values.first { $0.fileIDs.contains(file.id) }
            let usesOutline = result.map { burstWorkflow.isRankedByOutline(groupID: $0.groupID) } ?? false
            let outlineScore = result.flatMap { burstWorkflow.outlineBurstRelative(for: file.id, groupID: $0.groupID) }
            return BurstCloseUpEvidenceInput(
                url: url, fileID: file.id, result: result,
                hasScore: (usesOutline ? outlineScore : sharpnessModel.scores[file.id]) != nil,
                hasAFPoint: file.afFocusNormalized != nil,
                usesOutline: usesOutline,
            )
        }
        let context = BurstCloseUpEvidenceContext(
            groupID: groupID,
            names: Dictionary(files.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
            storedSignature: sharpnessModel.scoresSignature,
            currentSignature: sharpnessModel.scoringSignature,
            progress: burstWorkflow.burstAnalysisProgress,
            isScoring: sharpnessModel.isScoring,
            shownAsRAW: sourceSelection.selected == .developedRAW,
        )
        return BurstCloseUpEvidencePresenter.cards(for: frames, referenceURL: referenceURL, context: context)
    }

    private var analysis: BurstAnalysisResult? {
        burstWorkflow.burstAnalysisResult(for: groupID)
    }

    private var selectedCandidate: BurstCandidateScore? {
        guard let selectedFile else { return nil }
        return analysis?.candidates.first { $0.fileID == selectedFile.id }
    }

    private var selectedFile: FileItem? {
        guard let selectedID = selection.selectedFileID else { return files.first }
        return files.first { $0.id == selectedID } ?? files.first
    }

    private var imageState: ComparisonImageState? {
        guard let selectedFile else { return nil }
        return imageCache[BurstFrameCacheKey(fileID: selectedFile.id, source: sourceSelection.selected)]
    }

    private var metadataImage: NSImage? {
        if let nsImage = imageState?.nsImage {
            return nsImage
        }
        guard let cgImage = imageState?.cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: .zero)
    }

    private var selectedIndex: Int {
        guard let selectedFile else { return 0 }
        return files.firstIndex { $0.id == selectedFile.id } ?? 0
    }

    private var burstMapItems: [BurstMapItem] {
        BurstMapModel.items(
            burstWorkflow: burstWorkflow, burstGroups: similarityFeature.burstGroups,
            catalogFiles: catalog, catalog: catalog.selectedSource?.url,
            assessments: assessmentNavigation?.entries ?? [],
        )
    }

    private func selectFirstFileIfNeeded() {
        guard !files.isEmpty else { return }
        if let selectedID = selection.selectedFileID, files.contains(where: { $0.id == selectedID }) {
            return
        }
        selection.selectedFileID = files[0].id
    }

    private func navigationDestination(by delta: Int) -> FileItem? {
        let destination = selectedIndex + delta
        guard files.indices.contains(destination) else { return nil }
        return files[destination]
    }

    private func navigate(by delta: Int) {
        let followsActiveFrame = closeUpFiles.count <= 1
        if session.navigate(
            by: delta,
            from: selectedIndex,
            in: files,
            using: selection,
        ), followsActiveFrame {
            closeUpSelection = []
        }
    }

    private func applyRating(_ rating: Int) {
        guard let selectedFile else { return }
        session.applyRating(rating, to: selectedFile, in: files, using: culling)
    }

    private var imageLoadKey: String {
        "\(selectedFile?.id.description ?? "none")|\(sourceTitle)"
    }

    private var sourceTitle: String {
        switch sourceSelection.selected {
        case .thumbnail: "thumbnail"
        case .embeddedJPG: "jpg"
        case .developedRAW: "raw"
        }
    }

    private var thumbnailSourceBinding: Binding<Bool> {
        Binding(
            get: { sourceSelection.selected == .thumbnail },
            set: { sourceSelection.select($0 ? .thumbnail : .embeddedJPG) },
        )
    }

    private func ratingDisplay(for file: FileItem) -> RatingDisplay {
        session.ratingDisplay(for: file, using: ratings)
    }

    private func focusPoints(for file: FileItem) -> [FocusPoint]? {
        guard let points = catalog.focusPoints?.first(where: { $0.sourceFile == file.name }) else { return nil }
        return points.focusPoints
    }

    private func installOverlayKeyMonitor() {
        session.keyMonitor.install { event in
            guard !zoomOverlay.isVisible,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  keyboardScope.accepts(event),
                  let characters = event.characters
            else { return .ignored }
            if characters.lowercased() == "r" {
                burstWorkflow.returnToActiveBurstGroupView()
                return .handled
            }
            guard ["s", "S", "f", "F"].contains(characters) else { return .ignored }
            return keyboardController.handle(characters)
        }
    }

    private func loadSubjectOutline() async {
        subjectOutline = nil
        subjectOutlineFileID = nil
        guard showSubjectOutline,
              let file = selectedFile,
              let mask = subjectMasks.mask(for: file)
        else { return }
        let outline = await ImageReviewSubjectOutlineLoader.load(
            file: file, mask: mask, masks: subjectMasks,
        )
        guard !Task.isCancelled else { return }
        subjectOutline = outline
        subjectOutlineFileID = file.id
    }
}
