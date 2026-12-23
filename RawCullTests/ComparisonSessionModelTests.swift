import Foundation
@testable import RawCull
import RawCullCore
import Testing

private func makeComparisonSessionFile(_ name: String) -> FileItem {
    FileItem(
        id: UUID(),
        url: URL(fileURLWithPath: "/tmp/\(name)"),
        name: name,
        size: 1,
        dateModified: Date(timeIntervalSince1970: 0),
        exifData: nil,
        afFocusNormalized: nil,
    )
}

private func makeComparisonSessionBurstResult(
    fileIDs: [FileItem.ID],
    recommendedFileID: FileItem.ID,
    secondBestFileID: FileItem.ID,
) -> BurstAnalysisResult {
    BurstAnalysisResult(
        groupID: 9,
        fileIDs: fileIDs,
        candidates: [],
        recommendedFileID: recommendedFileID,
        secondBestFileID: secondBestFileID,
        confidence: .medium,
        reviewState: .algorithmReviewed,
        isSafeForOneClickCulling: true,
        reasons: [],
        cautions: [],
    )
}

@MainActor
private final class ComparisonSessionSelectionSpy: ComparisonSessionSelection {
    var selectedFileID: FileItem.ID?
}

@MainActor
private final class ComparisonSessionImageServiceSpy: ComparisonSessionImageServing {
    var loadedFiles: [FileItem] = []
    var loadedSourceFlags: [FileItem.ID: Bool] = [:]
    var reloadedFile: FileItem?
    var reloadedSourceFlags: [FileItem.ID: Bool] = [:]
    var regeneratedFiles: [FileItem] = []
    var cancelCount = 0

    func loadImages(
        files: [FileItem],
        sourceFlags: [FileItem.ID: Bool],
    ) async -> (
        states: [FileItem.ID: ComparisonImageState],
        sourceFlags: [FileItem.ID: Bool],
    ) {
        loadedFiles = files
        loadedSourceFlags = sourceFlags
        return (
            Dictionary(uniqueKeysWithValues: files.map {
                ($0.id, ComparisonImageState(id: $0.id, isLoading: false))
            }),
            sourceFlags,
        )
    }

    func reloadImage(
        for file: FileItem,
        sourceFlags: [FileItem.ID: Bool],
    ) async -> ComparisonImageState {
        reloadedFile = file
        reloadedSourceFlags = sourceFlags
        return ComparisonImageState(id: file.id, isLoading: false)
    }

    func regenerateFocusMasks(
        files: [FileItem],
        states: [FileItem.ID: ComparisonImageState],
    ) async -> [FileItem.ID: ComparisonImageState] {
        regeneratedFiles = files
        return states
    }

    func cancel() {
        cancelCount += 1
    }
}

@MainActor
private final class ControlledComparisonSessionImageService: ComparisonSessionImageServing {
    private struct ReloadRequest {
        let continuation: CheckedContinuation<ComparisonImageState, Never>
    }

    private var reloadRequests: [ReloadRequest] = []
    /// Runs while a bulk load is in flight.
    var duringBulkLoad: (() async -> Void)?
    private var reloadCountWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    var cancelCount = 0
    /// When set, a focus run waits for `finishFocusRegeneration()`.
    var holdsFocusRegeneration = false
    private var focusContinuation: CheckedContinuation<Void, Never>?
    private var focusStartWaiter: CheckedContinuation<Void, Never>?

    func loadImages(
        files: [FileItem],
        sourceFlags: [FileItem.ID: Bool],
    ) async -> (
        states: [FileItem.ID: ComparisonImageState],
        sourceFlags: [FileItem.ID: Bool],
    ) {
        await duringBulkLoad?()
        return (
            Dictionary(uniqueKeysWithValues: files.map { ($0.id, ComparisonImageState(id: $0.id, isLoading: false)) }),
            sourceFlags,
        )
    }

    func reloadImage(
        for _: FileItem,
        sourceFlags _: [FileItem.ID: Bool],
    ) async -> ComparisonImageState {
        await withCheckedContinuation { continuation in
            reloadRequests.append(ReloadRequest(continuation: continuation))
            resumeSatisfiedWaiters()
        }
    }

    func regenerateFocusMasks(
        files _: [FileItem],
        states: [FileItem.ID: ComparisonImageState],
    ) async -> [FileItem.ID: ComparisonImageState] {
        if holdsFocusRegeneration {
            await withCheckedContinuation { continuation in
                focusContinuation = continuation
                focusStartWaiter?.resume()
                focusStartWaiter = nil
            }
        }
        return states
    }

    func waitForFocusRegeneration() async {
        guard focusContinuation == nil else { return }
        await withCheckedContinuation { focusStartWaiter = $0 }
    }

    func finishFocusRegeneration() {
        focusContinuation?.resume()
        focusContinuation = nil
    }

    func cancel() {
        cancelCount += 1
    }

    func waitForReloadCount(_ count: Int) async {
        guard reloadRequests.count < count else { return }
        await withCheckedContinuation { continuation in
            reloadCountWaiters.append((count, continuation))
        }
    }

    func completeReload(at index: Int, with state: ComparisonImageState) {
        reloadRequests[index].continuation.resume(returning: state)
    }

    private func resumeSatisfiedWaiters() {
        let satisfied = reloadCountWaiters.filter { reloadRequests.count >= $0.count }
        reloadCountWaiters.removeAll { reloadRequests.count >= $0.count }
        satisfied.forEach { $0.continuation.resume() }
    }
}

@MainActor
@Suite("ComparisonSessionModel")
struct ComparisonSessionModelTests {
    @Test
    func `lifecycle activates and cancels injected image services`() {
        let imageService = ComparisonSessionImageServiceSpy()
        let model = makeModel(imageService: imageService)

        #expect(!model.isActive)

        model.activate()
        #expect(model.isActive)

        model.cancel()
        #expect(!model.isActive)
        #expect(imageService.cancelCount == 1)
    }

    @Test
    func `selection intents use the injected narrow selection boundary`() {
        let first = makeComparisonSessionFile("first.ARW")
        let second = makeComparisonSessionFile("second.ARW")
        let selection = ComparisonSessionSelectionSpy()
        let model = makeModel(selection: selection)

        model.select(first.id)
        #expect(selection.selectedFileID == first.id)

        model.moveSelection(.right, in: [first, second])
        #expect(selection.selectedFileID == second.id)

        model.moveSelection(.right, in: [first, second])
        #expect(selection.selectedFileID == second.id)
    }

    @Test
    func `presentation reuses display mapping and owns finalist focus`() {
        let first = makeComparisonSessionFile("first.ARW")
        let second = makeComparisonSessionFile("second.ARW")
        let third = makeComparisonSessionFile("third.ARW")
        let files = [first, second, third]
        let result = makeComparisonSessionBurstResult(
            fileIDs: files.map(\.id),
            recommendedFileID: third.id,
            secondBestFileID: first.id,
        )
        let selection = ComparisonSessionSelectionSpy()
        let model = makeModel(selection: selection)

        model.ensureValidSelection(in: files)
        #expect(selection.selectedFileID == first.id)

        #expect(model.focusFinalists(in: result))
        let focused = model.presentation(
            filteredFiles: files,
            comparisonFileIDs: files.map(\.id),
            activeBurstComparisonGroupID: result.groupID,
            burstAnalysisResult: { _ in result },
        )

        #expect(focused.files.map(\.id) == [third.id, first.id])
        #expect(focused.selectedComparisonFile?.id == third.id)
        #expect(focused.loadKey == [third.id, first.id].map(\.uuidString).joined(separator: ","))

        model.showAllCandidates(in: files)
        let allCandidates = model.presentation(
            filteredFiles: files,
            comparisonFileIDs: files.map(\.id),
            activeBurstComparisonGroupID: result.groupID,
            burstAnalysisResult: { _ in result },
        )
        #expect(allCandidates.files.map(\.id) == files.map(\.id))
        #expect(selection.selectedFileID == third.id)
    }

    @Test
    func `image intents route through the injected image service`() async {
        let file = makeComparisonSessionFile("image.ARW")
        let sourceFlags = [file.id: true]
        let imageService = ComparisonSessionImageServiceSpy()
        let model = makeModel(imageService: imageService)

        model.setUsesThumbnailSource(true, for: file.id)
        await model.loadImages(files: [file])
        await model.reload(file)
        await model.regenerateFocusMasks(files: [file])

        #expect(imageService.loadedFiles.map(\.id) == [file.id])
        #expect(imageService.loadedSourceFlags == sourceFlags)
        #expect(imageService.reloadedFile?.id == file.id)
        #expect(imageService.reloadedSourceFlags == sourceFlags)
        #expect(imageService.regeneratedFiles.map(\.id) == [file.id])
        #expect(model.imageStates[file.id]?.id == file.id)
    }

    @Test
    func `newer reload wins when an older request finishes last`() async {
        let file = makeComparisonSessionFile("stale.ARW")
        let imageService = ControlledComparisonSessionImageService()
        let model = ComparisonSessionModel(
            imageService: imageService,
            selection: ComparisonSessionSelectionSpy(),
        )

        let older = Task { await model.reload(file) }
        await imageService.waitForReloadCount(1)
        let newer = Task { await model.reload(file) }
        await imageService.waitForReloadCount(2)

        imageService.completeReload(
            at: 1,
            with: ComparisonImageState(
                id: file.id,
                isLoading: false,
                isFocusAnalysisComplete: true,
            ),
        )
        await newer.value
        imageService.completeReload(
            at: 0,
            with: ComparisonImageState(
                id: file.id,
                isLoading: false,
                isFocusAnalysisComplete: false,
            ),
        )
        await older.value

        #expect(model.imageStates[file.id]?.isFocusAnalysisComplete == true)
    }

    @Test
    func `reloading one image keeps the bulk load of the others`() async {
        let reloaded = makeComparisonSessionFile("reloaded.ARW")
        let other = makeComparisonSessionFile("other.ARW")
        let imageService = ControlledComparisonSessionImageService()
        let model = ComparisonSessionModel(
            imageService: imageService,
            selection: ComparisonSessionSelectionSpy(),
        )
        imageService.duringBulkLoad = {
            model.setUsesThumbnailSource(true, for: reloaded.id)
            let reload = Task { await model.reload(reloaded) }
            await imageService.waitForReloadCount(1)
            imageService.completeReload(
                at: 0,
                with: ComparisonImageState(id: reloaded.id, isLoading: false, isFocusAnalysisComplete: true),
            )
            await reload.value
        }

        await model.loadImages(files: [reloaded, other])

        #expect(model.imageStates[other.id]?.isLoading == false)
        #expect(model.imageStates[reloaded.id]?.isFocusAnalysisComplete == true)
        #expect(model.usesThumbnailSource(for: reloaded.id))
    }

    @Test(arguments: [false, true])
    func `a late focus result does not replace a newer group`(startsDuringLoad: Bool) async {
        let old = makeComparisonSessionFile("old.ARW")
        let new = makeComparisonSessionFile("new.ARW")
        let imageService = ControlledComparisonSessionImageService()
        imageService.holdsFocusRegeneration = true
        let model = ComparisonSessionModel(
            imageService: imageService,
            selection: ComparisonSessionSelectionSpy(),
        )
        await model.loadImages(files: [old])

        var focus: Task<Void, Never>?
        let startFocus = {
            focus = Task { await model.regenerateFocusMasks(files: [old]) }
            await imageService.waitForFocusRegeneration()
        }
        if startsDuringLoad {
            imageService.duringBulkLoad = startFocus
        } else {
            await startFocus()
        }

        await model.loadImages(files: [new])
        imageService.finishFocusRegeneration()
        await focus?.value

        #expect(Set(model.imageStates.keys) == [new.id])
    }

    @Test
    func `cancellation prevents an in flight reload from publishing`() async {
        let file = makeComparisonSessionFile("cancelled.ARW")
        let imageService = ControlledComparisonSessionImageService()
        let model = ComparisonSessionModel(
            imageService: imageService,
            selection: ComparisonSessionSelectionSpy(),
        )

        let reload = Task { await model.reload(file) }
        await imageService.waitForReloadCount(1)
        model.cancel()
        imageService.completeReload(
            at: 0,
            with: ComparisonImageState(
                id: file.id,
                isLoading: false,
                isFocusAnalysisComplete: true,
            ),
        )
        await reload.value

        #expect(model.imageStates[file.id]?.isLoading == true)
        #expect(model.imageStates[file.id]?.isFocusAnalysisComplete == false)
        #expect(imageService.cancelCount == 1)
    }

    private func makeModel(
        imageService: ComparisonSessionImageServiceSpy = ComparisonSessionImageServiceSpy(),
        selection: ComparisonSessionSelectionSpy = ComparisonSessionSelectionSpy(),
    ) -> ComparisonSessionModel {
        ComparisonSessionModel(imageService: imageService, selection: selection)
    }
}
