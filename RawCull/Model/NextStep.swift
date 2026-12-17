import Foundation
import RawCullCore

/// What the next-step bar needs to know about the open catalog.
struct NextStepState: Equatable {
    /// The burst shown in the burst workspace.
    struct ActiveBurst: Equatable {
        var number: Int
        var isDeferred = false
        /// Reviewed, or its winner is already chosen.
        var isClosed = false
    }

    var hasCatalog = true
    var isLoading = false
    var photoCount = 0
    /// Estimated time for Subject Outline, when finding bursts will use it.
    var outlineSeconds: Double?
    /// Burst groups from an earlier session can be loaded instead of computed.
    var wasAnalyzedBefore = false
    var hasBurstResults = false
    var isPreparing = false
    var canCancelPreparation = false
    var openBursts = 0
    var deferredBursts = 0
    var completedBursts = 0
    var singleImages = 0
    var singleImagesAreReviewed = false
    var isReviewingSingleImages = false
    var activeBurst: ActiveBurst?
    var keeperCount = 0
    var keepersAreCopied = false
    /// The copy was made with bursts left, so it doesn't finish the catalog.
    var copiedBeforeReviewEnded = false
    var skipsDeferred = false
    var skipsSingleImages = false
}

enum NextStepStage: Int, CaseIterable {
    case prepare, review, finish
}

/// The one thing to do next in a cull, from adding a catalog to copying the keepers.
enum NextStep: Equatable {
    case addCatalog
    case loading
    case chooseAnotherFolder
    case findBursts(photos: Int, savedGroups: Bool, keepers: Int, outlineSeconds: Double? = nil)
    case preparing(canCancel: Bool)
    case reviewBursts(open: Int, completed: Int, deferred: Int)
    case decideBurst(number: Int, othersOpen: Int, isDeferred: Bool)
    case nextBurst(open: Int)
    case decideDeferred(count: Int)
    case reviewSingleImages(count: Int)
    case finishSingleImages(count: Int)
    case chooseKeepers
    case copyKeepers(count: Int)
    case finished(count: Int)

    nonisolated static func next(for state: NextStepState) -> NextStep {
        guard state.hasCatalog else { return .addCatalog }
        if state.isLoading { return .loading }
        guard state.photoCount > 0 else { return .chooseAnotherFolder }
        if state.isPreparing { return .preparing(canCancel: state.canCancelPreparation) }

        guard state.hasBurstResults else {
            return state.keepersAreCopied && !state.copiedBeforeReviewEnded
                ? .finished(count: state.keeperCount)
                : .findBursts(
                    photos: state.photoCount, savedGroups: state.wasAnalyzedBefore, keepers: state.keeperCount,
                    outlineSeconds: state.outlineSeconds,
                )
        }

        if let burst = state.activeBurst {
            if !burst.isClosed {
                let othersOpen = burst.isDeferred ? state.openBursts : max(state.openBursts - 1, 0)
                return .decideBurst(number: burst.number, othersOpen: othersOpen, isDeferred: burst.isDeferred)
            }
            if state.openBursts > 0 { return .nextBurst(open: state.openBursts) }
        } else if state.isReviewingSingleImages, !state.singleImagesAreReviewed {
            return .finishSingleImages(count: state.singleImages)
        }

        if state.openBursts > 0 {
            return .reviewBursts(
                open: state.openBursts, completed: state.completedBursts, deferred: state.deferredBursts,
            )
        }
        if state.deferredBursts > 0, !state.skipsDeferred {
            return .decideDeferred(count: state.deferredBursts)
        }
        if state.singleImages > 0, !state.singleImagesAreReviewed, !state.skipsSingleImages {
            return .reviewSingleImages(count: state.singleImages)
        }
        guard state.keeperCount > 0 else { return .chooseKeepers }
        return state.keepersAreCopied
            ? .finished(count: state.keeperCount)
            : .copyKeepers(count: state.keeperCount)
    }

    var stage: NextStepStage {
        switch self {
        case .addCatalog, .loading, .chooseAnotherFolder, .findBursts, .preparing:
            .prepare

        case .reviewBursts, .decideBurst, .nextBurst, .decideDeferred, .reviewSingleImages, .finishSingleImages, .chooseKeepers:
            .review

        case .copyKeepers, .finished:
            .finish
        }
    }
}

/// An action offered by the next-step bar.
enum NextStepAction: Equatable {
    case addCatalog
    case findBursts
    case cancelPreparation
    case openNextBurst
    case markBurstReviewed
    case saveBurstForLater
    case openDeferredBurst
    case skipDeferred
    case openSingleImages
    case markSingleImagesReviewed
    case skipSingleImages
    case showAllPhotos
    case copyKeepers
    case exportRatings
    case showCopiedFiles
}

/// The wording and buttons for a step.
struct NextStepPresentation: Equatable {
    struct Button: Equatable {
        let title: String
        let action: NextStepAction
    }

    let title: String
    let detail: String
    var primary: Button?
    var secondary: Button?

    init(step: NextStep) {
        switch step {
        case .addCatalog:
            title = "Add a folder of RAW photos"
            detail = "Your originals stay where they are."
            primary = Button(title: "Add Catalog…", action: .addCatalog)

        case .loading:
            title = "Loading photos"
            detail = "Thumbnails appear as they are ready."

        case .chooseAnotherFolder:
            title = "This folder has no RAW photos"
            detail = "Choose a folder with Sony or Nikon RAW files."
            primary = Button(title: "Add Catalog…", action: .addCatalog)

        case let .findBursts(photos, savedGroups, keepers, outlineSeconds):
            if savedGroups {
                title = "Pick up where you left off"
                detail = "Load the burst groups saved for this catalog."
                primary = Button(title: "Load Burst Groups", action: .findBursts)
            } else {
                title = "Find burst groups in \(Self.count(photos, "photo"))"
                detail = outlineSeconds.map {
                    "Groups similar frames. Subject Outline takes \(ScoringTime.text(seconds: $0))."
                } ?? "Similar frames are grouped so you can compare them."
                primary = Button(title: "Find Burst Groups", action: .findBursts)
            }
            if keepers > 0 {
                secondary = Button(title: "Copy \(Self.count(keepers, "Keeper"))…", action: .copyKeepers)
            }

        case let .preparing(canCancel):
            title = "Preparing your photos"
            detail = "You can keep browsing while this runs."
            if canCancel {
                secondary = Button(title: "Cancel", action: .cancelPreparation)
            }

        case let .reviewBursts(open, completed, deferred):
            title = "\(Self.count(open, "burst")) left to review"
            let saved = deferred > 0 ? ", \(deferred) saved for later" : ""
            detail = "\(completed) of \(open + completed + deferred) done\(saved)."
            primary = Button(title: "Review Next Burst", action: .openNextBurst)

        case let .decideBurst(number, othersOpen, isDeferred):
            title = "Burst \(number): pick the frames to keep"
            let others = othersOpen > 0 ? "\(Self.count(othersOpen, "other burst")) left to review." : "This is the last one."
            detail = isDeferred ? "You saved this one for later." : others
            primary = Button(title: "Mark Reviewed", action: .markBurstReviewed)
            if !isDeferred {
                secondary = Button(title: "Save for Later", action: .saveBurstForLater)
            }

        case let .nextBurst(open):
            title = "This burst is done"
            detail = "\(Self.count(open, "burst")) left to review."
            primary = Button(title: "Next Burst", action: .openNextBurst)

        case let .decideDeferred(count):
            title = "Decide \(Self.count(count, "burst")) you saved for later"
            detail = "All other bursts are reviewed."
            primary = Button(title: "Open Saved Burst", action: .openDeferredBurst)
            secondary = Button(title: count == 1 ? "Leave It" : "Leave Them", action: .skipDeferred)

        case let .reviewSingleImages(count):
            title = "Go through \(Self.count(count, "single image"))"
            detail = "Photos that aren’t part of any burst."
            primary = Button(title: "Review Single Images", action: .openSingleImages)
            secondary = Button(title: "Skip", action: .skipSingleImages)

        case let .finishSingleImages(count):
            title = "Rate the single images you want to keep"
            detail = "\(Self.count(count, "photo")) outside the bursts."
            primary = Button(title: "Mark All Reviewed", action: .markSingleImagesReviewed)

        case .chooseKeepers:
            title = "No keepers yet"
            detail = "Press P to keep a photo, or rate it 2 stars or more."
            primary = Button(title: "Show All Photos", action: .showAllPhotos)

        case let .copyKeepers(count):
            title = "Copy \(Self.count(count, "keeper"))"
            detail = "Choose where the RAW files go."
            primary = Button(title: "Copy Keepers…", action: .copyKeepers)
            secondary = Button(title: "Export Ratings to XMP…", action: .exportRatings)

        case let .finished(count):
            title = "\(Self.count(count, "keeper")) copied"
            detail = "This catalog is finished."
            primary = Button(title: "Add Another Catalog…", action: .addCatalog)
            secondary = Button(title: "Show in Finder", action: .showCopiedFiles)
        }
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
