import CoreGraphics
import Foundation
import ImageIO
import Observation
import OSLog
import RawParserKit

nonisolated struct CombinedReviewResult: Sendable {
    let file: ReviewFileSnapshot
    var preset: ReviewPreset = .full
    var source: ReviewSourceRecord?
    var overview: CombinedReviewOverview?
    var subjects: [ReviewSubjectRecord] = []
    var regions: [ReviewRegionRecord] = []
    var omissions: [ReviewRegionOmission] = []
    var observations: [ReviewObservation] = []
    var measurements: [ReviewMeasurement] = []
    var clip: [String: CombinedReviewCLIPResult] = [:]
    var report: ReviewImageReport?
    var limitations: [ReviewLimitation] = []
    var failures: [String: String] = [:]
    var evidenceOnlySummary: ReviewEvidenceOnlySummary?
    var overviewInputReference: String?
}

@Observable @MainActor
final class CombinedReviewFeature {
    static let stageVersions = ReviewPipelineContract.stageVersions
    var criteria = "Describe composition, exposure, subject visibility and technical detail."
    var preset: ReviewPreset = .focusCheck
    /// Set at launch when this Mac has too little memory for the Qwen presets.
    var qwenUnavailableReason: String? {
        didSet {
            if qwenUnavailableReason != nil, preset.requiredModels.contains("qwen") {
                preset = .focusCheck
            }
        }
    }

    /// Shown with Describe and Full on Macs with less than 32 GB.
    var qwenMemoryNotice: String?
    var depth: ReviewDepth = .standard
    var sourcePreference: ReviewSourcePreference = .highQualityPreview
    var retainInputs = true
    var retainRejectedResponses = false
    var userRegion: CGRect?
    private(set) var isRunning = false
    private(set) var isCheckingParameters = false
    private(set) var sourceAvailability: ReviewSourceAvailability?
    private(set) var resumeDisabledReason: String? = "Checking saved settings…"
    private(set) var parameterStatus = "Select 1–8 images to check available settings."
    @ObservationIgnored private var parameterRevision = 0
    private var checkedSelection: [ReviewSelectedFile] = []

    /// Why the chosen preset can't run on this Mac, or nil.
    var presetStatus: String? {
        preset.usedModels.contains("qwen") ? qwenUnavailableReason : nil
    }

    var criteriaStatus: String? {
        let goal = criteria.trimmingCharacters(in: .whitespacesAndNewlines)
        if goal.isEmpty {
            return "Start disabled: enter review criteria."
        }
        if goal.utf8.count > 512 {
            return "Start disabled: review criteria must fit within 512 UTF-8 bytes."
        }
        return nil
    }

    var canStartReview: Bool {
        !isRunning && !isCheckingParameters && criteriaStatus == nil && presetStatus == nil &&
            sourceAvailability.map { $0.reason(for: sourcePreference) == nil } == true
    }

    func canStartReview(for selected: [ReviewSelectedFile]) -> Bool {
        canStartReview && checkedSelection == selected
    }

    func prepareResumeParameters() async {
        guard !isRunning, let saved = manifest else { return }
        let id = saved.snapshot.id
        guard (try? ReviewPipelineContract.validate(saved.snapshot)) != nil else {
            resumeDisabledReason = "Saved mask/scorer semantics are incompatible. Historical evidence remains inspectable. Rerun with current settings."
            return
        }
        resumeDisabledReason = "Checking saved settings…"
        do {
            try await ReviewCatalogSession.revalidate(saved.snapshot.files)
            var availability = ReviewSourceAvailability()
            for file in saved.snapshot.files {
                let value = try await sourceLoader.availability(for: file.url)
                availability.previewDisabledReason = availability.previewDisabledReason ?? value.previewDisabledReason
                availability.rawDisabledReason = availability.rawDisabledReason ?? value.rawDisabledReason
            }
            guard !Task.isCancelled, manifest?.snapshot.id == id else { return }
            if let preference = ReviewSourcePreference(rawValue: saved.snapshot.sourcePreference) {
                resumeDisabledReason = availability.reason(for: preference).map { $0 + " Rerun with current settings instead." }
            } else {
                resumeDisabledReason = "The saved source setting is unsupported. Rerun with current settings."
            }
        } catch {
            guard manifest?.snapshot.id == id else { return }
            resumeDisabledReason = "The saved image changed or is unavailable. Rerun with current settings."
        }
    }

    func prepareParameters(_ selected: [ReviewSelectedFile]) async {
        guard !isRunning else { return }
        parameterRevision += 1
        let revision = parameterRevision
        sourceAvailability = nil
        checkedSelection = []
        guard !selected.isEmpty, selected.count <= 8 else {
            isCheckingParameters = false
            parameterStatus = "Review settings disabled: select 1–8 images. Larger selections require an expanded coverage plan and a separate run."
            return
        }
        isCheckingParameters = true
        parameterStatus = "Checking available image sources…"
        defer {
            if revision == parameterRevision {
                isCheckingParameters = false
            }
        }
        do {
            var availability = ReviewSourceAvailability()
            for file in selected {
                let value = try await sourceLoader.availability(for: file.url)
                availability.previewDisabledReason = availability.previewDisabledReason ?? value.previewDisabledReason
                availability.rawDisabledReason = availability.rawDisabledReason ?? value.rawDisabledReason
            }
            guard !Task.isCancelled, !isRunning, revision == parameterRevision else { return }
            sourceAvailability = availability
            checkedSelection = selected
            if availability.reason(for: sourcePreference) != nil {
                if availability.previewDisabledReason == nil {
                    sourcePreference = .highQualityPreview
                } else if availability.rawDisabledReason == nil {
                    sourcePreference = .rawDetail
                }
            }
            var messages: [String] = []
            if let reason = availability.rawDisabledReason {
                messages.append("RAW detail disabled: " + reason)
            }
            if let reason = availability.previewDisabledReason {
                messages.append("High-quality preview disabled: " + reason)
            }
            if availability.reason(for: sourcePreference) == nil {
                messages.append(sourcePreference == .rawDetail ? "RAW detail available." : "High-quality preview available.")
            } else {
                messages.append("Start disabled: no supported image source is available.")
            }
            parameterStatus = messages.isEmpty ? "All review settings available." : messages.joined(separator: " ")
        } catch {
            guard revision == parameterRevision else { return }
            parameterStatus = "Review settings disabled: the selected image could not be checked."
        }
    }

    var progress = "Ready"
    private(set) var failureMessage: String?
    var result: CombinedReviewResult? {
        didSet { resultsRevision &+= 1 }
    }

    var results: [CombinedReviewResult] = [] {
        didSet { resultsRevision &+= 1 }
    }

    /// Advances whenever `result` or `results` changes, so readers can cache
    /// values derived from `displayedResults` and still be notified of changes.
    private(set) var resultsRevision: UInt64 = 0
    var displayedResults: [CombinedReviewResult] {
        if let result, !results.contains(where: { $0.file.id == result.file.id }) {
            return results + [result]
        }
        return results
    }

    var selectionReport: ReviewSelectionReport?
    var comparisonInputReference: String?
    @ObservationIgnored var activeFile: ReviewFileSnapshot?
    @ObservationIgnored var cropAllowance = 0
    private(set) var savedHistory: [CombinedReviewRunV1] = []
    var taskHistory: [CombinedReviewRunV1] {
        let previous = savedHistory.filter { $0.snapshot.id != manifest?.snapshot.id }
        return manifest.map { [$0] + previous } ?? previous
    }

    var manifest: CombinedReviewRunV1?
    @ObservationIgnored let store: ReviewArtifactStore
    @ObservationIgnored let sourceLoader: any ReviewImageSourceLoading
    @ObservationIgnored let scorer: any SubjectMaskFocusScoring
    @ObservationIgnored let lease: CombinedReviewLease
    @ObservationIgnored let backendFactory: @MainActor () throws -> any CombinedReviewBackendServing
    @ObservationIgnored var beforeStart: (@MainActor () async -> Void)?
    @ObservationIgnored private var storageRevision = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var catalogSession: ReviewCatalogSession?

    init(store: ReviewArtifactStore = ReviewArtifactStore(), sourceLoader: any ReviewImageSourceLoading = ReviewImageSourceService(),
         scorer: any SubjectMaskFocusScoring = SubjectMaskFocusScorer(), lease: CombinedReviewLease = .shared,
         backendFactory: @escaping @MainActor () throws -> any CombinedReviewBackendServing) {
        self.store = store; self.sourceLoader = sourceLoader; self.scorer = scorer; self.lease = lease; self.backendFactory = backendFactory
    }

    func analyze(_ selected: [ReviewSelectedFile]) async {
        guard !isRunning else { return }
        await prepareParameters(selected)
        guard canStartReview(for: selected) else { return }
        let goal = criteria.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID()
        do {
            try lease.acquire(id)
            isRunning = true; failureMessage = nil; progress = "Checking source and models"
            lease.invalidateOwner = { [weak self] in self?.cancel() }
            let backend = try backendFactory()
            let selectedPreset = preset, selectedDepth = depth, selectedPreference = sourcePreference, retention = retainInputs
            let diagnosticRetention: ReviewDiagnosticRetention = retainRejectedResponses ? .boundedRejectedText : .compact
            let requestedRegion = selected.count == 1 ? userRegion : nil
            let worker = Task { [weak self] in
                guard let self else { return }
                defer { isRunning = false; task = nil; catalogSession = nil; lease.release(id) }
                do {
                    await beforeStart?()
                    await store.protectInputsOfNewRun()
                    let files = try await ReviewCatalogSession.freeze(selected)
                    catalogSession = ReviewCatalogSession(urls: files.map(\.url))
                    let models = try await backend.models(for: selectedPreset)
                    try Task.checkCancellation()
                    guard selectedPreset.requiredModels.isSubset(of: Set(models.keys)) else {
                        throw ReviewRunError.modelUnavailable
                    }
                    let snapshot = ReviewRunSnapshot(diagnosticRetention: diagnosticRetention, id: id, files: files, criteria: goal, depth: selectedDepth,
                                                     sourcePreference: selectedPreference.rawValue, retentionPolicy: retention ? .exactInputs : .compact,
                                                     renderVersion: ReviewPipelineContract.renderVersion, models: models,
                                                     stageVersions: Self.stageVersions,
                                                     responseTokens: 768, pipelineVersion: ReviewPipelineContract.version, created: Date(), expandedSelectionPlan: nil,
                                                     userRegions: requestedRegion.map { [.init(imageID: files[0].id, normalizedRect: $0, purpose: "User region; location only")] },
                                                     preset: selectedPreset)
                    try snapshot.validate()
                    if let previous = manifest {
                        savedHistory.removeAll { $0.snapshot.id == previous.snapshot.id }
                        savedHistory.insert(previous, at: 0)
                    }
                    result = nil; results = []; selectionReport = nil
                    manifest = try Self.initialManifest(snapshot)
                    try await store.saveManifest(currentManifest())
                    try await execute(backend)
                } catch is CancellationError { await persistCancellation(of: id); progress = "Cancelled — completed evidence retained" } catch { failureMessage = Self.message(for: error); progress = "Review stopped"; await persistCancellation(of: id) }
            }
            task = worker
            await worker.value
        } catch { isRunning = false; lease.release(id); failureMessage = String(describing: error) }
    }

    func restoreStoredRun() async {
        guard manifest == nil, !isRunning, !lease.isHeld else { return }
        let revision = storageRevision
        do {
            let history = try await store.historyManifests()
            let saved = try await store.latestManifest()
            guard revision == storageRevision, manifest == nil, !lease.isHeld else { return }
            savedHistory = history
            if let saved {
                manifest = saved
                progress = saved.cancelled ? "Saved run available to resume" : "Saved evidence available"
            }
        } catch { failureMessage = "Saved review unavailable: \(error)" }
    }

    func resume() async {
        guard !isRunning, let saved = manifest else { return }
        await prepareResumeParameters()
        guard !isRunning, resumeDisabledReason == nil, manifest?.snapshot.id == saved.snapshot.id else { return }
        let id = saved.snapshot.id
        do {
            try lease.acquire(id); isRunning = true; failureMessage = nil
            lease.invalidateOwner = { [weak self] in self?.cancel() }
            let backend = try backendFactory()
            let worker = Task { [weak self] in
                guard let self else { return }
                defer { isRunning = false; task = nil; catalogSession = nil; lease.release(id) }
                do {
                    await beforeStart?()
                    await store.protectInputsOfNewRun()
                    catalogSession = ReviewCatalogSession(urls: saved.snapshot.files.map(\.url))
                    try await ReviewCatalogSession.revalidate(saved.snapshot.files)
                    let models = try await backend.models(for: saved.snapshot.effectivePreset)
                    guard models == saved.snapshot.models else { throw ReviewRunError.incompatible }
                    try ReviewPipelineContract.validate(saved.snapshot)
                    try saved.validate()
                    let expected = try saved.expectedCompatibility()
                    let valid = await store.validArtifactKeys(for: saved)
                    var restored = saved; restored.restore(expected: expected, validArtifacts: valid, retryFailed: false)
                    manifest = restored
                    try await execute(backend)
                } catch is CancellationError { await persistCancellation(of: id); progress = "Cancelled — completed evidence retained" } catch { failureMessage = "Resume unavailable: \(Self.message(for: error))"; progress = "Resume stopped — rerun with current settings"; await persistCancellation(of: id) }
            }
            task = worker; await worker.value
        } catch { isRunning = false; lease.release(id); failureMessage = String(describing: error) }
    }

    func cancel() {
        task?.cancel()
        manifest?.cancel()
        progress = "Cancelling"
    }

    private static func message(for error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
    }

    func exactInput(_ key: String) async -> CGImage? {
        guard let bytes = try? await store.input(key) else { return nil }
        return await Self.decodeRetainedInput(bytes)
    }

    @concurrent private static func decodeRetainedInput(_ bytes: Data) async -> CGImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        // Retained inputs are orientation-normalized PNGs produced by pngData(for:).
        // Force raster decoding here instead of deferring decompression to UI rendering.
        let image = CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceShouldCache: true,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
        return Task.isCancelled ? nil : image
    }

    func clearAllReviews() async throws {
        guard !isRunning else { throw ReviewRunError.invalidTransition }
        let reservation = UUID()
        try lease.acquire(reservation)
        defer { lease.release(reservation) }
        storageRevision += 1
        try await store.clearAll()
        result = nil; results = []; selectionReport = nil; comparisonInputReference = nil
        manifest = nil
        savedHistory = []
        userRegion = nil
        failureMessage = nil
        progress = "Ready"
    }

    func rejectedResponse(_ key: String) async -> ReviewRejectedResponse? {
        try? await store.rejectedResponse(key)
    }

    /// Throws so the settings action can report a failed clear instead of
    /// looking successful.
    func clearRejectedResponses() async throws {
        try await store.clearRejectedResponses()
    }

    /// Throws so the settings action can report a failed clear instead of
    /// looking successful.
    func clearRetainedInputs() async throws {
        try await store.clearInputs()
    }

    func currentManifest() throws -> CombinedReviewRunV1 {
        guard let manifest else { throw ReviewRunError.invalidSnapshot }
        return manifest
    }

    /// Cancels only the run that stopped. A run can fail before its own manifest
    /// replaces the previous one; that finished run must not become "cancelled".
    func persistCancellation(of runID: UUID) async {
        guard manifest?.snapshot.id == runID else { return }
        manifest?.cancel()
        if let manifest {
            do {
                try await store.saveManifest(manifest)
            } catch {
                Logger.process.warning(
                    "CombinedReviewFeature: could not persist cancelled run: \(error.localizedDescription, privacy: .public)",
                )
            }
        }
    }

    static func workID(_ image: ReviewImageID, _ name: String) -> ReviewWorkID {
        .init(rawValue: image.rawValue + ":" + name)
    }
}
