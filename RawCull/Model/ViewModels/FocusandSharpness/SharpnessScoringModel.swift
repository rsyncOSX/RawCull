//
//  SharpnessScoringModel.swift
//  RawCull
//

import Foundation
import Observation
import OSLog
import RawCullCore

@Observable @MainActor
final class SharpnessScoringModel {
    /// The single sharpness key, keyed by FileItem.id: PhotoAnalysisKit's
    /// gain-invariant focus ratio (0…1, higher is sharper), measured around the
    /// AF point, else the salient subject, else the frame. With outline scoring it is
    /// instead the detail inside the subject's outline (`SubjectOutlineDetail`), which can
    /// exceed 1. `scoresSignature` tells which. Burst ordering,
    /// badges and burst winners all use it. It is only meaningful between frames of the
    /// same scene, so consumers compare it within a burst
    /// (`burstRelativeScore`, `sortedBySharpness`, `rankBursts`), never as a
    /// catalog-wide absolute. Wholesale-replaced at the end of a scoring run.
    var scores: [UUID: Float] = [:] {
        didSet { scoreRevision &+= 1 }
    }

    private(set) var scoreRevision: Int = 0
    /// The scoring configuration that produced `scores`. `nil` means the
    /// provenance is unknown, so callers must not treat the scores as matching
    /// any particular signature.
    private(set) var scoresSignature: SharpnessScoringSignature?
    private(set) var saliencyRevision: UInt64 = 0
    var saliencyInfo: [UUID: SaliencyInfo] = [:] {
        didSet { saliencyRevision &+= 1 }
    }

    var breakdowns: [UUID: SharpnessBreakdown] = [:]
    var isScoring: Bool = false
    var photoType: SharpnessPhotoType = .auto
    var scoringQuality: SharpnessScoringQuality = .fast
    var scoringSource: SharpnessScoringSource = .embeddedPreview
    /// The user's choice to score inside the subject's outline. `scoresInsideOutline` is what applies.
    var usesOutline = false {
        didSet {
            if usesOutline != oldValue {
                outlineFailed = false
                outlineNotice = nil
            }
        }
    }

    /// Why the last run used standard scores although outline scoring is on.
    private(set) var outlineNotice: String?
    private var outlineFailed = false
    @ObservationIgnored var outlineAccess: SubjectOutlineAccess?
    /// Measured while scoring; the first value is typical for an M4.
    private(set) var outlineSecondsPerPhoto = 2.5

    /// False until the stored scoring settings replace the defaults at launch.
    var hasAppliedStoredSettings = false
    var focusMaskModel = FocusMaskModel()
    var thumbnailMaxPixelSize: Int = SharpnessScoringSizeOption.minimumPixelSize
    var scoringProgress: Int = 0
    var scoringTotal: Int = 0
    var scoringEstimatedSeconds: Int = 0

    private var _scoringTask: Task<Void, Never>?
    private var _calibrationTask: Task<Bool, Never>?
    @ObservationIgnored private var activeScoringRequest: ScoringRequest?
    @ObservationIgnored private var activeScoringGeneration: UUID?
    @ObservationIgnored private var activeCalibrationGeneration: UUID?
    @ObservationIgnored private nonisolated let analysisAdapter: RawCullPhotoAnalysisAdapter
    private var scoringCompletionTimes = [TimeInterval]()
    private var lastScoringCompletionTime: Date?
    var isCalibratingSharpnessScoring: Bool = false

    private static let minimumSamplesBeforeEstimation = 10
    private static let estimationWindowSize = 10

    init(analysisAdapterOverride: RawCullPhotoAnalysisAdapter? = nil) {
        analysisAdapter = analysisAdapterOverride ?? RawCullPhotoAnalysisAdapter()
        // Default mode for wildlife
        focusMaskModel.config = .birdsInFlight
    }

    var effectiveFocusConfig: FocusDetectorConfig {
        scoringQuality.packageQuality.applying(
            to: photoType.packagePreset.applying(to: focusMaskModel.config),
        )
    }

    var effectiveThumbnailMaxPixelSize: Int {
        SharpnessScoringSizeOption.normalizedPixelSize(thumbnailMaxPixelSize)
    }

    var scoringSignature: SharpnessScoringSignature {
        signature(usesOutline: scoresInsideOutline)
    }

    private func signature(usesOutline: Bool) -> SharpnessScoringSignature {
        SharpnessScoringSignature(
            scoringSource: scoringSource,
            thumbnailMaxPixelSize: effectiveThumbnailMaxPixelSize,
            config: effectiveFocusConfig,
            usesOutline: usesOutline,
        )
    }

    /// Whether the next run will score inside the outline. False when the model is missing or
    /// failed, so the signature always describes the scores RawCull can actually make.
    var scoresInsideOutline: Bool {
        usesOutline && !outlineFailed && outlineAccess.map { !$0.isUnavailable() } ?? false
    }

    /// How long outline scoring takes for `photoCount` photos. Nil when the next run won't use it.
    func outlineSeconds(photoCount: Int) -> Double? {
        scoresInsideOutline ? Double(photoCount) * outlineSecondsPerPhoto : nil
    }

    /// Whether `scores` were made with the current settings.
    var hasCurrentScores: Bool {
        !scores.isEmpty && scoresSignature == scoringSignature
    }

    /// Whether the current `scores` were measured inside the outline.
    var currentScoresUseOutline: Bool {
        scoresSignature?.outlineVersion != nil
    }

    /// A frame's outline score as a share of the burst's sharpest frame. Nil for standard
    /// scores and for a frame without a score. Uses the current scores, not the ranking,
    /// which can be older when only some photos were scored again.
    func outlineBurstRelative(for fileID: UUID, in candidates: [BurstCandidateScore]) -> Float? {
        guard currentScoresUseOutline, let score = scores[fileID], score.isFinite,
              let best = candidates.compactMap({ scores[$0.fileID] }).filter(\.isFinite).max(), best > 0
        else { return nil }
        return score / best
    }

    /// No Vision-specific cap: PhotoAnalysisKit runs each task's saliency
    /// request through `VisionRequestGate`, so waiting tasks suspend instead
    /// of blocking pool threads. See https://github.com/rsyncOSX/RawCull/blob/e32a93faee7f9e4f3f7de52ef0068e905b85c862/Docs/visionupdate.md.
    var effectiveMaxConcurrentScoringTasks: Int {
        switch scoringSource {
        case .embeddedPreview:
            scoringQuality.maxConcurrentScoringTasks

        case .rawDemosaic:
            min(2, scoringQuality.maxConcurrentScoringTasks)
        }
    }

    func reset() {
        cancelScoring()
    }

    func cancelScoring() {
        _calibrationTask?.cancel()
        _calibrationTask = nil
        activeCalibrationGeneration = nil
        _scoringTask?.cancel()
        _scoringTask = nil
        activeScoringRequest = nil
        activeScoringGeneration = nil
        isScoring = false
        isCalibratingSharpnessScoring = false
        scores = [:]
        scoresSignature = nil
        saliencyInfo = [:]
        breakdowns = [:]
        scoringProgress = 0
        scoringTotal = 0
        scoringEstimatedSeconds = 0
        scoringCompletionTimes = []
        lastScoringCompletionTime = nil
    }

    /// Returns `false` only when this calibration was cancelled. A catalog with
    /// too few calibration samples still returns `true` so scoring can use the
    /// current focus configuration, matching the previous fallback behavior.
    func calibrateFromBurst(_ files: [FileItem]) async -> Bool {
        Logger.process.debugMessageOnly(
            "SharpnessScoringModel.calibrateFromBurst(): starting calibration with \(files.count) files",
        )
        _calibrationTask?.cancel()
        let generation = UUID()
        activeCalibrationGeneration = generation
        isCalibratingSharpnessScoring = true
        let fileEntries = files.map {
            (
                url: $0.url,
                iso: $0.exifData?.isoValue,
                aperture: $0.exifData?.apertureValue,
            )
        }
        let calibrationConfig = effectiveFocusConfig

        let access = RawCullCatalogAccess.shared.retainAccess(for: files.map(\.url))
        let task = Task { [weak self] in
            defer { withExtendedLifetime(access) {} }
            guard let self, !Task.isCancelled else { return false }
            guard let result = await focusMaskModel.calibrateFromBurstParallel(
                files: fileEntries,
                baseConfigOverride: calibrationConfig,
                thumbnailMaxPixelSize: FocusMaskAnalysisResolutionPolicy.calibrationMaximumPixelSize,
                // The threshold only drives the visual focus mask, and masks render the
                // embedded preview, so calibrate on that source whatever scoring uses.
                scoringSource: FocusMaskAnalysisResolutionPolicy.calibrationSource,
                minSamples: 5,
                maxConcurrentTasks: effectiveMaxConcurrentScoringTasks,
            ) else {
                guard !Task.isCancelled else { return false }
                Logger.process.warning("SharpnessScoringModel: calibration failed (too few scoreable images)")
                Logger.process.debugMessageOnly(
                    "SharpnessScoringModel.calibrateFromBurst(): calibration returned no result",
                )
                return true
            }
            // Apply only while this is still the active calibration; a run that was
            // superseded just as its package call returned must not win.
            guard !Task.isCancelled, activeCalibrationGeneration == generation else { return false }
            focusMaskModel.applyCalibration(result)

            Logger.process.debugMessageOnly(
                "SharpnessScoringModel.calibrateFromBurst(): visual calibration applied — "
                    + "threshold: \(result.threshold), pixels=\(result.sampleCount)",
            )
            Logger.process.debugMessageOnly(
                "SharpnessScoringModel.calibrateFromBurst(): p50: \(result.p50)  p90: \(result.p90)  "
                    + "p95: \(result.p95)  p99: \(result.p99)",
            )
            return true
        }
        _calibrationTask = task
        let shouldContinue = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if activeCalibrationGeneration == generation {
            _calibrationTask = nil
            activeCalibrationGeneration = nil
            isCalibratingSharpnessScoring = false
        }
        return shouldContinue
    }

    func scoreFiles(_ files: [FileItem]) async {
        Logger.process.debugMessageOnly(
            "SharpnessScoringModel.scoreFiles(): requested scoring for \(files.count) files",
        )
        guard !files.isEmpty else {
            Logger.process.debugMessageOnly(
                "SharpnessScoringModel.scoreFiles(): skipped because no files were supplied",
            )
            return
        }

        let request = ScoringRequest(
            fileIDs: files.map(\.id),
            signature: scoringSignature,
            maximumConcurrentTasks: effectiveMaxConcurrentScoringTasks,
        )

        if let existingTask = _scoringTask,
           activeScoringRequest == request {
            Logger.process.debugMessageOnly(
                "SharpnessScoringModel.scoreFiles(): coalescing an identical scoring request",
            )
            await existingTask.value
            return
        }

        _scoringTask?.cancel()
        let generation = UUID()
        activeScoringRequest = request
        activeScoringGeneration = generation

        isScoring = true

        scoringProgress = 0
        scoringTotal = files.count
        scoringEstimatedSeconds = 0
        scores = [:]
        scoresSignature = nil
        saliencyInfo = [:]
        breakdowns = [:]
        scoringCompletionTimes = []
        lastScoringCompletionTime = nil

        let config = effectiveFocusConfig
        let thumbSize = effectiveThumbnailMaxPixelSize
        let scoringSource = scoringSource
        let maxConcurrent = effectiveMaxConcurrentScoringTasks
        let usesOutline = scoresInsideOutline
        outlineNotice = self.usesOutline && !usesOutline ? Self.outlineUnavailableNotice : nil
        let requests = files.map { file in
            RawCullPhotoAnalysisRequest(
                id: file.id,
                file: RawCullPhotoAnalysisFile(
                    url: file.url,
                    iso: file.exifData?.isoValue ?? 400,
                    aperture: file.exifData?.apertureValue,
                    normalizedAFPoint: file.afFocusNormalized,
                ),
            )
        }

        let access = RawCullCatalogAccess.shared.retainAccess(for: files.map(\.url))
        let workTask = Task {
            defer { withExtendedLifetime(access) {} }
            defer {
                if self.activeScoringGeneration == generation {
                    Logger.process.debugMessageOnly(
                        "SharpnessScoringModel.scoreFiles(): scoring task finished with \(self.scores.count) scores",
                    )
                    self._scoringTask = nil
                    self.activeScoringRequest = nil
                    self.activeScoringGeneration = nil
                    self.isScoring = false
                }
            }

            guard let results = await analysisAdapter.analyzeBatch(
                      requests: requests,
                      configuration: config,
                      maximumPixelSize: thumbSize,
                      source: scoringSource,
                      maximumConcurrentTasks: maxConcurrent,
                      progress: { completedCount, totalCount in
                          await MainActor.run {
                              // With outline scoring this pass is the quick part; count the slow one.
                              guard !usesOutline, self.activeScoringGeneration == generation else { return }
                              self.recordScoringProgress(
                                  completedCount: completedCount,
                                  totalCount: totalCount,
                              )
                          }
                      },
                  ), !Task.isCancelled,
                  self.activeScoringGeneration == generation
            else { return }

            let outlineScores = usesOutline ? await self.outlineScores(for: files, generation: generation) : nil
            guard !Task.isCancelled, self.activeScoringGeneration == generation else { return }

            self.scores = outlineScores ?? Dictionary(
                uniqueKeysWithValues: results.compactMap { result in
                    result.score.map { (result.id, $0) }
                },
            )
            // Standard scores after a failed outline run must not be taken for outline scores.
            self.scoresSignature = usesOutline && outlineScores == nil ? self.signature(usesOutline: false) : request.signature
            self.saliencyInfo = Dictionary(
                uniqueKeysWithValues: results.compactMap { result in
                    result.saliency.map { (result.id, $0) }
                },
            )
            self.breakdowns = Dictionary(
                uniqueKeysWithValues: results.compactMap { result in
                    result.breakdown.map { (result.id, $0) }
                },
            )

            self.scoringProgress = 0
            self.scoringTotal = 0
            self.scoringEstimatedSeconds = 0
            self.scoringCompletionTimes = []
            self.lastScoringCompletionTime = nil
        }

        _scoringTask = workTask
        await withTaskCancellationHandler {
            await workTask.value
        } onCancel: {
            workTask.cancel()
        }
    }

    private static let outlineUnavailableNotice = String(
        localized: "Outline scoring needs the SAM 3 model, so these are standard scores. Install it in Settings → AI.",
    )

    /// Scores inside the outline, or nil when the model can't be used and the whole run
    /// falls back to standard scores. The two kinds are never mixed.
    private func outlineScores(for files: [FileItem], generation: UUID) async -> [UUID: Float]? {
        guard let outlineAccess, let finder = await outlineAccess.finder() else {
            guard !Task.isCancelled, activeScoringGeneration == generation else { return nil }
            outlineNotice = Self.outlineUnavailableNotice
            return nil
        }
        var photoStarted = ContinuousClock.now
        do {
            return try await SubjectOutlineScoring.scores(
                for: files.map { SubjectOutlineRequest(id: $0.id, url: $0.url, focusPoint: $0.afFocusNormalized) },
                finder: finder,
                loadImage: outlineAccess.loadImage,
                progress: { @MainActor [total = files.count] completed in
                    guard self.activeScoringGeneration == generation else { return }
                    // Follows a slower or faster Mac within a few photos without jumping.
                    let seconds = photoStarted.duration(to: .now) / .seconds(1)
                    self.outlineSecondsPerPhoto += (seconds - self.outlineSecondsPerPhoto) * 0.2
                    photoStarted = .now
                    self.recordScoringProgress(completedCount: completed, totalCount: total)
                },
            )
        } catch let failure as SubjectOutlineScoring.ModelFailure {
            guard activeScoringGeneration == generation else { return nil }
            outlineFailed = true
            outlineNotice = String(
                localized: "SAM 3 could not be used, so these are standard scores. To try again, turn outline scoring off and on. \(failure.reason)",
            )
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Burst-relative comparison

    /// This frame's score as a fraction of the best frame in its burst, or nil
    /// when the frame is unscored, not in a burst, or its burst has fewer than
    /// two scored frames — then there is nothing to compare against.
    nonisolated static func burstRelativeScore(
        for id: UUID,
        scores: [UUID: Float],
        burstGroupLookup: [UUID: Int],
    ) -> Float? {
        guard let score = scores[id], score.isFinite,
              let group = burstGroupLookup[id]
        else { return nil }
        var best: Float = 0
        var scoredCount = 0
        for (otherID, otherGroup) in burstGroupLookup where otherGroup == group {
            guard let other = scores[otherID], other.isFinite else { continue }
            scoredCount += 1
            best = max(best, other)
        }
        guard scoredCount >= 2, best > 1e-6 else { return nil }
        return min(max(score / best, 0), 1)
    }

    /// Orders frames by sharpness within each burst. Bursts keep the position of
    /// their first frame in `files`, so the catalog is never reordered across
    /// unrelated scenes by a number that is not comparable between them. With no
    /// burst grouping available, all of `files` is treated as one burst.
    /// Unscored frames go last in their burst; ties keep the incoming order.
    func sortedBySharpness(_ files: [FileItem], burstGroupLookup: [UUID: Int] = [:]) -> [FileItem] {
        Self.sortedBySharpness(files, scores: scores, burstGroupLookup: burstGroupLookup)
    }

    nonisolated static func sortedBySharpness(
        _ files: [FileItem],
        scores: [UUID: Float],
        burstGroupLookup: [UUID: Int],
    ) -> [FileItem] {
        func bySharpness(_ members: [(offset: Int, element: FileItem)]) -> [FileItem] {
            members.sorted { lhs, rhs in
                let left = scores[lhs.element.id] ?? -1
                let right = scores[rhs.element.id] ?? -1
                return left == right ? lhs.offset < rhs.offset : left > right
            }.map(\.element)
        }
        let indexed = Array(files.enumerated())
        guard !burstGroupLookup.isEmpty else { return bySharpness(indexed) }

        // Frames outside any burst are their own group.
        enum GroupKey: Hashable { case burst(Int), single(UUID) }
        var order: [GroupKey] = []
        var members: [GroupKey: [(offset: Int, element: FileItem)]] = [:]
        for entry in indexed {
            let key = burstGroupLookup[entry.element.id].map(GroupKey.burst) ?? .single(entry.element.id)
            if members[key] == nil {
                order.append(key)
            }
            members[key, default: []].append(entry)
        }
        return order.flatMap { bySharpness(members[$0] ?? []) }
    }

    /// Ranks bursts with each burst's sharpness normalised by its own best
    /// frame, so the recommendation never depends on other scenes in the catalog.
    nonisolated static func rankBursts(
        groups: [BurstGroup],
        filesByID: [UUID: RawCullFileItem],
        scores: [UUID: Float],
        saliencyInfo: [UUID: SaliencyInfo],
        boundaryEvidence: [BurstBoundaryEvidence],
        reviewStates: [Int: BurstReviewState] = [:],
    ) -> [BurstAnalysisResult] {
        groups.map { group in
            let best = group.fileIDs.compactMap { scores[$0] }.filter(\.isFinite).max() ?? 0
            return BurstRankingEngine.rankGroup(
                group,
                filesByID: filesByID,
                scores: scores,
                maxScore: max(best, 1e-6),
                saliencyInfo: saliencyInfo,
                boundaryEvidence: boundaryEvidence,
                reviewState: reviewStates[group.id] ?? .none,
            )
        }
    }

    private struct ScoringRequest: Equatable {
        let fileIDs: [FileItem.ID]
        let signature: SharpnessScoringSignature
        let maximumConcurrentTasks: Int
    }

    private func recordScoringProgress(completedCount: Int, totalCount: Int) {
        scoringProgress = completedCount
        let now = Date()
        if let lastScoringCompletionTime {
            scoringCompletionTimes.append(
                now.timeIntervalSince(lastScoringCompletionTime),
            )
        }
        lastScoringCompletionTime = now

        guard completedCount >= Self.minimumSamplesBeforeEstimation,
              !scoringCompletionTimes.isEmpty
        else { return }

        let recentTimes = scoringCompletionTimes.suffix(
            min(Self.estimationWindowSize, scoringCompletionTimes.count),
        )
        let averageSeconds = recentTimes.reduce(0, +) / Double(recentTimes.count)
        let remainingItems = totalCount - completedCount
        scoringEstimatedSeconds = max(
            0,
            Int(averageSeconds * Double(remainingItems)),
        )
    }

    /// True only when every file has a score produced under `signature`.
    func hasScores(for files: [FileItem], signature: SharpnessScoringSignature) -> Bool {
        scoresSignature == signature && files.allSatisfy { scores[$0.id] != nil }
    }

    /// Publish restored scores together with the signature they were produced
    /// under, so later reuse checks can reject scores from another configuration.
    func restoreScores(
        _ restoredScores: [UUID: Float],
        saliency restoredSaliency: [UUID: SaliencyInfo],
        signature: SharpnessScoringSignature,
    ) {
        scores = restoredScores
        scoresSignature = signature
        saliencyInfo = restoredSaliency
    }

    /// `signature` names the configuration that produced `preloadedScores`.
    /// Callers that only restore scores already filtered by the current
    /// configuration may omit it.
    func applyPreloadedScores(
        _ files: [FileItem],
        preloadedScores: [UUID: Float],
        preloadedSaliency: [UUID: SaliencyInfo],
        signature: SharpnessScoringSignature? = nil,
    ) {
        guard !files.isEmpty else {
            scoringProgress = 0
            scoringTotal = 0
            scoringEstimatedSeconds = 0
            return
        }

        cancelScoring()

        isScoring = true
        defer { isScoring = false }

        let validIDs = Set(files.map(\.id))
        scores = preloadedScores.filter { validIDs.contains($0.key) }
        scoresSignature = signature ?? scoringSignature
        saliencyInfo = preloadedSaliency.filter { validIDs.contains($0.key) }
        breakdowns = [:]

        scoringProgress = 0
        scoringTotal = 0
        scoringEstimatedSeconds = 0
    }
}
