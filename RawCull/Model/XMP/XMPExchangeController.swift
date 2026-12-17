//
//  XMPExchangeController.swift
//  RawCull
//

import Foundation
import Observation
import OSLog
import XMPSidecarKit

/// Shown above the catalog when sidecars hold ratings RawCull has not seen.
struct XMPImportBanner: Equatable {
    let folder: URL
    let changed: Int
    let conflicts: Int
    let firstTime: Bool

    var message: String {
        let total = changed + conflicts
        let photos = total == 1 ? "1 photo has" : "\(total) photos have"
        if firstTime {
            return "\(photos) ratings in XMP sidecars."
        }
        return total == 1
            ? "\(photos) a new rating in its XMP sidecar."
            : "\(photos) new ratings in their XMP sidecars."
    }

    var detail: String {
        switch (changed, conflicts) {
        case (_, 0): "\(changed) can be imported."
        case (0, _): "\(conflicts) conflict with changes made here."
        default: "\(changed) can be imported; \(conflicts) conflict with changes made here."
        }
    }
}

enum XMPExchangeFailure: LocalizedError, Equatable {
    case noCatalog
    case catalogAccessDenied
    case ratingsNotWritable
    case ratingsNotSaved

    var errorDescription: String? {
        switch self {
        case .noCatalog:
            "No catalog is open."

        case .catalogAccessDenied:
            "RawCull could not access the catalog folder. Please reopen the catalog and try again."

        case .ratingsNotWritable:
            "Ratings cannot be changed until RawCull's saved culling data can be read."

        case .ratingsNotSaved:
            "The imported ratings could not be saved. They were not recorded as imported; import again after the save problem is fixed."
        }
    }
}

/// What writing sidecars before a copy found.
enum XMPCopyPreflight: Equatable {
    /// Sidecars were written (or nothing needed writing); the copy may start.
    case ready(written: Int)
    /// These files need a decision in Export first. Nothing was written.
    case needsExport([String])
    /// These sidecars could not be read or written, so they would be copied
    /// stale or not at all. The others were written.
    case writeFailed([XMPSidecarWriteFailure])
}

nonisolated struct XMPSidecarWriteFailure: Equatable, Sendable {
    let fileName: String
    let message: String
}

/// RawCull's side of XMPSidecarKit: the engine with its exchange state in the
/// app container, security-scoped access to the catalog folder while planning
/// and applying, the import check on catalog open, and storing imported
/// ratings in the culling store.
///
/// The engine is given plain URLs; this type holds the catalog's
/// security-scoped grant for the whole plan or apply.
@Observable @MainActor
final class XMPExchangeController {
    private(set) var banner: XMPImportBanner?
    private(set) var isCheckingSidecars = false

    @ObservationIgnored let engine: XMPExchangeEngine
    @ObservationIgnored private let stateStore: JSONFileExchangeStateStore
    @ObservationIgnored private let catalog: CatalogWorkspace
    @ObservationIgnored private let ratings: RatingsModel
    @ObservationIgnored private let culling: CullingController
    @ObservationIgnored private let catalogLifecycle: CatalogLifecycleCoordinator
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    /// `~/Library/Containers/no.blogspot.RawCull/Data/Library/Application Support/RawCull/xmp-exchange.json`
    /// when sandboxed. Kept apart from the saved culling data.
    nonisolated static var exchangeStateURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appending(path: "RawCull", directoryHint: .isDirectory)
            .appending(path: "xmp-exchange.json")
    }

    init(
        catalog: CatalogWorkspace,
        ratings: RatingsModel,
        culling: CullingController,
        catalogLifecycle: CatalogLifecycleCoordinator,
        stateURL: URL = XMPExchangeController.exchangeStateURL,
    ) {
        self.catalog = catalog
        self.ratings = ratings
        self.culling = culling
        self.catalogLifecycle = catalogLifecycle
        let store = JSONFileExchangeStateStore(fileURL: stateURL)
        stateStore = store
        engine = XMPExchangeEngine(naming: .replaceExtension, store: store)
    }

    /// The open catalog's folder: the key of its ratings and its exchange state.
    var catalogFolder: URL? {
        catalog.selectedSource?.url
    }

    /// Every RAW file in the catalog, by name, with its current rating.
    func items() -> [XMPExchangeItem] {
        let names = catalog.files
            .map(\.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return XMPExchangeAdapter.items(fileNames: names, ratings: ratings.ratingCache)
    }

    // MARK: - Security-scoped access

    /// The catalog's grant: the one the open catalog holds, or a new one.
    /// Keep it alive for as long as the engine reads or writes the folder.
    private func access(_ folder: URL) throws -> RawCullCatalogGrant {
        guard let grant = catalogLifecycle.retainSecurityScopedAccess(for: folder) else {
            throw XMPExchangeFailure.catalogAccessDenied
        }
        return grant
    }

    // MARK: - Plan and apply

    func plan(
        _ direction: XMPExchangeDirection,
        folder: URL,
        progress: XMPProgressHandler? = nil,
    ) async throws -> XMPExchangePlan {
        let grant = try access(folder)
        defer { withExtendedLifetime(grant) {} }
        let items = items()
        return switch direction {
        case .export: try await engine.planExport(folder: folder, items: items, progress: progress)
        case .import: try await engine.planImport(folder: folder, items: items, progress: progress)
        }
    }

    func apply(
        _ plan: XMPExchangePlan,
        resolutions: [String: ConflictResolution],
        progress: XMPProgressHandler? = nil,
    ) async throws -> XMPApplyOutcome {
        let grant = try access(plan.folder)
        defer { withExtendedLifetime(grant) {} }
        return await engine.apply(plan, resolutions: resolutions, progress: progress)
    }

    /// Stores imported values (and "keep sidecar" choices on export) in the
    /// culling store, saves it, and only then records them in the exchange
    /// state. Returns how many ratings were stored.
    @discardableResult
    func storeImported(_ results: [XMPApplyResult], plan: XMPExchangePlan, catalog folder: URL) async throws -> Int {
        let states = XMPExchangeAdapter.ratingStates(from: results)
        guard !states.isEmpty else { return 0 }
        let cullingModel = ratings.cullingModel
        guard await cullingModel.ensureLoaded(), cullingModel.persistenceLoadFailure == nil else {
            throw XMPExchangeFailure.ratingsNotWritable
        }
        cullingModel.applyRatingStates(states, in: folder)
        if catalog.selectedSource?.url == folder {
            culling.refreshCullingDerivedState()
        }
        guard await cullingModel.flushPersistence() else {
            throw XMPExchangeFailure.ratingsNotSaved
        }
        try await engine.recordImported(results, in: plan)
        return states.count
    }

    // MARK: - Copy

    /// Writes changed ratings for `fileNames` before they are copied. Only
    /// creates and updates run without asking; a conflict or a newer sidecar
    /// stops it before anything is written.
    func writeSidecarsBeforeCopy(fileNames: [String], folder: URL) async throws -> XMPCopyPreflight {
        let grant = try access(folder)
        defer { withExtendedLifetime(grant) {} }
        let plan = try await engine.planExport(
            folder: folder,
            items: XMPExchangeAdapter.items(fileNames: fileNames, ratings: ratings.ratingCache),
        )
        let blocking = XMPExchangeAdapter.blockingCopy(plan)
        guard blocking.isEmpty else { return .needsExport(blocking) }
        let outcome = await engine.apply(plan)
        // Stopped between files: never copy a half-exported selection.
        if outcome.wasCancelled {
            throw CancellationError()
        }
        if let stateError = outcome.stateError {
            Logger.process.warning("XMP: exchange state not saved before copy: \(stateError.localizedDescription)")
        }
        let failures = XMPExchangeAdapter.writeFailures(in: outcome.results)
        guard failures.isEmpty else { return .writeFailed(failures) }
        return .ready(written: outcome.results.count { $0.outcome == .written })
    }

    /// Names of the sidecars that exist for `fileNames`, for the copy list.
    /// The caller holds access to `folder`.
    nonisolated func existingSidecarNames(for fileNames: [String], in folder: URL) -> [String] {
        engine.existingSidecarNames(for: fileNames, in: folder)
    }

    // MARK: - Import check on catalog open

    /// Plans an import in the background and shows the banner when sidecars
    /// hold ratings to import or in conflict. Applies nothing.
    func checkSidecars(in folder: URL) {
        checkTask?.cancel()
        banner = nil
        checkTask = Task { [weak self] in
            await self?.runCheck(folder)
        }
    }

    func dismissBanner() {
        banner = nil
    }

    private func runCheck(_ folder: URL) async {
        guard catalogFolder == folder else { return }
        isCheckingSidecars = true
        defer { isCheckingSidecars = false }
        do {
            let plan = try await plan(.import, folder: folder)
            let changed = plan.entries.count {
                if case .importRating = $0.action {
                    true
                } else {
                    false
                }
            }
            let conflicts = plan.conflicts.count
            let recorded = try await stateStore.load(folder: folder).records.isEmpty == false
            guard !Task.isCancelled, catalogFolder == folder else { return }
            banner = changed + conflicts > 0
                ? XMPImportBanner(folder: folder, changed: changed, conflicts: conflicts, firstTime: !recorded)
                : nil
        } catch is CancellationError {
            return
        } catch {
            Logger.process.warning("XMP: sidecar check failed: \(error.localizedDescription)")
        }
    }
}
