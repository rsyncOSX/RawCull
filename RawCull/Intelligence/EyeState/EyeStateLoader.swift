import CoreGraphics
import Foundation
import PhotoAnalysisKit

/// What RawCull provides to the loader. Keeping these as closures lets the feature use
/// only public APIs; in RawCull they are `BurstCloseUpIdentity.revision`, the face loader's
/// preview decode, `BurstDetectedFaceLoader.shared.evidence(for:)`, and the installed Qwen
/// model when there is one.
nonisolated struct EyeStateSources: Sendable {
    /// File identity that changes when the source changes.
    let revision: @Sendable (URL) -> String
    /// The upright preview that face evidence is measured on.
    let preview: @Sendable (URL) async throws -> CGImage
    /// Face evidence for that preview.
    let faceEvidence: @Sendable (URL) async throws -> FaceEvidenceResult
    /// The model to judge eyes with, or nil for aperture only. Asked on every load, so
    /// installing or removing the model takes effect without restarting.
    var model: @Sendable () -> EyeStateModel? = { nil }
}

nonisolated enum EyeStateLoaderError: Error, Equatable {
    /// The file changed while it was being analyzed.
    case sourceChanged
}

/// Loads eye states cache-first. Decoding and Vision run outside the actor; the actor
/// only owns the prune timestamp, like RawCull's `BurstDetectedFaceLoader`.
actor EyeStateLoader {
    private let sources: EyeStateSources
    private let cache: EyeStateCache
    private let analyzer: EyeStateAnalyzer
    private var nextPrune = Date.distantPast

    init(sources: EyeStateSources, cache: EyeStateCache = EyeStateCache(), analyzer: EyeStateAnalyzer = EyeStateAnalyzer()) {
        self.sources = sources
        self.cache = cache
        self.analyzer = analyzer
    }

    /// Cache only; never decodes. For People Ranking's candidate order.
    nonisolated func cachedEyeStates(for url: URL) -> EyeStateResult? {
        let revision = sources.revision(url)
        let signature = EyeStateCache.signature(sourceRevision: revision, thresholds: analyzer.thresholds,
                                                model: sources.model()?.identity)
        // Face evidence isn't loaded here, so the preview size can't be checked, but a record
        // from an older face detector is never used.
        guard let cached = cache.load(for: url, signature: signature, faceDetectorRevision: FaceEvidenceAnalyzer.detectorRevision),
              sources.revision(url) == revision else { return nil }
        return cached
    }

    func eyeStates(for url: URL) async throws -> EyeStateResult {
        try Task.checkCancellation()
        let now = Date.now
        if now >= nextPrune {
            cache.pruneExpiredRecords(now: now)
            nextPrune = now.addingTimeInterval(24 * 60 * 60)
        }
        let revision = sources.revision(url)
        let model = sources.model()
        let signature = EyeStateCache.signature(sourceRevision: revision, thresholds: analyzer.thresholds, model: model?.identity)
        let faces = try await sources.faceEvidence(url)
        if let cached = cache.load(for: url, signature: signature, faceDetectorRevision: faces.detectorRevision,
                                   previewWidth: faces.previewWidth, previewHeight: faces.previewHeight) {
            return cached
        }
        let result = try await Self.analyze(url, faces: faces, sources: sources, analyzer: analyzer, model: model)
        guard sources.revision(url) == revision else { throw EyeStateLoaderError.sourceChanged }
        // An aperture-only fallback after a model failure is returned but not cached, so the
        // next load asks the model again.
        if result.model == model?.identity {
            try? cache.save(result, for: url, signature: signature)
        }
        return result
    }

    @concurrent private nonisolated static func analyze(_ url: URL, faces: FaceEvidenceResult, sources: EyeStateSources,
                                                        analyzer: EyeStateAnalyzer, model: EyeStateModel?) async throws -> EyeStateResult {
        // Frames without faces need no preview and no Vision pass.
        guard !faces.faces.isEmpty else {
            return EyeStateResult(algorithmVersion: EyeStateResult.algorithmVersion, thresholds: analyzer.thresholds,
                                  landmarksRevision: EyeStateAnalyzer.landmarksRevision, faceDetectorRevision: faces.detectorRevision,
                                  previewWidth: faces.previewWidth, previewHeight: faces.previewHeight, faces: [],
                                  model: model?.identity)
        }
        let preview = try await sources.preview(url)
        return try await analyzer.analyze(preview, faces: faces, model: model)
    }
}
