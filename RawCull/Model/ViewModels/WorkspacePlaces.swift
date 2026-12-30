import Foundation

/// The four places the main toolbar and the View menu switch between.
enum WorkspacePlace: CaseIterable, Identifiable {
    case photos, bursts, rated, aiReview

    var id: Self {
        self
    }

    var title: LocalizedStringResource {
        switch self {
        case .photos: "Photos"
        case .bursts: "Bursts"
        case .rated: "Rated"
        case .aiReview: "AI Review"
        }
    }
}

/// Menu commands for work that otherwise starts from a button in one of the places.
enum WorkspaceCommand {
    case scoreSharpness, findBursts
}

extension RawCullViewModel {
    func canRun(_ command: WorkspaceCommand) -> Bool {
        guard canShow(.bursts), !burstWorkflow.isPreparingForReview else { return false }
        return switch command {
        case .scoreSharpness: catalogController.sharpnessScoringTargetCount > 0

        // Groups already on screen are shown with Bursts instead.
        case .findBursts: !burstWorkflow.hasCompletedBurstAnalysis
        }
    }

    var availableCommands: Set<WorkspaceCommand> {
        Set([WorkspaceCommand.scoreSharpness, .findBursts].filter(canRun))
    }

    /// Goes to where the work shows its progress, then starts it.
    func run(_ command: WorkspaceCommand) {
        guard canRun(command) else { return }
        switch command {
        case .scoreSharpness:
            showPhotos(as: .grid)
            Task { await catalogController.calibrateAndScoreCurrentCatalog() }

        case .findBursts:
            show(.bursts)
            Task { await burstWorkflow.restoreOrRequestBurstAnalysis() }
        }
    }

    /// A comparison of photos picked by hand belongs to Photos, an open burst to Bursts.
    var currentPlace: WorkspacePlace {
        switch navigation.mainViewMode {
        case .loupe, .grid: .photos
        case .similarityGrid: .bursts
        case .comparisonGrid: burstWorkflow.activeBurstComparisonGroupID == nil ? .photos : .bursts
        case .ratedGrid: .rated
        case .combinedReview: .aiReview
        }
    }

    func canShow(_ place: WorkspacePlace) -> Bool {
        // Photos always works: without a catalog it is where one is added.
        if place == .photos { return true }
        guard let url = catalog.selectedSource?.url, !catalog.isCreatingThumbnails else { return false }
        return switch place {
        case .photos: true
        case .bursts: !catalog.filteredFiles.isEmpty
        case .rated: ratings.cullingModel.savedFiles.first { $0.catalog == url }?.filerecords?.isEmpty == false

        case .aiReview:
            !catalogController.aiAnalysisFiles(for: .gridSelection).isEmpty
                || !catalogController.aiAnalysisFiles(for: .taggedImages).isEmpty
        }
    }

    var availablePlaces: Set<WorkspacePlace> {
        Set(WorkspacePlace.allCases.filter(canShow))
    }

    func show(_ place: WorkspacePlace) {
        guard canShow(place) else { return }
        switch place {
        case .photos:
            showPhotos(as: navigation.photosLayout)

        case .bursts:
            if burstWorkflow.activeBurstComparisonGroupID != nil {
                burstWorkflow.returnToActiveBurstGroupView()
            } else if navigation.mainViewMode != .similarityGrid {
                ratings.ratingFilter = .all
                burstWorkflow.burstReviewQueueFilter = .all
                navigation.selectMainViewMode(.similarityGrid)
                Task(priority: .background) { await catalogController.handleSortOrderChange() }
            }

        case .rated, .aiReview:
            burstWorkflow.activeBurstComparisonGroupID = nil
            navigation.selectMainViewMode(place == .rated ? .ratedGrid : .combinedReview)
        }
    }

    /// Goes back to the place a comparison of photos picked by hand was opened from.
    func closeComparison() {
        let place: WorkspacePlace = switch navigation.modeBeforeComparison {
        case .similarityGrid: .bursts
        case .ratedGrid: .rated
        case .loupe, .grid, .comparisonGrid, .combinedReview: .photos
        }
        // Rated is gone when the comparison removed the last rating.
        show(canShow(place) ? place : .photos)
    }

    /// The grid needs photos to show, and starts without a rating filter.
    func showPhotos(as layout: MainViewMode) {
        let usesGrid = layout == .grid && canShow(.bursts)
        let mode: MainViewMode = usesGrid ? .grid : .loupe
        guard navigation.mainViewMode != mode else { return }
        burstWorkflow.activeBurstComparisonGroupID = nil
        if usesGrid {
            ratings.ratingFilter = .all
            Task(priority: .background) { await catalogController.handleSortOrderChange() }
        }
        navigation.selectMainViewMode(mode)
    }
}
