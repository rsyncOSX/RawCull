import AppKit
import RawCullCore
import SwiftUI

struct ComparisonGridView: View {
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(SelectionModel.self) private var selection
    @Environment(ZoomOverlayModel.self) private var zoomOverlay
    @Environment(BurstWorkflowController.self) private var burstWorkflow
    @Environment(WorkspaceNavigationModel.self) private var navigation
    @Environment(CullingController.self) private var culling
    @Environment(SharpnessScoringModel.self) private var sharpnessModel
    @Binding var showCandidateInspector: Bool
    private let onClose: () -> Void

    @State private var keyboardScope = ReviewKeyboardScope()
    @State private var session: ComparisonSessionModel
    @State private var keyMonitor = ReviewKeyMonitor()
    @FocusState private var isFocused: Bool

    init(
        sharpnessModel: SharpnessScoringModel,
        selection: SelectionModel,
        showCandidateInspector: Binding<Bool>,
        onClose: @escaping () -> Void,
        imageService: (any ComparisonSessionImageServing)? = nil,
    ) {
        _showCandidateInspector = showCandidateInspector
        self.onClose = onClose
        _session = State(
            initialValue: ComparisonSessionModel(
                imageService: imageService ?? LiveComparisonSessionImageService(sharpnessModel: sharpnessModel),
                selection: selection,
            ),
        )
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.97)
                .ignoresSafeArea()

            if files.count > 1 {
                VStack(alignment: .leading, spacing: 0) {
                    if burstComparisonResult != nil {
                        BurstComparisonEvidenceView(
                            inspectorIsPresented: showCandidateInspector,
                            onBack: burstWorkflow.returnToActiveBurstGroupView,
                        )
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }

                    ComparisonPager(files: files, selectedFileID: selection.selectedFileID, select: session.select) { file in
                        ComparisonPane(session: session, presentation: presentation,
                                       file: file, isSelected: selection.selectedFileID == file.id)
                    }
                }
            } else {
                ContentUnavailableView(
                    "Select Images to Compare",
                    systemImage: "rectangle.split.2x1",
                    description: Text("Select two to four thumbnails in a grid view, then use Compare."),
                )
            }
        }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled(true)
        .background(ReviewKeyboardScopeReader(scope: keyboardScope))
        .onAppear {
            session.activate()
            isFocused = true
            installKeyMonitor()
            selectFirstComparisonFileIfNeeded()
        }
        .onDisappear {
            session.cancel()
            removeKeyMonitor()
        }
        .task(id: loadKey) {
            selectFirstComparisonFileIfNeeded()
            await session.loadImages(files: files)
        }
        .onChange(of: selection.comparisonFileIDs) { _, _ in
            session.resetDisplayScope()
            selectFirstComparisonFileIfNeeded()
        }
        .onChange(of: burstWorkflow.activeBurstComparisonGroupID) { _, _ in
            session.resetDisplayScope()
            showCandidateInspector = false
        }
        .onChange(of: sharpnessModel.effectiveFocusConfig) { _, _ in
            Task { await session.regenerateFocusMasks(files: files) }
        }
    }

    private var presentation: ComparisonSessionPresentation {
        session.presentation(
            filteredFiles: catalog.filteredFiles,
            comparisonFileIDs: selection.comparisonFileIDs,
            activeBurstComparisonGroupID: burstWorkflow.activeBurstComparisonGroupID,
            burstAnalysisResult: burstWorkflow.burstAnalysisResult(for:),
        )
    }

    private var files: [FileItem] {
        presentation.files
    }

    private var burstComparisonResult: BurstAnalysisResult? {
        presentation.burstComparisonResult
    }

    private var loadKey: String {
        presentation.loadKey
    }

    private func selectFirstComparisonFileIfNeeded() {
        session.ensureValidSelection(in: files)
    }

    private func installKeyMonitor() {
        keyMonitor.install { event in
            guard canHandleKeyboardShortcut(event: event) else { return .ignored }

            return ComparisonKeyboardController(
                catalog: catalog, selection: selection,
                burstWorkflow: burstWorkflow, navigation: navigation,
                culling: culling, sharpnessModel: sharpnessModel,
                session: session, onClose: onClose, showCandidateInspector: $showCandidateInspector,
            ).handleKeyEvent(event)
        }
    }

    private func canHandleKeyboardShortcut(event: NSEvent) -> Bool {
        navigation.mainViewMode == .comparisonGrid
            && !zoomOverlay.isVisible
            && event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            && keyboardScope.accepts(event)
    }

    private func removeKeyMonitor() {
        keyMonitor.remove()
    }
}
