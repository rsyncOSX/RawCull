import CoreGraphics
import Foundation
@testable import RawCull
import RawCullCore
import Testing

private func makeExtractJPGTestFile(_ name: String) -> FileItem {
    FileItem(
        url: URL(fileURLWithPath: "/tmp/source/\(name)"),
        name: name,
        size: 1,
        dateModified: Date(timeIntervalSince1970: 0),
        exifData: nil,
        afFocusNormalized: nil,
    )
}

private nonisolated struct MissingEmbeddedPreviewLoader: EmbeddedJPGExportLoading {
    func jpegData(for _: URL) async -> Data? {
        nil
    }
}

@MainActor
private final class JPGExportProgressRecorder {
    var completed: [Int] = []
    var total = 0
}

@MainActor
struct ExtractJPGsSelectionTests {
    @Test
    func `multi-selected thumbnails win over single selected image`() {
        let viewModel = makeRawCullViewModel()
        let first = makeExtractJPGTestFile("A.ARW")
        let second = makeExtractJPGTestFile("B.ARW")
        let third = makeExtractJPGTestFile("C.ARW")

        viewModel.catalog.files = [first, second, third]
        viewModel.catalog.filteredFiles = [third, second, first]
        viewModel.selection.selectedFileID = first.id
        viewModel.selection.selectedFileIDs = [second.id, third.id]

        #expect(viewModel.fileOperations.selectedFilesForJPGExtraction.map(\.name) == ["C.ARW", "B.ARW"])
        #expect(viewModel.fileOperations.filesForJPGExtraction.map(\.name) == ["C.ARW", "B.ARW"])

        viewModel.fileOperations.extractJPGSelectedOnly = false
        #expect(viewModel.fileOperations.filesForJPGExtraction.map(\.name) == ["A.ARW", "B.ARW", "C.ARW"])
    }

    @Test
    func `single selected image is used when there is no thumbnail multi-selection`() {
        let viewModel = makeRawCullViewModel()
        let first = makeExtractJPGTestFile("A.ARW")
        let second = makeExtractJPGTestFile("B.ARW")

        viewModel.catalog.files = [first, second]
        viewModel.catalog.filteredFiles = [second, first]
        viewModel.selection.selectedFileID = first.id
        viewModel.selection.selectedFileIDs = []

        #expect(viewModel.fileOperations.selectedFilesForJPGExtraction.map(\.name) == ["A.ARW"])
        #expect(viewModel.fileOperations.filesForJPGExtraction.map(\.name) == ["A.ARW"])
    }

    @Test
    func `no selected image blocks extraction`() {
        let viewModel = makeRawCullViewModel()
        let destination = ARWSourceCatalog(
            name: "Destination",
            url: URL(fileURLWithPath: "/tmp/destination", isDirectory: true),
        )

        viewModel.catalog.files = [makeExtractJPGTestFile("A.ARW")]
        viewModel.catalog.filteredFiles = viewModel.files
        viewModel.fileOperations.startSelectedJPGExtraction(destination: destination, exportMode: .embeddedJPG)

        #expect(viewModel.fileOperations.selectedFilesForJPGExtraction.isEmpty)
        #expect(viewModel.fileOperations.currentExtractAndSaveJPGsActor == nil)
        #expect(!viewModel.catalog.isCreatingThumbnails)
    }

    @Test
    func `denied destination access blocks extraction and presents error`() {
        let viewModel = makeRawCullViewModel()
        let file = makeExtractJPGTestFile("A.ARW")
        let destination = ARWSourceCatalog(
            name: "Destination",
            url: URL(fileURLWithPath: "/tmp/destination", isDirectory: true),
        )
        viewModel.catalog.files = [file]
        viewModel.catalog.filteredFiles = [file]
        viewModel.selection.selectedFileID = file.id
        viewModel.catalogLifecycle.startSecurityScopedResource = { _ in false }

        viewModel.fileOperations.startSelectedJPGExtraction(destination: destination, exportMode: .embeddedJPG)

        #expect(viewModel.fileOperations.currentExtractAndSaveJPGsActor == nil)
        #expect(!viewModel.catalog.isCreatingThumbnails)
        #expect(viewModel.presentation.operationFailurePresentation?.title == "Export Not Started")
    }

    @Test
    func `present extract jpgs defaults destination to selected source only when empty`() {
        let viewModel = makeRawCullViewModel()
        let source = ARWSourceCatalog(
            name: "Source",
            url: URL(fileURLWithPath: "/tmp/source", isDirectory: true),
        )

        viewModel.catalog.sources = [source]
        viewModel.catalog.selectedSource = source
        viewModel.catalog.files = [makeExtractJPGTestFile("A.ARW")]

        viewModel.fileOperations.presentExtractJPGsSheet()

        #expect(viewModel.fileOperations.extractJPGDestination == source)
        #expect(viewModel.presentation.activeSheet == .extractJPGs)
        #expect(!viewModel.fileOperations.extractJPGSelectedOnly)
        #expect(viewModel.fileOperations.filesForJPGExtraction.map(\.name) == ["A.ARW"])

        viewModel.selection.selectedFileID = viewModel.files.first?.id
        viewModel.fileOperations.presentExtractJPGsSheet()
        #expect(viewModel.fileOperations.extractJPGSelectedOnly)
    }

    @Test
    func `present extract jpgs preserves destination outside source catalogs`() {
        let viewModel = makeRawCullViewModel()
        let source = ARWSourceCatalog(
            name: "Source",
            url: URL(fileURLWithPath: "/tmp/source", isDirectory: true),
        )
        let externalDestination = ARWSourceCatalog(
            name: "Exports",
            url: URL(fileURLWithPath: "/tmp/exports", isDirectory: true),
        )

        viewModel.catalog.sources = [source]
        viewModel.catalog.selectedSource = source
        viewModel.fileOperations.extractJPGDestination = externalDestination

        viewModel.fileOperations.presentExtractJPGsSheet()

        #expect(viewModel.fileOperations.extractJPGDestination == externalDestination)
        #expect(viewModel.presentation.activeSheet == .extractJPGs)
    }
}

struct ExtractJPGsOutputURLTests {
    @Test
    func `failed exports still advance completed count and report every failure`() async {
        let files = [
            makeExtractJPGTestFile("A.ARW"),
            makeExtractJPGTestFile("B.ARW")
        ]
        let recorder = JPGExportProgressRecorder()
        let actor = ExtractAndSaveJPGs(
            files: files,
            destinationCatalogURL: URL(fileURLWithPath: "/tmp/destination", isDirectory: true),
            exportMode: .embeddedJPG,
            embeddedExportLoader: MissingEmbeddedPreviewLoader(),
        )
        let handlers = await CreateFileHandlers().createFileHandlers(
            fileHandler: { recorder.completed.append($0) },
            maxfilesHandler: { recorder.total = $0 },
            estimatedTimeHandler: { _ in },
            memorypressurewarning: { _ in },
            onExtractionNeeded: {},
        )
        await actor.setFileHandlers(handlers)

        let result = await actor.extractAndSavejpgs()
        let progress = await MainActor.run { (recorder.completed, recorder.total) }

        #expect(result.succeeded == 0)
        #expect(result.failures.count == files.count)
        #expect(progress.1 == files.count)
        #expect(progress.0.contains(files.count))
    }

    @Test
    func `cancel before the export starts prevents every file`() async {
        let recorder = JPGExportProgressRecorder()
        let actor = ExtractAndSaveJPGs(
            files: [makeExtractJPGTestFile("A.ARW")],
            destinationCatalogURL: URL(fileURLWithPath: "/tmp/destination", isDirectory: true),
            exportMode: .embeddedJPG,
            embeddedExportLoader: MissingEmbeddedPreviewLoader(),
        )
        let handlers = await CreateFileHandlers().createFileHandlers(
            fileHandler: { recorder.completed.append($0) },
            maxfilesHandler: { recorder.total = $0 },
            estimatedTimeHandler: { _ in },
            memorypressurewarning: { _ in },
            onExtractionNeeded: {},
        )
        await actor.setFileHandlers(handlers)
        await actor.cancelExtractJPGSTask()

        let result = await actor.extractAndSavejpgs()

        #expect(result == JPGExportResult(succeeded: 0, failures: []))
        #expect(await recorder.completed.isEmpty)
    }

    @Test
    func `embedded export writes natural jpg name in destination catalog`() {
        let source = URL(fileURLWithPath: "/tmp/source/Alpha.ARW")
        let destination = URL(fileURLWithPath: "/tmp/destination", isDirectory: true)

        let outputURL = SaveJPGImage.outputURL(
            for: source,
            in: destination,
            exportMode: .embeddedJPG,
        )

        #expect(outputURL == destination.appendingPathComponent("Alpha.jpg"))
    }

    @Test
    func `demosaiced export writes suffixed jpg name in destination catalog`() {
        let source = URL(fileURLWithPath: "/tmp/source/Alpha.ARW")
        let destination = URL(fileURLWithPath: "/tmp/destination", isDirectory: true)

        let outputURL = SaveJPGImage.outputURL(
            for: source,
            in: destination,
            exportMode: .demosaicedRAW,
        )

        #expect(outputURL == destination.appendingPathComponent("Alpha_demosaic.jpg"))
    }

    @Test(arguments: [ExtractJPGExportMode.embeddedJPG, .demosaicedRAW])
    func `concurrent exports preserve existing photographs`(mode: ExtractJPGExportMode) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = URL(fileURLWithPath: "/source/Alpha.ARW")
        let output = SaveJPGImage.outputURL(for: source, in: root, exportMode: mode)
        let original = Data("original photograph".utf8)
        try original.write(to: output)
        // Separate actors exercise filesystem exclusion, not actor serialization.
        let payloads = (0 ..< 8).map { Data("export \($0)".utf8) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, payload) in payloads.enumerated() {
                group.addTask {
                    let input = URL(fileURLWithPath: "/source/\(index)/Alpha.ARW")
                    try await SaveJPGImage().save(payload, originalURL: input,
                                                  destinationCatalogURL: root, exportMode: mode)
                }
            }
            try await group.waitForAll()
        }
        #expect(try Data(contentsOf: output) == original)
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        #expect(urls.count == payloads.count + 1)
        let actual = try Set(urls.map { try Data(contentsOf: $0) })
        #expect(actual == Set(payloads + [original]))
    }

    @Test
    func `uppercase camera JPEG is preserved`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = root.appendingPathComponent("Alpha.JPG")
        let original = Data("camera JPEG".utf8)
        try original.write(to: camera)
        try await SaveJPGImage().save(Data("export".utf8), originalURL: root.appendingPathComponent("Alpha.ARW"),
                                      destinationCatalogURL: root, exportMode: .embeddedJPG)
        #expect(try Data(contentsOf: camera) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @Test
    func `save propagates destination write failure`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCull-export-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("not a directory".utf8).write(to: root)

        var didThrow = false
        do {
            try await SaveJPGImage().save(
                Data([0xFF, 0xD8, 0xFF, 0xD9]),
                originalURL: URL(fileURLWithPath: "/tmp/source/Alpha.ARW"),
                destinationCatalogURL: root,
                exportMode: .embeddedJPG,
            )
        } catch {
            didThrow = true
        }

        #expect(didThrow)
    }
}
