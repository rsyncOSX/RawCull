import Foundation
@testable import RawCull
import RawCullCore
import Testing

@MainActor
struct ExecuteCopyFilesStartupTests {
    @Test
    func `empty tagged list fails before copy starts`() {
        let viewModel = makeRawCullViewModel()
        let manager = makeManager(viewModel: viewModel, copyKeepers: true)

        let result = manager.startCopyFiles()

        guard case .failure(.noMatchingFiles) = result else {
            Issue.record("Expected noMatchingFiles, got \(result)")
            return
        }
        #expect(manager.includeListURL == nil)
    }

    @Test
    func `empty rated list fails before copy starts`() {
        let viewModel = makeRawCullViewModel()
        let manager = makeManager(viewModel: viewModel, copyKeepers: false)

        let result = manager.startCopyFiles()

        guard case .failure(.noMatchingFiles) = result else {
            Issue.record("Expected noMatchingFiles, got \(result)")
            return
        }
        #expect(manager.includeListURL == nil)
    }

    @Test
    func `missing view model fails before copy starts`() {
        let manager: ExecuteCopyFiles
        do {
            let viewModel = makeRawCullViewModel()
            manager = makeManager(viewModel: viewModel)
        }

        let result = manager.startCopyFiles()

        guard case .failure(.missingViewModel) = result else {
            Issue.record("Expected missingViewModel, got \(result)")
            return
        }
        #expect(manager.includeListURL == nil)
    }

    @Test
    func `include list paths are unique and outside Documents`() throws {
        let firstDirectory = try temporaryDirectory()
        let secondDirectory = try temporaryDirectory()
        let viewModel = makeRawCullViewModel()
        let firstManager = makeManager(viewModel: viewModel, includeListDirectory: firstDirectory)
        let secondManager = makeManager(viewModel: viewModel, includeListDirectory: secondDirectory)

        let firstURL = try firstManager.writeIncludeFileForCurrentOperation(["A.ARW"])
        let secondURL = try secondManager.writeIncludeFileForCurrentOperation(["A.ARW"])

        #expect(firstURL != secondURL)
        #expect(firstURL.lastPathComponent.hasPrefix("copyfilelist-"))
        #expect(secondURL.lastPathComponent.hasPrefix("copyfilelist-"))
        #expect(firstURL.pathExtension == "list0")
        #expect(secondURL.pathExtension == "list0")
        #expect(!firstURL.path.contains("/Documents/"))
        #expect(!secondURL.path.contains("/Documents/"))
        #expect(FileManager.default.fileExists(atPath: firstURL.path))
        #expect(FileManager.default.fileExists(atPath: secondURL.path))

        firstManager.close()
        secondManager.close()
    }

    @Test
    func `cleanup removes generated include list`() throws {
        let directory = try temporaryDirectory()
        let viewModel = makeRawCullViewModel()
        let manager = makeManager(viewModel: viewModel, includeListDirectory: directory)

        let includeListURL = try manager.writeIncludeFileForCurrentOperation(["A.ARW"])
        #expect(FileManager.default.fileExists(atPath: includeListURL.path))

        manager.close()

        #expect(!FileManager.default.fileExists(atPath: includeListURL.path))
        #expect(manager.includeListURL == nil)
    }

    @Test
    func `copy list is nul separated for literal rsync files-from matching`() throws {
        let directory = try temporaryDirectory()
        let viewModel = makeRawCullViewModel()
        let manager = makeManager(viewModel: viewModel, includeListDirectory: directory)
        let fileNames = [
            "normal.ARW",
            "[bracket]*question?.ARW",
            "#not-a-comment!.ARW",
            "+not-a-filter-rule.ARW"
        ]

        let includeListURL = try manager.writeIncludeFileForCurrentOperation(fileNames)
        let data = try Data(contentsOf: includeListURL)
        let expected = fileNames.reduce(into: Data()) { partialResult, fileName in
            partialResult.append(Data(fileName.utf8))
            partialResult.append(0)
        }

        #expect(data == expected)
        #expect(!data.contains(10))

        manager.close()
    }

    @Test(arguments: [false, true])
    func `selected catalog does not require a source bookmark`(corrupt: Bool) throws {
        let suite = "RawCullCopyBookmarks-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if corrupt {
            defaults.set(Data("invalid bookmark".utf8), forKey: "sourceBookmark")
        }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("raw".utf8).write(to: directory.appendingPathComponent("A.ARW"))
        let sourceBookmark = try directory.bookmarkData(options: .withSecurityScope)
        var sourceBookmarkIsStale = false
        let scopedSource = try URL(
            resolvingBookmarkData: sourceBookmark,
            options: .withSecurityScope,
            bookmarkDataIsStale: &sourceBookmarkIsStale,
        )
        #expect(!sourceBookmarkIsStale)
        let viewModel = makeRawCullViewModel()
        let file = FileItem(url: directory.appendingPathComponent("A.ARW"), name: "A.ARW", size: 1,
                            dateModified: Date(), exifData: nil, afFocusNormalized: nil)
        viewModel.catalog.filteredFiles = [file]
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "Current", url: scopedSource)
        let bookmarkStore = CopyBookmarkStore(defaults: defaults)
        let manager = ExecuteCopyFiles(configuration: SynchronizeConfiguration(), rating: 0, copyKeepers: false,
                                       catalogController: viewModel.catalogController, includeListDirectory: directory,
                                       bookmarkStore: bookmarkStore)
        let result = manager.startCopyFiles()
        guard case .failure(.destinationAccessFailed) = result else {
            Issue.record("Expected copy startup to accept the selected catalog and reach destination validation, got \(result)")
            return
        }
        #expect(manager.includeListURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["A.ARW"])
        #expect(throws: CopyBookmarkFailure.self) { try bookmarkStore.acquireDestination() }
        #expect(CopyStartupFailure.sourceAccessFailed.localizedDescription.contains("reopen the catalog"))
        #expect(CopyStartupFailure.destinationAccessFailed.localizedDescription.contains("reselect the destination"))
        manager.close()
    }

    @Test
    func `copy does not start when every selected file is gone`() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "RawCullCopyMissing-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmarkStore = CopyBookmarkStore(defaults: defaults, operations: CopyBookmarkOperations(
            makeBookmark: { _ in Data() },
            resolveBookmark: { _ in (directory, false) },
            startAccessing: { _ in true },
            stopAccessing: { _ in },
        ))
        let viewModel = makeRawCullViewModel()
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "Current", url: directory)
        viewModel.catalog.filteredFiles = [FileItem(url: directory.appendingPathComponent("A.ARW"), name: "A.ARW", size: 1,
                                                    dateModified: Date(), exifData: nil, afFocusNormalized: nil)]
        let manager = ExecuteCopyFiles(
            configuration: SynchronizeConfiguration(), rating: 0, copyKeepers: false,
            catalogController: viewModel.catalogController, includeListDirectory: directory, bookmarkStore: bookmarkStore,
        )

        let result = manager.startCopyFiles()

        guard case .failure(.sourceFilesMissing) = result else {
            Issue.record("Expected sourceFilesMissing, got \(result)")
            return
        }
        #expect(manager.includeListURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test
    func `obsolete source bookmark cannot override the selected catalog`() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldCatalog = directory.appendingPathComponent("Old", isDirectory: true)
        let currentCatalog = directory.appendingPathComponent("Current", isDirectory: true)
        for catalog in [oldCatalog, currentCatalog] {
            try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
            try Data(catalog.lastPathComponent.utf8).write(to: catalog.appendingPathComponent("A.ARW"))
        }
        let suite = "RawCullCopySource-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmark = try oldCatalog.bookmarkData(options: .withSecurityScope)
        defaults.set(bookmark, forKey: "sourceBookmark")
        let selectedCatalogBookmark = try currentCatalog.bookmarkData(options: .withSecurityScope)
        var stale = false
        let resolved = try URL(resolvingBookmarkData: selectedCatalogBookmark, options: .withSecurityScope,
                               bookmarkDataIsStale: &stale)
        #expect(resolved.standardizedFileURL == currentCatalog.standardizedFileURL)

        let viewModel = makeRawCullViewModel()
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "Current", url: resolved)
        viewModel.catalog.filteredFiles = [FileItem(url: currentCatalog.appendingPathComponent("A.ARW"),
                                                    name: "A.ARW", size: 1, dateModified: Date(),
                                                    exifData: nil, afFocusNormalized: nil)]
        let manager = ExecuteCopyFiles(
            configuration: SynchronizeConfiguration(), rating: 0, copyKeepers: false,
            catalogController: viewModel.catalogController, includeListDirectory: directory,
            bookmarkStore: CopyBookmarkStore(defaults: defaults),
        )
        guard case .failure(.destinationAccessFailed) = manager.startCopyFiles() else {
            Issue.record("The obsolete source bookmark must not override the selected catalog")
            return
        }
        #expect(manager.includeListURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["Current", "Old"])
    }

    @Test(.timeLimit(.minutes(1)))
    func `closing a running copy keeps folder access until rsync has ended`() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Source", isDirectory: true)
        let destination = directory.appendingPathComponent("Destination", isDirectory: true)
        let lists = directory.appendingPathComponent("Lists", isDirectory: true)
        for folder in [source, destination] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("raw".utf8).write(to: source.appendingPathComponent("A.ARW"))
        let suite = "RawCullCopyClose-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("bookmark".utf8), forKey: "destBookmark")
        var released = 0
        let bookmarkStore = CopyBookmarkStore(defaults: defaults, operations: CopyBookmarkOperations(
            makeBookmark: { _ in Data() },
            resolveBookmark: { _ in (destination, false) },
            startAccessing: { _ in true },
            stopAccessing: { _ in released += 1 },
        ))
        let viewModel = makeRawCullViewModel()
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "Source", url: source)
        viewModel.catalog.filteredFiles = [FileItem(url: source.appendingPathComponent("A.ARW"), name: "A.ARW", size: 3,
                                                    dateModified: Date(), exifData: nil, afFocusNormalized: nil)]
        var manager: ExecuteCopyFiles? = ExecuteCopyFiles(
            configuration: SynchronizeConfiguration(), rating: 0, copyKeepers: false,
            catalogController: viewModel.catalogController, includeListDirectory: lists, bookmarkStore: bookmarkStore,
        )
        guard case .success = manager?.startCopyFiles() else {
            Issue.record("Expected rsync to start")
            return
        }

        manager?.close()
        manager = nil
        #expect(released == 0)

        while released < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: lists.path).isEmpty)
    }

    private func makeManager(
        viewModel: RawCullViewModel,
        copyKeepers: Bool = true,
        includeListDirectory: URL? = nil,
    ) -> ExecuteCopyFiles {
        ExecuteCopyFiles(
            configuration: SynchronizeConfiguration(),
            dryrun: true,
            rating: 1,
            copyKeepers: copyKeepers,
            catalogController: viewModel.catalogController,
            includeListDirectory: includeListDirectory,
        )
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCullTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
