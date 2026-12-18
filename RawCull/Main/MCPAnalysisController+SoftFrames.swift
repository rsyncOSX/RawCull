//
//  MCPAnalysisController+SoftFrames.swift
//  RawCull
//
//  The soft-frame check of an MCP burst assessment: before Qwen runs, every frame
//  of the burst is measured inside the subject's outline with SAM 3, the same way
//  as AI Assessment in the burst list. Results are shared with the app through the
//  soft-frame cache, so the frames are marked when the catalog is opened.
//

import Foundation
import OSLog
import RawCullCore

extension MCPAnalysisController {
    /// Seconds added to the assessment's time limit for each frame that still has to be measured.
    static let softFrameSecondsPerPhoto = 3.0
    /// Seconds added once for loading SAM 3.
    static let softFrameModelLoadSeconds = 30.0

    /// The soft-frame check of one burst: the summary for the result and each frame's share
    /// of the sharpest, by photo ID.
    struct SoftFrameReport {
        let summary: MCPPhotoAssessmentResult.SoftFrameCheck
        var burstRelative: [String: Float] = [:]
    }

    /// Checks the frames of the request's burst. Nil when the request isn't for a burst or
    /// the client turned the check off. A check that can't run is reported as skipped and
    /// doesn't stop the assessment; a cancel is left to the caller.
    func checkSoftFrames(
        _ worker: AnalysisJobStore.FollowUpWorker, catalog: URL, token: ActivityToken?,
    ) async -> SoftFrameReport? {
        guard worker.request.checksSoftFrames, let burstID = worker.request.target.burstID,
              let burst = try? worker.source.burst(id: burstID) else { return nil }
        guard let check = context?.softFrameCheck else {
            return SoftFrameReport(summary: .skipped(String(localized: "This RawCull can't check for soft frames.")))
        }
        guard let frames = burstFiles(burst, source: worker.source, catalog: catalog) else {
            return SoftFrameReport(summary: .skipped(String(localized: "A frame of the burst changed or can't be read.")))
        }

        // Outline scores from preparing the bursts answer the same question.
        if let scores = context?.viewModel.flatMap({ outlineScores(for: frames.map(\.file), in: $0) }) {
            return Self.report(frames: frames, burstRelative: scores)
        }
        if check.isModelMissing {
            return SoftFrameReport(summary: .skipped(String(localized: "The SAM 3 model isn't installed.")))
        }
        let files = frames.map(\.file)
        await check.restore(files)
        if let token {
            let photos = check.photosToMeasure(in: [files])
            if photos > 0 {
                extendFollowUpDeadline(
                    token, by: Self.softFrameModelLoadSeconds + Double(photos) * Self.softFrameSecondsPerPhoto,
                )
            }
        }
        let outcome = await check.checkForAssessment([files], batch: nil, owner: worker.request.id) { true }
        switch outcome {
        case .finished:
            let measured = check.frames(in: files)
            guard !measured.isEmpty else {
                return SoftFrameReport(summary: .skipped(String(localized: "Fewer than two frames could be measured.")))
            }
            return Self.report(frames: frames, burstRelative: measured.mapValues(\.burstRelative))

        case let .failed(message):
            Logger.process.notice("MCP assessment: soft-frame check skipped: \(message, privacy: .public)")
            return SoftFrameReport(summary: .skipped(message))

        default:
            return nil
        }
    }

    /// The burst's frames as catalog files, in burst order. A frame of the loaded catalog keeps
    /// its identity and AF point, so its marks show in the app. Nil when a frame can't be found.
    private func burstFiles(
        _ burst: FollowUpSourceSnapshot.Burst, source: FollowUpSourceSnapshot, catalog: URL,
    ) -> [(photoID: String, file: FileItem)]? {
        let loaded = Dictionary(
            (context?.viewModel?.files ?? []).map { ($0.url.resolvingSymlinksInPath().standardizedFileURL, $0) },
            uniquingKeysWith: { first, _ in first },
        )
        var frames: [(photoID: String, file: FileItem)] = []
        for id in burst.photoIDs {
            guard let photo = source.photos[id], let url = try? source.resolve(photoID: id, in: catalog) else { return nil }
            let file = loaded[url] ?? FileItem(
                url: url, name: url.lastPathComponent, size: photo.size, dateModified: photo.modified,
                exifData: nil, afFocusNormalized: nil,
            )
            frames.append((id, file))
        }
        return frames
    }

    /// Each frame's outline score as a share of the sharpest, when the loaded catalog's scores
    /// were measured inside the outline and cover the whole burst.
    private func outlineScores(for files: [FileItem], in workspace: any MCPAnalysisWorkspace) -> [UUID: Float]? {
        guard workspace.currentSharpnessScoresUseOutline, files.count > 1 else { return nil }
        let scores = workspace.currentSharpnessScores
        let values = files.compactMap { scores[$0.id] }.filter(\.isFinite)
        guard values.count == files.count, let best = values.max(), best > 0 else { return nil }
        return Dictionary(files.map { ($0.id, scores[$0.id]! / best) }, uniquingKeysWith: { first, _ in first })
    }

    static func report(
        frames: [(photoID: String, file: FileItem)], burstRelative: [UUID: Float],
    ) -> SoftFrameReport {
        let measured = frames.compactMap { frame in
            burstRelative[frame.file.id].map { (photoID: frame.photoID, value: Self.rounded($0)) }
        }
        let soft = measured
            .filter { OutlineSharpnessLabel(burstRelative: $0.value) == .possiblySoft }
            .sorted { $0.value < $1.value }
        let summary = MCPPhotoAssessmentResult.SoftFrameCheck(
            status: .checked,
            checkedFrames: measured.count,
            sharpestPhotoId: measured.max { $0.value < $1.value }?.photoID,
            possiblySoftCount: soft.count,
            possiblySoft: soft.prefix(MCPPhotoAssessmentResult.SoftFrameCheck.listedFrameLimit).map {
                .init(photoId: $0.photoID, burstRelativeSharpness: $0.value)
            },
        )
        return SoftFrameReport(
            summary: summary,
            burstRelative: Dictionary(measured.map { ($0.photoID, $0.value) }, uniquingKeysWith: { first, _ in first }),
        )
    }

    /// Three decimals keep the result small and readable.
    private static func rounded(_ value: Float) -> Float {
        (min(max(value, 0), 1) * 1000).rounded() / 1000
    }
}
