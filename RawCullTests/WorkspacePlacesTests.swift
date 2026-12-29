import Foundation
@testable import RawCull
import Testing

@MainActor
struct WorkspacePlacesTests {
    @Test
    func `Only Photos is available without a catalog`() {
        let model = makeRawCullViewModel()

        #expect(model.availablePlaces == [.photos])
        model.show(.rated)
        #expect(model.currentPlace == .photos)
    }

    @Test
    func `A comparison belongs to Photos and an open burst to Bursts`() {
        let model = makeRawCullViewModel()

        model.navigation.selectMainViewMode(.comparisonGrid)
        #expect(model.currentPlace == .photos)

        model.burstWorkflow.activeBurstComparisonGroupID = 0
        #expect(model.currentPlace == .bursts)
    }

    @Test
    func `Photos remembers the grid or loupe it showed last`() {
        let model = makeRawCullViewModel()

        model.navigation.selectMainViewMode(.grid)
        model.navigation.selectMainViewMode(.ratedGrid)
        #expect(model.navigation.photosLayout == .grid)

        model.navigation.selectMainViewMode(.loupe)
        model.navigation.selectMainViewMode(.combinedReview)
        #expect(model.navigation.photosLayout == .loupe)
    }

    @Test
    func `Menu commands need an open catalog`() {
        let model = makeRawCullViewModel()

        #expect(model.availableCommands.isEmpty)
        model.run(.findBursts)
        #expect(model.currentPlace == .photos)
    }
}
