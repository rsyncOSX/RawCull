//
//  SharpnessScoringModel+Outline.swift
//  RawCull
//

import CoreGraphics
import Foundation
import OSLog

/// The model behind outline scoring (SAM 3), as the scoring model sees it.
struct SubjectOutlineAccess {
    /// True when the model is known to be missing or unusable. False while RawCull is still checking.
    let isUnavailable: @MainActor () -> Bool
    /// The outline finder, after any pending model check. Nil when the model can't be used.
    let finder: @MainActor () async -> (any SubjectOutlineFinding)?
    /// Identifies the installed model; changes with a new model pack. Nil while it can't be used.
    var modelIdentity: @MainActor () -> String? = { nil }
    /// Replaced in tests.
    var loadImage: @Sendable (URL) async -> CGImage? = SubjectOutlineDetail.fullSizePreview
}

/// One file to measure inside its outline.
nonisolated struct SubjectOutlineRequest: Sendable {
    let id: UUID
    let url: URL
    let focusPoint: CGPoint?
}

nonisolated enum SubjectOutlineScoring {
    struct ModelFailure: Error {
        let reason: String
    }

    /// Stop when this many files in a row fail before any succeeds: then it's the model, not the photo.
    private static let failuresBeforeGivingUp = 3

    enum Outcome: Sendable {
        /// `modelFailed` means SAM 3 gave an error for this photo, so the measurement is a fallback.
        case measured(SubjectOutlineMeasurement, modelFailed: Bool)
        case unreadable
    }

    /// Scores the files one at a time, because the model handles one image at a time.
    /// A file whose preview can't be read gets no score, as in the standard scoring.
    @concurrent
    static func scores(
        for requests: [SubjectOutlineRequest],
        finder: any SubjectOutlineFinding,
        loadImage: @Sendable (URL) async -> CGImage?,
        progress: @Sendable (Int) async -> Void,
    ) async throws -> [UUID: Float] {
        var scores: [UUID: Float] = [:]
        try await measure(requests, finder: finder, loadImage: loadImage) { index, outcome in
            if case let .measured(measurement, _) = outcome {
                scores[requests[index].id] = measurement.score
            }
            await progress(index + 1)
        }
        return scores
    }

    /// Measures the files one at a time and reports each with its index in `requests`.
    /// `completed` can throw to stop the run.
    @concurrent
    static func measure(
        _ requests: [SubjectOutlineRequest],
        finder: any SubjectOutlineFinding,
        loadImage: @Sendable (URL) async -> CGImage?,
        completed: (Int, Outcome) async throws -> Void,
    ) async throws {
        var failures = 0, modelWorks = false
        for (index, request) in requests.enumerated() {
            try Task.checkCancellation()
            var outcome = Outcome.unreadable
            if let image = await loadImage(request.url),
               let small = await SubjectOutlineDetail.outlineImage(from: image)
            {
                var outline: CGImage?
                var modelFailed = false
                do {
                    outline = try await finder.outline(in: small, fileID: request.id, url: request.url)
                    modelWorks = true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    modelFailed = true
                    failures += 1
                    Logger.process.warning(
                        "SubjectOutlineScoring: no outline for \(request.url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)",
                    )
                    if !modelWorks, failures >= min(failuresBeforeGivingUp, requests.count) {
                        throw ModelFailure(reason: error.localizedDescription)
                    }
                }
                if let measurement = await SubjectOutlineMeasurement.measure(image, outline: outline, focusPoint: request.focusPoint) {
                    outcome = .measured(measurement, modelFailed: modelFailed)
                }
            }
            try await completed(index, outcome)
        }
        try Task.checkCancellation()
    }
}
