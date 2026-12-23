//
//  SoftFrameCheck.swift
//  RawCull
//
//  Measures the frames of chosen bursts inside the subject's outline, and its head, and points out
//  the possibly soft ones. The results live beside the catalog's sharpness scores and burst cache,
//  and rank the checked bursts. No photo is rated, hidden or moved.
//

import Foundation
import Observation
import OSLog
import RawCullCore

@Observable @MainActor
final class SoftFrameCheck {
    enum Phase: Equatable {
        case idle
        case preparing
        case running
        case cancelling
        case finished
        case cancelled
        case failed(String)
    }

    /// One frame of a checked burst.
    struct Frame: Equatable {
        /// Share of the burst's sharpest checked frame, 0…1.
        let burstRelative: Float
        let region: SubjectOutlineMeasurement.Region
        /// Sharpness of the head on a fixed scale. Nil without a clear head.
        var headScore: Float?
        var subjectIsMissing = false
        var landing: FocusLanding?
        var headLanding: FocusLanding?

        var label: OutlineSharpnessLabel {
            OutlineSharpnessLabel(burstRelative: burstRelative, headScore: headScore, subjectIsMissing: subjectIsMissing)
        }
    }

    private nonisolated struct Result: Sendable {
        /// Nil when the photo has no readable preview.
        let measurement: SubjectOutlineMeasurement?
        let signature: SoftFrameCache.Signature?
    }

    /// A run over many bursts, started from Burst Groups. A run without one belongs to the
    /// burst on screen.
    struct Batch: Equatable {
        let scope: SoftFrameBatchScope
        /// The catalog and burst analysis the run was started for.
        let catalog: URL
        let generation: Int
    }

    private struct BurstsChanged: Error {}

    private(set) var phase: Phase = .idle
    /// Photos of the current or last run that have a result, including saved ones.
    private(set) var completedPhotos = 0
    private(set) var totalPhotos = 0

    /// Set when the current or last run covers many bursts.
    private(set) var batch: Batch?
    /// True while an AI assessment runs the check for its bursts. That run owns the lease,
    /// and only it can stop the check.
    private(set) var runsInsideAssessment = false
    /// When the last run of its own started; a run inside an AI assessment doesn't count.
    private(set) var lastOwnStart: ContinuousClock.Instant?
    /// The bursts of the current or last run.
    private var runBursts: [[FileItem]] = []
    private var runPhotoIDs: Set<FileItem.ID> = []
    /// Measured while checking; the first value is typical for an M3 Pro.
    private(set) var secondsPerPhoto = 4.0
    private var results: [FileItem.ID: Result] = [:] {
        didSet { resultsDidChange?() }
    }

    /// Called after every change to the results.
    @ObservationIgnored var resultsDidChange: (@MainActor () -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let access: SubjectOutlineAccess
    @ObservationIgnored private let cache: SoftFrameCache
    @ObservationIgnored private let lease: CombinedReviewLease

    init(access: SubjectOutlineAccess, cache: SoftFrameCache = SoftFrameCache(), lease: CombinedReviewLease = .shared) {
        self.access = access
        self.cache = cache
        self.lease = lease
    }

    var isRunning: Bool {
        switch phase {
        case .preparing, .running, .cancelling: true
        default: false
        }
    }

    /// True when SAM 3 is known to be missing. False while RawCull is still looking for it.
    var isModelMissing: Bool {
        access.isUnavailable()
    }

    /// The installed model, once it is known. Saved results can be restored from then on.
    var modelIdentity: String? {
        access.modelIdentity()
    }

    /// True while another AI task holds the shared lease.
    var isBlockedByOtherAIWork: Bool {
        lease.isHeld && !isRunning
    }

    /// Why the last run stopped, when it failed.
    var failureMessage: String? {
        if case let .failed(message) = phase { message } else { nil }
    }

    /// Whether the current or last run is about this burst.
    func covers(_ burst: [FileItem]) -> Bool {
        !burst.isEmpty && burst.allSatisfy { runPhotoIDs.contains($0.id) }
    }

    var totalBursts: Int {
        runBursts.count
    }

    /// Bursts of the current or last run with every frame checked.
    var completedBursts: Int {
        runBursts.count(where: isChecked)
    }

    /// Possibly soft frames found in the current or last run, and the number of bursts they are in.
    var possiblySoftCounts: (frames: Int, bursts: Int) {
        let counts = runBursts.map { burst in frames(in: burst).values.count { $0.label == .possiblySoft } }
        return (counts.reduce(0, +), counts.count { $0 > 0 })
    }

    /// Over the current or last run: frames whose focus point could be compared with an
    /// animal, those where it landed off it, and those on the animal but off its head.
    var focusLandingCounts: (compared: Int, offSubject: Int, offHeadOnly: Int) {
        let measurements = runBursts.joined().compactMap { results[$0.id]?.measurement }
        let compared = measurements.filter { $0.landing != nil && $0.landing != .noFocusPoint }
        return (
            compared.count,
            compared.count { $0.landing == .offSubject },
            compared.count { $0.landing == .onSubject && $0.headLanding == .offSubject },
        )
    }

    /// Photos in `bursts` that a run would have to measure.
    func photosToMeasure(in bursts: [[FileItem]]) -> Int {
        bursts.joined().count { results[$0.id]?.measurement == nil }
    }

    // MARK: Text

    /// The line the Burst checks panel shows about a run over many bursts.
    var statusText: String {
        switch phase {
        case .idle:
            return ""

        case .preparing:
            return String(localized: "Loading SAM 3…")

        case .running:
            return String(localized: "Checking burst \(min(completedBursts + 1, totalBursts)) of \(totalBursts)")

        case .cancelling:
            return String(localized: "Cancelling after the current frame…")

        case .finished:
            let soft = possiblySoftCounts
            let message = Self.completionMessage(bursts: totalBursts, softFrames: soft.frames, softBursts: soft.bursts)
            let focus = focusLandingCounts
            guard focus.compared > 0 else { return message }
            return message + " " + String(
                localized: "Focus points: \(focus.offSubject) of \(focus.compared) off the subject, \(focus.offHeadOnly) on the subject but off the head.",
            )

        case .cancelled:
            return String(localized: "Cancelled after \(completedBursts) of \(totalBursts) bursts. Measured frames are kept.")

        case let .failed(message):
            return message
        }
    }

    /// Says what was checked, what was found and where to see it.
    static func completionMessage(bursts: Int, softFrames: Int, softBursts: Int) -> String {
        let checked = bursts == 1
            ? String(localized: "Check completed for 1 burst.")
            : String(localized: "Check completed for \(bursts) bursts.")
        guard softFrames > 0 else {
            return checked + " " + String(localized: "No possibly soft frames were found.")
        }
        let frames = softFrames == 1 ? String(localized: "1 frame") : String(localized: "\(softFrames) frames")
        let found = softBursts == 1
            ? String(localized: "\(frames) in 1 burst may be soft.")
            : String(localized: "\(frames) in \(softBursts) bursts may be soft.")
        return [checked, found, String(localized: "Open a burst to see the marked frames.")].joined(separator: " ")
    }

    // MARK: Results

    /// True when every frame was measured or found unreadable, so frames can be compared.
    func isChecked(_ burst: [FileItem]) -> Bool {
        !burst.isEmpty && burst.allSatisfy { results[$0.id] != nil }
    }

    /// The measured frames of a checked burst. Empty until the whole burst is checked, and
    /// when fewer than two frames could be measured, because then there is nothing to compare.
    func frames(in burst: [FileItem]) -> [FileItem.ID: Frame] {
        guard isChecked(burst) else { return [:] }
        let measured = burst.compactMap { file in
            results[file.id]?.measurement.map { (id: file.id, measurement: $0) }
        }
        guard measured.count > 1, let best = measured.map(\.measurement.score).max(), best > 0 else { return [:] }
        return Dictionary(measured.map { id, measurement in
            (id, Frame(
                burstRelative: measurement.score / best, region: measurement.region,
                headScore: measurement.headScore, subjectIsMissing: measurement.subjectIsMissing,
                landing: measurement.landing, headLanding: measurement.headLanding,
            ))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The label of one checked frame, given its share of the burst's sharpest.
    func label(for id: FileItem.ID, burstRelative: Float) -> OutlineSharpnessLabel {
        let measurement = results[id]?.measurement
        return OutlineSharpnessLabel(
            burstRelative: burstRelative, headScore: measurement?.headScore,
            subjectIsMissing: measurement?.subjectIsMissing ?? false,
        )
    }

    /// Shows saved results for `files` and drops results whose photo or model has changed.
    /// Does nothing while the model hasn't been identified yet.
    func restore(_ files: [FileItem]) async {
        guard let model = access.modelIdentity() else { return }
        let saved = await Self.savedResults(for: files, model: model, cache: cache)
        var updated = results
        var changed = false
        for file in files {
            let found = saved[file.id], present = results[file.id]
            if found?.signature != present?.signature
                || (found?.measurement != nil && found?.measurement != present?.measurement) {
                updated[file.id] = found?.measurement == nil ? nil : found
                changed = changed || present != nil || found?.measurement != nil
            }
        }
        if changed {
            results = updated
        }
    }

    /// Every file gets an entry; its measurement is nil when there is no current record.
    @concurrent
    private nonisolated static func savedResults(
        for files: [FileItem], model: String, cache: SoftFrameCache,
    ) async -> [FileItem.ID: Result] {
        Dictionary(files.map { file in
            let signature = SoftFrameCache.Signature(url: file.url, model: model)
            return (file.id, Result(measurement: signature.flatMap { cache.load(for: file.url, signature: $0) }, signature: signature))
        }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Run

    /// Checks `bursts` in order, measuring only photos without a saved result.
    /// `isBusy` tells whether scoring, indexing or grouping is running. `isStillCurrent` is
    /// asked after every photo, so a new catalog or burst analysis stops the run.
    func start(
        _ bursts: [[FileItem]], batch: Batch? = nil, isBusy: Bool = false,
        isStillCurrent: @escaping @MainActor () -> Bool,
    ) {
        guard !isRunning else { return }
        let files = bursts.flatMap(\.self)
        guard !files.isEmpty else { return }
        self.batch = batch
        lastOwnStart = .now
        runBursts = bursts
        runPhotoIDs = Set(files.map(\.id))
        guard !access.isUnavailable() else {
            phase = .failed(Self.missingModelMessage)
            return
        }
        guard !isBusy else {
            phase = .failed(String(localized: "RawCull is still analyzing the catalog. Try again when it finishes."))
            return
        }
        let runID = UUID()
        do {
            try lease.acquire(runID)
        } catch {
            phase = .failed(String(localized: "Another AI task is running. Try again when it finishes."))
            return
        }
        lease.invalidateOwner = { [weak self] in self?.cancel() }
        phase = .preparing
        completedPhotos = 0
        totalPhotos = files.count

        let catalogAccess = RawCullCatalogAccess.shared.retainAccess(for: files.map(\.url))
        task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep], reason: "RawCull soft-frame check",
            )
            let outcome = await run(files, runID: runID, isStillCurrent: isStillCurrent)
            withExtendedLifetime(catalogAccess) {}
            ProcessInfo.processInfo.endActivity(activity)
            task = nil
            lease.release(runID)
            phase = outcome
        }
    }

    /// Checks `bursts` as the first step of the AI assessment `owner`, which already holds the
    /// lease. Runs in the caller's task, so cancelling the assessment stops the check.
    /// Returns the phase the check ended in.
    func checkForAssessment(
        _ bursts: [[FileItem]], batch: Batch?, owner: UUID,
        isStillCurrent: @escaping @MainActor () -> Bool,
    ) async -> Phase {
        guard !isRunning else { return .failed(String(localized: "Another burst is being checked.")) }
        let files = bursts.flatMap(\.self)
        guard !files.isEmpty else { return .finished }
        self.batch = batch
        lastOwnStart = nil
        runBursts = bursts
        runPhotoIDs = Set(files.map(\.id))
        guard !access.isUnavailable() else {
            phase = .failed(Self.missingModelMessage)
            return phase
        }
        runsInsideAssessment = true
        phase = .preparing
        completedPhotos = 0
        totalPhotos = files.count
        let catalogAccess = RawCullCatalogAccess.shared.retainAccess(for: files.map(\.url))
        let outcome = await run(files, runID: owner, isStillCurrent: isStillCurrent)
        withExtendedLifetime(catalogAccess) {}
        runsInsideAssessment = false
        phase = outcome
        return outcome
    }

    /// Stops after the current photo. Photos already measured stay saved.
    func cancel() {
        guard isRunning, let task else { return }
        phase = .cancelling
        task.cancel()
    }

    /// Stops a check of the burst on screen when that burst is left. A run over many bursts goes on.
    func cancelCheckOfBurstOnScreen() {
        guard batch == nil else { return }
        cancel()
    }

    /// Forgets every result and the last run. The saved records are deleted separately.
    func forgetResults() {
        guard !isRunning else { return }
        results = [:]
        batch = nil
        runBursts = []
        runPhotoIDs = []
        lastOwnStart = nil
        completedPhotos = 0
        totalPhotos = 0
        phase = .idle
    }

    /// Clears a finished, cancelled or failed status line.
    func dismissStatus() {
        guard !isRunning else { return }
        phase = .idle
    }

    /// Returns the phase the run ended in.
    private func run(_ files: [FileItem], runID: UUID, isStillCurrent: @escaping @MainActor () -> Bool) async -> Phase {
        // Asking for the finder can refresh the models, which stops whoever holds the lease.
        // This run asks for itself, so that refresh must not stop it.
        var finder: (any SubjectOutlineFinding)?
        await lease.refreshModels(for: runID) { finder = await access.finder() }
        guard !Task.isCancelled else { return .cancelled }
        guard let finder, let model = access.modelIdentity() else { return .failed(Self.missingModelMessage) }

        await Self.prune(cache)
        await restore(files)
        guard !Task.isCancelled else { return .cancelled }
        guard isStillCurrent() else { return .failed(Self.burstsChangedMessage) }
        // An unreadable photo is tried again; it may have been a temporary problem.
        let pending = files.filter { results[$0.id]?.measurement == nil }
        completedPhotos = files.count - pending.count
        phase = .running

        // A model error on one photo gives a fallback measurement. It is saved only when the
        // model worked for other photos; otherwise the next run should try again.
        var fallbacks: [(url: URL, measurement: SubjectOutlineMeasurement, signature: SoftFrameCache.Signature)] = []
        var photoStarted = ContinuousClock.now
        var signature = pending.first.flatMap { SoftFrameCache.Signature(url: $0.url, model: model) }
        do {
            try await SubjectOutlineScoring.measure(
                pending.map { SubjectOutlineRequest(id: $0.id, url: $0.url, focusPoint: $0.afFocusNormalized) },
                finder: finder,
                loadImage: access.loadImage,
            ) { @MainActor index, outcome in
                try Task.checkCancellation()
                guard isStillCurrent() else { throw BurstsChanged() }
                let file = pending[index]
                switch outcome {
                case .unreadable:
                    results[file.id] = Result(measurement: nil, signature: signature)

                case let .measured(measurement, modelFailed):
                    results[file.id] = Result(measurement: measurement, signature: signature)
                    // Not saved when the file changed while it was measured.
                    if let signature, SoftFrameCache.Signature(url: file.url, model: model) == signature {
                        if modelFailed {
                            fallbacks.append((file.url, measurement, signature))
                        } else {
                            save(measurement, for: file.url, signature: signature)
                        }
                    }
                }
                completedPhotos += 1
                let seconds = photoStarted.duration(to: .now) / .seconds(1)
                // Follows a slower or faster Mac within a few photos without jumping.
                secondsPerPhoto += (seconds - secondsPerPhoto) * 0.2
                photoStarted = .now
                signature = pending.indices.contains(index + 1)
                    ? SoftFrameCache.Signature(url: pending[index + 1].url, model: model) : nil
            }
        } catch let failure as SubjectOutlineScoring.ModelFailure {
            // No photo in this run got an answer from the model, so its results mean nothing.
            let failed = Set(pending.map(\.id))
            results = results.filter { !failed.contains($0.key) }
            return .failed(String(localized: "SAM 3 could not be used, so the frames were not checked. \(failure.reason)"))
        } catch is BurstsChanged {
            return .failed(Self.burstsChangedMessage)
        } catch {
            return .cancelled
        }
        for fallback in fallbacks {
            save(fallback.measurement, for: fallback.url, signature: fallback.signature)
        }
        return .finished
    }

    @concurrent
    private nonisolated static func prune(_ cache: SoftFrameCache) async {
        cache.pruneExpiredRecords()
    }

    private func save(_ measurement: SubjectOutlineMeasurement, for url: URL, signature: SoftFrameCache.Signature) {
        do {
            try cache.save(measurement, for: url, signature: signature)
        } catch {
            Logger.process.warning("SoftFrameCheck: result not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let missingModelMessage = String(
        localized: "Checking for soft frames needs the SAM 3 model. Install it in Settings → AI.",
    )
    private static let burstsChangedMessage = String(
        localized: "The bursts changed during the check. Results so far are kept.",
    )
}
