@testable import RawCull
import SwiftUI
import Testing

@MainActor
@Suite("Zoom keyboard controller")
struct ZoomKeyboardControllerTests {
    @Test
    func `shared zoom controller dispatches zoom and leaves unrelated keys unhandled`() {
        var zoomsIn = 0
        var zoomsOut = 0
        let controller = ImageZoomKeyboardController(
            increaseZoom: { zoomsIn += 1 }, decreaseZoom: { zoomsOut += 1 },
        )
        #expect(controller.handle(ImageReviewKeyboardPolicy.action(for: "+")) == .handled)
        #expect(controller.handle(ImageReviewKeyboardPolicy.action(for: "-")) == .handled)
        #expect(controller.handle(.rating(.stars(5))) == .ignored)
        #expect(controller.handle(nil) == .ignored)
        #expect(zoomsIn == 1)
        #expect(zoomsOut == 1)
    }

    @Test
    func `exposure inspection keeps navigation and rating disabled`() {
        let session = ZoomSessionModel()
        var navigations = 0
        var ratings = 0
        var zooms = 0
        var inspections = 0
        let controller = ZoomKeyboardController(
            session: session, hasSubjectOutline: true,
            navigate: { _ in navigations += 1 }, dismiss: session.endRAWExposureInspection,
            increaseZoom: { zooms += 1 }, decreaseZoom: {},
            inspectActualPixels: { inspections += 1 },
            applyRating: { _ in
                ratings += 1
                return .handled
            },
        )
        session.beginRAWExposureInspection()
        #expect(controller.handle(.navigateNext) == .handled)
        #expect(controller.handle(.rating(5)) == .handled)
        #expect(controller.handle(.toggleFocusMask) == .handled)
        #expect(controller.handle(.inspectActualPixels) == .handled)
        #expect(navigations == 0)
        #expect(inspections == 0)
        #expect(ratings == 0)
        #expect(!session.viewport.showFocusMask)
        #expect(controller.handle(.zoomIn) == .handled)
        #expect(zooms == 1)
        #expect(controller.handle(.escape) == .handled)
        #expect(!session.evaluateRAWExposure)
        #expect(controller.handle(.navigateNext) == .handled)
        #expect(navigations == 1)
    }

    @Test(arguments: ["z", "Z"])
    func `Z inspects actual pixels in the zoom view`(characters: String) {
        var inspections = 0
        let controller = ZoomKeyboardController(
            session: ZoomSessionModel(), hasSubjectOutline: false,
            navigate: { _ in }, dismiss: {}, increaseZoom: {}, decreaseZoom: {},
            inspectActualPixels: { inspections += 1 }, applyRating: { _ in .ignored },
        )
        let action = ZoomOverlayKeyAction.resolve(characters: characters, keyCode: 6, navigationAxis: .horizontal)
        #expect(controller.handle(action) == .handled)
        #expect(inspections == 1)
    }

    @Test
    func `Z inspection switches a thumbnail to the extracted JPG at actual pixels`() {
        let session = ZoomSessionModel()
        session.applyLaunchContext(.actualPixelsInspection, hasFocusTarget: true)
        #expect(session.sourceSelection.selected == .embeddedJPG)
        #expect(session.pendingInitialZoomMode == .actualPixels)
        #expect(session.viewport.showFocusPoints)
    }

    @Test
    func `subject outline shortcut requires an available outline`() {
        let session = ZoomSessionModel()
        let controller = ZoomKeyboardController(
            session: session, hasSubjectOutline: false,
            navigate: { _ in }, dismiss: {}, increaseZoom: {}, decreaseZoom: {},
            inspectActualPixels: {}, applyRating: { _ in .handled },
        )
        #expect(controller.handle(.toggleSubjectOutline) == .ignored)
        #expect(!session.showSubjectOutline)
        #expect(controller.handle(nil) == .ignored)
    }
}
