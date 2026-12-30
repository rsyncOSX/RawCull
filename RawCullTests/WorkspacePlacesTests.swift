import Foundation
@testable import RawCull
import RawCullCore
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

    @Test(arguments: [MainViewMode.loupe, .comparisonGrid, .similarityGrid, .ratedGrid])
    func `Leaving the grid deselects the photos picked there`(destination: MainViewMode) {
        let model = makeRawCullViewModel()
        let ids = [UUID(), UUID()]
        model.navigation.selectMainViewMode(.grid)
        model.selection.selectedFileID = ids[0]
        model.selection.selectedFileIDs = Set(ids)
        model.selection.comparisonFileIDs = ids

        model.navigation.selectMainViewMode(destination)

        #expect(model.selection.selectedFileIDs.isEmpty)
        #expect(model.selection.selectedFileID == ids[0])
        #expect(model.selection.comparisonFileIDs == ids)
    }

    @Test
    func `AI Review keeps the photos picked in the grid`() {
        let model = makeRawCullViewModel()
        let ids: Set = [UUID(), UUID()]
        model.navigation.selectMainViewMode(.grid)
        model.selection.selectedFileIDs = ids

        model.navigation.selectMainViewMode(.grid)
        model.navigation.selectMainViewMode(.combinedReview)

        #expect(model.selection.selectedFileIDs == ids)
    }

    @Test(arguments: [
        (MainViewMode.grid, MainViewMode.grid),
        (.loupe, .loupe),
        (.similarityGrid, .similarityGrid),
        // Nothing is rated, so Rated can't be shown.
        (.ratedGrid, .loupe)
    ])
    func `Closing a comparison goes back to where it was opened`(origin: MainViewMode, expected: MainViewMode) {
        let model = makeRawCullViewModel()
        let file = FileItem(
            url: URL(filePath: "/tmp/A.ARW"), name: "A.ARW", size: 1,
            dateModified: Date(), exifData: nil, afFocusNormalized: nil,
        )
        model.catalog.selectedSource = ARWSourceCatalog(name: "Catalog", url: URL(filePath: "/tmp/catalog"))
        model.catalog.filteredFiles = [file]
        model.navigation.selectMainViewMode(origin)
        model.navigation.selectMainViewMode(.comparisonGrid)

        model.closeComparison()

        #expect(model.navigation.mainViewMode == expected)
    }

    @Test
    func `Menu commands need an open catalog`() {
        let model = makeRawCullViewModel()

        #expect(model.availableCommands.isEmpty)
        model.run(.findBursts)
        #expect(model.currentPlace == .photos)
    }
}
