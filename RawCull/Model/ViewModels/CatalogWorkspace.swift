import Foundation
import Observation
import RawCullCore

/// Why the last catalog load produced no usable catalog.
enum CatalogLoadFailure {
    case folderAccess
    case noPhotos
}

/// The open catalog: its sources, files, the sorted and filtered projection the
/// views show, and the progress of scanning it.
///
/// `contentRevision` advances when `files` changes and `gridRevision` when
/// `filteredFiles` changes. Projections that depend on the catalog include them
/// in their cache keys.
@Observable @MainActor
final class CatalogWorkspace {
    var sources: [ARWSourceCatalog] = []
    var selectedSource: ARWSourceCatalog?
    @ObservationIgnored var pendingCatalogTransitionSource: ARWSourceCatalog?
    @ObservationIgnored var catalogLoadFailure: CatalogLoadFailure?

    var files: [FileItem] = [] {
        didSet {
            contentRevision &+= 1
            fileIndexByID = Dictionary(
                files.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first },
            )
        }
    }

    private(set) var contentRevision: UInt64 = 0
    @ObservationIgnored private var fileIndexByID: [FileItem.ID: Int] = [:]
    /// Index into `files` by standardized URL, built on first use after
    /// `files` changes (at `fileIndexByURLRevision`).
    @ObservationIgnored private var fileIndexByURL: [URL: Int] = [:]
    @ObservationIgnored private var fileIndexByURLRevision: UInt64?
    /// Filenames that appear more than once in `files`, built on first use
    /// after `files` changes (at `duplicateFileNamesRevision`).
    @ObservationIgnored private var duplicateFileNames: Set<String> = []
    @ObservationIgnored private var duplicateFileNamesRevision: UInt64?

    var filteredFiles: [FileItem] = [] {
        didSet { gridRevision &+= 1 }
    }

    private(set) var gridRevision: UInt64 = 0

    /// Full name-sorted/search-filtered catalog projection before rating,
    /// sharpness, and similarity filters are applied.
    @ObservationIgnored var catalogDisplayCandidates: [FileItem] = []

    var searchText = ""
    var sortOrder = FileItemSortDescriptor()
    @ObservationIgnored var sortGeneration: UInt64 = 0
    @ObservationIgnored var sortFiles: @MainActor (
        [FileItem], FileItemSortDescriptor, String,
    ) async -> [FileItem] = { files, order, text in
        await ScanFiles.sortFiles(files, by: order, searchText: text)
    }

    var isSorting = false

    /// Number of RAW files discovered by the active catalog scan. This is
    /// reset with the catalog working set and is the source of truth for the
    /// scanning progress label.
    var scanDiscoveredCount = 0
    @ObservationIgnored var metadataProgress: CatalogProgressCoalescer<Int>?
    @ObservationIgnored var thumbnailProgress: CatalogProgressCoalescer<CatalogThumbnailProgress>?
    var isCreatingThumbnails = false
    var scanning = true
    var currentScanAndCreateThumbnailsActor: ScanAndCreateThumbnails?
    var preloadTask: Task<Void, Never>?
    /// URLs whose thumbnails have already been preloaded — skip on revisit.
    @ObservationIgnored var processedURLs: Set<URL> = []

    /// Focus points created by exiftool, if available.
    var focusPoints: [FocusPointsModel]?

    /// Camera focus points recorded for the file with `id`, or nil when none.
    func focusPoints(forFileWithID id: FileItem.ID?) -> [FocusPoint]? {
        guard let imageName = file(withID: id)?.name else { return nil }
        let points = focusPoints?
            .filter { $0.sourceFile == imageName }
            .flatMap(\.focusPoints) ?? []
        return points.isEmpty ? nil : points
    }

    /// The catalog file with `id`. Reading it registers observation of `files`.
    func file(withID id: FileItem.ID?) -> FileItem? {
        guard let id else { return nil }
        // Read `files` so views that call this keep their dependency.
        let files = files
        guard let index = fileIndexByID[id], files.indices.contains(index), files[index].id == id else {
            return nil
        }
        return files[index]
    }

    /// The first catalog file at `url`, compared by standardized location.
    /// Reading it registers observation of `files`.
    ///
    /// Review screens call this while building their views. Scanning `files`
    /// would call `standardizedFileURL` (a `stat`) for every catalog file on
    /// each call, so the index is built once per change to `files`.
    func file(atStandardizedURL url: URL) -> FileItem? {
        // Read `files` so views that call this keep their dependency.
        let files = files
        if fileIndexByURLRevision != contentRevision {
            fileIndexByURL = Dictionary(
                files.enumerated().map { ($0.element.url.standardizedFileURL, $0.offset) },
                uniquingKeysWith: { first, _ in first },
            )
            fileIndexByURLRevision = contentRevision
        }
        guard !fileIndexByURL.isEmpty,
              let index = fileIndexByURL[url.standardizedFileURL], files.indices.contains(index)
        else { return nil }
        return files[index]
    }

    /// Whether more than one catalog file has `name`. Reading it registers
    /// observation of `files`.
    ///
    /// Review screens call this for each result while building their views, so
    /// the duplicates are found once per change to `files` instead of by
    /// scanning the catalog on every call.
    func hasDuplicateFileName(_ name: String) -> Bool {
        // Read `files` so views that call this keep their dependency.
        let files = files
        if duplicateFileNamesRevision != contentRevision {
            var seen = Set<String>(minimumCapacity: files.count)
            var duplicates = Set<String>()
            for file in files where !seen.insert(file.name).inserted {
                duplicates.insert(file.name)
            }
            duplicateFileNames = duplicates
            duplicateFileNamesRevision = contentRevision
        }
        return duplicateFileNames.contains(name)
    }
}
