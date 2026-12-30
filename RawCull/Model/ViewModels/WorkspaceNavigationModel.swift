import Foundation
import Observation
import OSLog
import RawCullCore

/// Which main view fills the window, and opening and closing the zoom overlay
/// from it. The zoom axis follows the main view mode, so both live here.
@Observable @MainActor
final class WorkspaceNavigationModel {
    @ObservationIgnored private let zoomOverlay: ZoomOverlayModel
    @ObservationIgnored private let catalog: CatalogWorkspace
    @ObservationIgnored private let similarityModel: SimilarityScoringModel
    @ObservationIgnored private let selection: SelectionModel

    /// Main content mode — drives which view fills the main window.
    var mainViewMode: MainViewMode = .loupe {
        didSet {
            if mainViewMode == .loupe || mainViewMode == .grid {
                photosLayout = mainViewMode
            }
            if mainViewMode == .comparisonGrid, oldValue != .comparisonGrid {
                modeBeforeComparison = oldValue
            }
            // Photos picked in the grid belong to the grid. Only AI Review needs them afterwards, as its input.
            if oldValue == .grid, mainViewMode != .grid, mainViewMode != .combinedReview {
                selection.clearMultiSelection()
            }
        }
    }

    /// Loupe or grid, whichever Photos showed last.
    private(set) var photosLayout: MainViewMode = .loupe

    /// The view a comparison was opened from.
    private(set) var modeBeforeComparison: MainViewMode = .loupe

    init(
        zoomOverlay: ZoomOverlayModel,
        catalog: CatalogWorkspace,
        similarityModel: SimilarityScoringModel,
        selection: SelectionModel,
    ) {
        self.zoomOverlay = zoomOverlay
        self.catalog = catalog
        self.similarityModel = similarityModel
        self.selection = selection
    }

    var canShowThumbnailWorkspace: Bool {
        catalog.selectedSource != nil
    }

    var showsBurstGroups: Bool {
        mainViewMode == .similarityGrid && similarityModel.burstGrouping.burstModeActive
    }

    func openZoomOverlay(
        navigationIDs: [FileItem.ID]? = nil,
        initialSource: ImagePreviewSource = .embeddedJPG,
        initialZoomMode: ZoomOverlayInitialZoomMode = .fit,
        showFocusPointsOnOpen: Bool = false,
    ) {
        Logger.process.debugMessageOnly("WorkspaceNavigationModel.openZoomOverlay()")
        zoomOverlay.open(
            axis: mainViewMode == .loupe ? .vertical : .horizontal,
            navigationIDs: navigationIDs,
            initialSource: initialSource,
            initialZoomMode: initialZoomMode,
            showFocusPointsOnOpen: showFocusPointsOnOpen,
        )
    }

    func closeZoomOverlay() {
        Logger.process.debugMessageOnly("WorkspaceNavigationModel.closeZoomOverlay()")
        zoomOverlay.close()
    }

    func selectMainViewMode(_ mode: MainViewMode) {
        Logger.process.debugMessageOnly("WorkspaceNavigationModel.selectMainViewMode()")
        closeZoomOverlay()
        if mode != .similarityGrid {
            similarityModel.burstGrouping.burstModeActive = false
        }
        mainViewMode = mode
    }
}
