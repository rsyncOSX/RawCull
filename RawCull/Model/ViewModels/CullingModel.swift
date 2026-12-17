import Foundation
import Observation
import OSLog
import RawCullCore

struct CullingScoringResult {
    let fileName: String
    let score: Float
    let saliencySubject: String?
    let scoringSignature: SharpnessScoringSignature?
    let fileSize: Int64?
    let modificationDate: Date?
    let afPointScore: Float?

    init(
        fileName: String,
        score: Float,
        saliencySubject: String?,
        scoringSignature: SharpnessScoringSignature? = nil,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil,
        afPointScore: Float? = nil,
    ) {
        self.fileName = fileName
        self.score = score
        self.saliencySubject = saliencySubject
        self.scoringSignature = scoringSignature
        self.fileSize = fileSize
        self.modificationDate = modificationDate
        self.afPointScore = afPointScore
    }
}

@Observable @MainActor
final class CullingModel {
    enum LoadState { case unloaded, loading, ready, failed }
    private(set) var loadState: LoadState
    @ObservationIgnored private var loadTask: Task<Bool, Never>?

    private(set) var savedFiles = [SavedFiles]()
    private(set) var persistenceError: String?
    var isTerminationPending = false
    private(set) var persistenceLoadFailure: SavedFilesReadFailure?
    /// Whether a failed load left a readable backup to restore.
    private(set) var hasRestorableBackup = false
    private(set) var hasUnsavedChanges = false

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let saveDelayNanoseconds: UInt64
    @ObservationIgnored private let saveHandler: @Sendable ([SavedFiles]) async throws -> Void
    @ObservationIgnored private let loadHandler: @MainActor () async -> SavedFilesReadResult
    @ObservationIgnored private var persistenceRevision: UInt64 = 0

    /// Live stores start unread and cannot accept mutations until initialization.
    convenience init() {
        self.init(
            saveHandler: { try await WriteSavedFilesJSON.write($0) },
            loadHandler: { await ReadSavedFilesJSON().readInBackground() },
        )
    }

    /// An injected writer without a loader represents an explicitly empty store.
    /// Tests and in-memory sessions never fall back to production storage.
    init(
        saveDelayNanoseconds: UInt64 = 350_000_000,
        saveHandler: @escaping @Sendable ([SavedFiles]) async throws -> Void,
        loadHandler: (@MainActor () async -> SavedFilesReadResult)? = nil,
    ) {
        self.saveDelayNanoseconds = saveDelayNanoseconds
        self.saveHandler = saveHandler
        self.loadHandler = loadHandler ?? { .loaded([]) }
        loadState = loadHandler == nil ? .ready : .unloaded
    }

    @discardableResult
    func ensureLoaded() async -> Bool {
        if loadState == .failed {
            return false
        }
        return await loadSavedFiles()
    }

    @discardableResult
    func loadSavedFiles() async -> Bool {
        if loadState == .ready {
            return true
        }
        if let loadTask {
            return await loadTask.value
        }
        loadState = .loading
        let task = Task {
            let result = await loadHandler()
            switch result {
            case .missing:
                savedFiles = []

            case let .loaded(loadedFiles):
                savedFiles = loadedFiles

            case let .failed(failure):
                hasRestorableBackup = await ReadSavedFilesJSON.readBackup(of: failure.url) != nil
                loadTask = nil
                loadState = .failed
                persistenceLoadFailure = failure
                persistenceError = "RawCull could not read saved culling data at \(failure.url.path). The file has been preserved and automatic changes are blocked. \(failure.message)"
                return false
            }
            loadTask = nil
            loadState = .ready
            persistenceLoadFailure = nil
            persistenceError = nil
            hasRestorableBackup = false
            return true
        }
        loadTask = task
        return await task.value
    }

    func resetSavedFiles(in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.resetSavedFiles()")
        guard canMutate else { return }
        if let index = savedFiles.firstIndex(where: { $0.catalog == catalog }) {
            savedFiles[index].filerecords = []
            savedFiles[index].burstWinnerOverrides = []
            savedFiles[index].burstReviewStates = []
            savedFiles[index].nextStep = nil
            scheduleSave()
        }
    }

    func resetAllSavedFiles() {
        Logger.process.debugMessageOnly("CullingModel.resetAllSavedFiles()")
        guard canMutate else { return }
        savedFiles.removeAll()
        scheduleSave()
    }

    func explicitRatingCount(in catalog: URL) -> Int {
        savedFiles
            .first(where: { $0.catalog == catalog })?
            .filerecords?
            .lazy
            .filter { $0.rating != nil }
            .count ?? 0
    }

    func isUnrated(photo: String, in catalog: URL) -> Bool {
        rating(for: photo, in: catalog) == nil
    }

    func rating(for photo: String, in catalog: URL) -> Int? {
        savedFiles
            .first(where: { $0.catalog == catalog })?
            .filerecords?
            .first(where: { $0.fileName == photo })?
            .rating
    }

    func updateRating(fileName: String, rating: Int, in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.updateRating()")
        updateRatings(fileNames: [fileName], rating: rating, in: catalog)
    }

    func updateRatings(fileNames: [String], rating: Int, in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.updateRatings()")
        guard canMutate, !fileNames.isEmpty else { return }
        let date = Date().en_string_from_date()
        let catalogIndex = ensureCatalog(catalog, dateStart: date)

        for fileName in fileNames {
            upsertRecord(
                catalogIndex: catalogIndex,
                fileName: fileName,
                dateTagged: date,
                rating: rating,
            )
        }
        scheduleSave()
    }

    func applyRatings(_ ratingsByFileName: [String: Int], in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.applyRatings()")
        guard canMutate, !ratingsByFileName.isEmpty else { return }
        let date = Date().en_string_from_date()
        let catalogIndex = ensureCatalog(catalog, dateStart: date)

        for (fileName, rating) in ratingsByFileName {
            upsertRecord(
                catalogIndex: catalogIndex,
                fileName: fileName,
                dateTagged: date,
                rating: rating,
            )
        }
        scheduleSave()
    }

    func applyRatingStates(_ ratingsByFileName: [String: Int?], in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.applyRatingStates()")
        guard canMutate, !ratingsByFileName.isEmpty else { return }
        let date = Date().en_string_from_date()
        let catalogIndex = ensureCatalog(catalog, dateStart: date)

        for (fileName, rating) in ratingsByFileName {
            if let recordIndex = savedFiles[catalogIndex].filerecords?
                .firstIndex(where: { $0.fileName == fileName })
            {
                savedFiles[catalogIndex].filerecords?[recordIndex].rating = rating
                savedFiles[catalogIndex].filerecords?[recordIndex].dateTagged = rating == nil ? nil : date
            } else if let rating {
                upsertRecord(
                    catalogIndex: catalogIndex,
                    fileName: fileName,
                    dateTagged: date,
                    rating: rating,
                )
            }
        }
        scheduleSave()
    }

    func mergeScoringResults(_ results: [CullingScoringResult], in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.mergeScoringResults()")
        guard canMutate, !results.isEmpty else { return }
        let date = Date().en_string_from_date()
        let catalogIndex = ensureCatalog(catalog, dateStart: date)

        for result in results {
            upsertRecord(
                catalogIndex: catalogIndex,
                fileName: result.fileName,
                sharpnessScore: result.score,
                afPointSharpnessScore: result.afPointScore,
                saliencySubject: result.saliencySubject,
                updateSaliencySubject: true,
                scoringSignature: result.scoringSignature,
                scoringFileSize: result.fileSize,
                scoringModificationDate: result.modificationDate,
            )
        }
        scheduleSave()
    }

    func upsertBurstWinnerOverride(_ override: BurstWinnerOverride, in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.upsertBurstWinnerOverride()")
        guard canMutate else { return }
        let date = Date().en_string_from_date()
        let catalogIndex = ensureCatalog(catalog, dateStart: date)
        let normalizedOverride = BurstWinnerOverride(
            id: override.id,
            winnerFileName: override.winnerFileName,
            memberFileNames: Self.canonicalMemberNames(override.memberFileNames),
        )
        let newMembership = normalizedOverride.memberFileNames

        if savedFiles[catalogIndex].burstWinnerOverrides == nil {
            savedFiles[catalogIndex].burstWinnerOverrides = []
        }

        savedFiles[catalogIndex].burstWinnerOverrides?.removeAll { existing in
            Self.canonicalMemberNames(existing.memberFileNames) == newMembership
        }
        savedFiles[catalogIndex].burstWinnerOverrides?.append(normalizedOverride)
        scheduleSave()
    }

    func burstWinnerOverrides(in catalog: URL) -> [BurstWinnerOverride] {
        guard let index = savedFiles.firstIndex(where: { $0.catalog == catalog }) else { return [] }
        return savedFiles[index].burstWinnerOverrides ?? []
    }

    func overrideWinner(for groupFiles: [FileItem], in catalog: URL) -> BurstWinnerOverride? {
        let groupNames = Self.canonicalMemberNames(groupFiles.map(\.name))
        return burstWinnerOverrides(in: catalog)
            .last {
                Self.canonicalMemberNames($0.memberFileNames) == groupNames &&
                    groupNames.contains($0.winnerFileName)
            }
    }

    func pruneStaleBurstOverrides(validFileNames: Set<String>, in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.pruneStaleBurstOverrides()")
        guard canMutate, let index = savedFiles.firstIndex(where: { $0.catalog == catalog }) else { return }
        let original = savedFiles[index].burstWinnerOverrides ?? []
        let pruned = original.filter {
            validFileNames.contains($0.winnerFileName) &&
                !$0.memberFileNames.isEmpty &&
                $0.memberFileNames.allSatisfy { validFileNames.contains($0) }
        }
        guard pruned.count != original.count else { return }
        savedFiles[index].burstWinnerOverrides = pruned
        scheduleSave()
    }

    // MARK: - Burst review marks

    /// The saved marks of a catalog, or nil when none were ever saved here.
    func burstReviewStates(in catalog: URL) -> [BurstReviewStateSnapshot]? {
        savedFiles.first(where: { $0.catalog == catalog })?.burstReviewStates
    }

    /// Set the marks of the given bursts; `.none` removes one. Marks of bursts not in
    /// `states` are kept, so they return when the grouping that made them does.
    func updateBurstReviewStates(_ states: [BurstGroupSignature: BurstReviewState], in catalog: URL) {
        Logger.process.debugMessageOnly("CullingModel.updateBurstReviewStates()")
        guard canMutate else { return }
        let saved = burstReviewStates(in: catalog)
        let previous = BurstReviewStateMapping.savedStates(saved ?? [])
        let updated = previous.merging(states) { _, new in new }.filter { $0.value != .none }
        guard updated != previous else { return }

        let index = ensureCatalog(catalog, dateStart: Date().en_string_from_date())
        savedFiles[index].burstReviewStates = updated
            .map { BurstReviewStateSnapshot(signature: $0.key, state: $0.value) }
            .sorted { $0.signature.memberKeys.lexicographicallyPrecedes($1.signature.memberKeys) }
        scheduleSave()
    }

    /// Move marks that only exist in the burst cache here, before the cache is deleted.
    /// Returns false when they could not be saved, so the caller keeps the cache.
    func importBurstReviewStates(from cache: BurstAnalysisCache) async -> Bool {
        let cached = await cache.savedReviewStates()
        guard !cached.isEmpty else { return true }
        guard await ensureLoaded() else { return false }
        for entry in cached {
            let catalog = savedFiles.compactMap(\.catalog).first { $0.path == entry.catalogPath }
                ?? URL(fileURLWithPath: entry.catalogPath, isDirectory: true)
            guard burstReviewStates(in: catalog) == nil else { continue }
            updateBurstReviewStates(BurstReviewStateMapping.savedStates(entry.states), in: catalog)
        }
        return await flushPersistence()
    }

    // MARK: - Next step

    func nextStepRecord(in catalog: URL) -> NextStepRecord {
        savedFiles.first(where: { $0.catalog == catalog })?.nextStep ?? NextStepRecord()
    }

    func updateNextStepRecord(in catalog: URL, _ change: (inout NextStepRecord) -> Void) {
        Logger.process.debugMessageOnly("CullingModel.updateNextStepRecord()")
        guard canMutate else { return }
        let previous = nextStepRecord(in: catalog)
        var record = previous
        change(&record)
        guard record != previous else { return }
        let index = ensureCatalog(catalog, dateStart: Date().en_string_from_date())
        savedFiles[index].nextStep = record
        scheduleSave()
    }

    /// Records a finished copy. A dry run copies nothing, so it doesn't count.
    func recordCopy(_ result: CopyDataResult, names: [String], reviewEnded: Bool, in catalog: URL) {
        guard result.outcome == .success, !result.operation.dryRun else { return }
        let destination = result.operation.destinationURL
        updateNextStepRecord(in: catalog) { record in
            let earlier = record.copyDestination == destination ? record.copiedFileNames ?? [] : []
            record.copiedFileNames = Set(earlier).union(names).sorted()
            record.copyDestination = destination
            record.copiedBeforeReviewEnded = !reviewEnded
        }
    }

    nonisolated static func canonicalMemberNames(_ names: [String]) -> [String] {
        names
            .filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func scheduleSave() {
        Logger.process.debugMessageOnly("CullingModel.scheduleSave()")
        persistenceRevision &+= 1
        let snapshot = savedFiles
        let revision = persistenceRevision
        let delay = saveDelayNanoseconds

        saveTask?.cancel()
        hasUnsavedChanges = true
        guard persistenceLoadFailure == nil else { return }
        saveTask = Task {
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            _ = await persist(snapshot, revision: revision)
        }
    }

    @discardableResult
    func retryPersistence() async -> Bool {
        Logger.process.debugMessageOnly("CullingModel.retryPersistence()")
        if loadState != .ready {
            return await loadSavedFiles()
        }
        saveTask?.cancel()
        saveTask = nil
        return await persist(savedFiles, revision: persistenceRevision)
    }

    @discardableResult
    func flushPersistence() async -> Bool {
        Logger.process.debugMessageOnly("CullingModel.flushPersistence()")
        guard await ensureLoaded() else { return false }
        guard hasUnsavedChanges else { return true }
        saveTask?.cancel()
        saveTask = nil
        return await persist(savedFiles, revision: persistenceRevision)
    }

    @discardableResult
    func archiveCorruptStoreAndReset() async -> Bool {
        Logger.process.debugMessageOnly("CullingModel.archiveCorruptStoreAndReset()")
        guard let failure = persistenceLoadFailure else { return true }
        do {
            // Saving the empty store deletes the backup, so keep a copy first.
            try ReadSavedFilesJSON.archiveBackup(of: failure.url)
            return try await replaceDamagedStore(at: failure.url, with: [])
        } catch {
            persistenceError = "RawCull could not preserve the damaged saved-data file. \(error.localizedDescription)"
            return false
        }
    }

    /// Archives the damaged store and goes on with the previous saved version.
    @discardableResult
    func archiveCorruptStoreAndRestoreBackup() async -> Bool {
        Logger.process.debugMessageOnly("CullingModel.archiveCorruptStoreAndRestoreBackup()")
        guard let failure = persistenceLoadFailure else { return true }
        guard let backup = await ReadSavedFilesJSON.readBackup(of: failure.url) else {
            hasRestorableBackup = false
            persistenceError = "RawCull could not read the backup of the saved culling data. Nothing was changed."
            return false
        }
        // Another recovery may have finished while the backup was read.
        guard persistenceLoadFailure == failure else { return persistenceLoadFailure == nil }
        do {
            return try await replaceDamagedStore(at: failure.url, with: backup)
        } catch {
            persistenceError = "RawCull could not preserve the damaged saved-data file. \(error.localizedDescription)"
            return false
        }
    }

    private func replaceDamagedStore(at url: URL, with replacement: [SavedFiles]) async throws -> Bool {
        _ = try ReadSavedFilesJSON.archiveCorruptStore(at: url)
        savedFiles = replacement
        loadState = .ready
        persistenceLoadFailure = nil
        persistenceError = nil
        hasRestorableBackup = false
        persistenceRevision &+= 1
        hasUnsavedChanges = true
        return await persist(savedFiles, revision: persistenceRevision)
    }

    func hasExplicitRatings(in catalog: URL) -> Bool {
        savedFiles
            .first(where: { $0.catalog == catalog })?
            .filerecords?
            .contains(where: { $0.rating != nil }) ?? false
    }

    private func persist(_ snapshot: [SavedFiles], revision: UInt64) async -> Bool {
        Logger.process.debugMessageOnly("CullingModel.persist()")
        do {
            try await saveHandler(snapshot)
            if revision == persistenceRevision {
                hasUnsavedChanges = false
                persistenceError = nil
            }
            return true
        } catch {
            hasUnsavedChanges = true
            persistenceError = error.localizedDescription
            Logger.process.errorMessageOnly("CullingModel: failed to persist saved files: \(error)")
            return false
        }
    }

    private var canMutate: Bool {
        loadState == .ready && persistenceLoadFailure == nil
    }

    private func ensureCatalog(_ catalog: URL, dateStart: String?) -> Int {
        if let index = savedFiles.firstIndex(where: { $0.catalog == catalog }) {
            if savedFiles[index].filerecords == nil {
                savedFiles[index].filerecords = []
            }
            return index
        }

        savedFiles.append(SavedFiles(
            catalog: catalog,
            dateStart: dateStart,
            filerecord: FileRecord(fileName: nil, dateTagged: nil, dateCopied: nil, rating: nil),
        ))
        let index = savedFiles.index(before: savedFiles.endIndex)
        savedFiles[index].filerecords = []
        return index
    }

    private func upsertRecord(
        catalogIndex: Int,
        fileName: String,
        dateTagged: String? = nil,
        rating: Int? = nil,
        sharpnessScore: Float? = nil,
        afPointSharpnessScore: Float? = nil,
        saliencySubject: String? = nil,
        updateSaliencySubject: Bool = false,
        scoringSignature: SharpnessScoringSignature? = nil,
        scoringFileSize: Int64? = nil,
        scoringModificationDate: Date? = nil,
    ) {
        if let recordIndex = savedFiles[catalogIndex].filerecords?.firstIndex(where: { $0.fileName == fileName }) {
            if let rating {
                savedFiles[catalogIndex].filerecords?[recordIndex].rating = rating
                savedFiles[catalogIndex].filerecords?[recordIndex].dateTagged = dateTagged
            }
            if let sharpnessScore {
                savedFiles[catalogIndex].filerecords?[recordIndex].sharpnessScore = sharpnessScore
                savedFiles[catalogIndex].filerecords?[recordIndex].afPointSharpnessScore = afPointSharpnessScore
            }
            if updateSaliencySubject {
                savedFiles[catalogIndex].filerecords?[recordIndex].saliencySubject = saliencySubject
            }
            if let scoringSignature {
                savedFiles[catalogIndex].filerecords?[recordIndex].sharpnessScoringSignature = scoringSignature
                savedFiles[catalogIndex].filerecords?[recordIndex].sharpnessFileSize = scoringFileSize
                savedFiles[catalogIndex].filerecords?[recordIndex].sharpnessModificationDate = scoringModificationDate
            }
            return
        }

        savedFiles[catalogIndex].filerecords?.append(FileRecord(
            fileName: fileName,
            dateTagged: dateTagged,
            dateCopied: nil,
            rating: rating,
            sharpnessScore: sharpnessScore,
            afPointSharpnessScore: afPointSharpnessScore,
            saliencySubject: saliencySubject,
            sharpnessScoringSignature: scoringSignature,
            sharpnessFileSize: scoringFileSize,
            sharpnessModificationDate: scoringModificationDate,
        ))
    }
}
