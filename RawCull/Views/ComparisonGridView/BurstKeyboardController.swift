import OSLog
import SwiftUI

@MainActor
struct BurstKeyboardController {
    let burstWorkflow: BurstWorkflowController
    let subjectMasks: ReviewSubjectMasks
    let session: BurstWorkspaceSessionModel
    let selectedFile: FileItem?
    let hasImage: Bool
    let navigate: (Int) -> Void
    let applyRating: (Int) -> Void
    let checkSoftFrames: () -> Void
    let showNextPossiblySoft: () -> Void
    let keepTopFrame: () -> Void
    let saveForLater: () -> Void

    private func handleKeyAction(_ action: ZoomOverlayKeyAction?) -> KeyPress.Result {
        guard let action else { return .ignored }

        switch action {
        case .navigatePrevious:
            navigate(-1)

        case .navigateNext:
            navigate(1)

        case .escape:
            burstWorkflow.returnToActiveBurstGroupView()

        case .zoomIn:
            withAnimation(.spring()) {
                session.viewportState.zoomIn()
            }

        case .zoomOut:
            withAnimation(.spring()) {
                session.viewportState.zoomOut()
            }

        case .toggleEmbeddedJPG:
            session.sourceSelection.toggleExtractionSource(.embeddedJPG)

        case .toggleDevelopedRAW:
            session.sourceSelection.toggleExtractionSource(.developedRAW)

        case .inspectActualPixels:
            return .ignored

        case .toggleFocusMask:
            session.viewportState.showFocusMask.toggle()
            Logger(subsystem: "RawCull", category: "BurstFocusDebug").notice(
                "Toggle focus: \(session.viewportState.showFocusMask), image: \(hasImage)",
            )

        case .toggleSubjectOutline:
            guard let selectedFile,
                  subjectMasks.mask(for: selectedFile) != nil
            else { return .ignored }
            session.showSubjectOutline.toggle()

        case .toggleFocusPoints:
            session.viewportState.showFocusPoints.toggle()

        case let .rating(rating):
            applyRating(rating)
        }
        return .handled
    }

    func handle(_ characters: String) -> KeyPress.Result {
        if let action = BurstReviewKeyAction.resolve(characters: characters) {
            switch action {
            case .previousImage:
                navigate(-1)

            case .nextImage:
                navigate(1)

            case .checkSoftFrames:
                checkSoftFrames()

            case .nextPossiblySoft:
                showNextPossiblySoft()

            case .keepTopFrame:
                keepTopFrame()

            case .saveForLater:
                saveForLater()
            }
            return .handled
        }

        return handleKeyAction(
            ZoomOverlayKeyAction.resolve(
                characters: characters,
                keyCode: 0,
                navigationAxis: .horizontal,
            ),
        )
    }
}
