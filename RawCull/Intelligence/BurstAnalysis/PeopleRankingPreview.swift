import Foundation
import PhotoAnalysisKit

/// Experimental counterpart of policy 1 in RawCull-test/Scripts/EvaluatePeopleRanking.py,
/// extended to groups. Every frame must show the same faces: the same count, matched
/// frame to frame by overlap. A frame scores by its least detailed face, each face's
/// detail taken relative to that face's best frame, so one soft face spoils a group
/// frame. Frames where any face has closed eyes move last (`EyeAwarePeopleRanking`).
nonisolated enum PeopleRankingPreview {
    struct Result: Sendable {
        let order: [URL]
        let mostFaceDetail: URL
        /// Frames moved last because their face has closed eyes; empty when none moved.
        var closedEyeFrames: [URL] = []
    }

    enum Failure: LocalizedError {
        case tooFewFrames
        case previewUnavailable(String)
        case noFace(String)
        case faceCountsDiffer(String)
        case facesUnmatched(String)
        case detailUnavailable(String)
        case previewSizesDiffer
        case faceSizesDiffer

        var errorDescription: String? {
            switch self {
            case .tooFewFrames: String(localized: "Choose a burst with two or more images.")
            case let .previewUnavailable(name): String(localized: "Could not check the face in \(name).")
            case let .noFace(name): String(localized: "No face detected in \(name).")
            case let .faceCountsDiffer(name): String(localized: "The number of faces changes at \(name).")
            case let .facesUnmatched(name): String(localized: "The faces in \(name) could not be matched to the previous frame.")
            case let .detailUnavailable(name): String(localized: "Face detail unavailable in \(name).")
            case .previewSizesDiffer: String(localized: "Embedded preview sizes differ across this burst.")
            case .faceSizesDiffer: String(localized: "Face sizes vary too much across this burst.")
            }
        }
    }

    @concurrent
    static func candidateOrder(for urls: [URL], cache: FaceEvidenceCache = FaceEvidenceCache()) async -> [URL]? {
        let access = await RawCullCatalogAccess.shared.retainAccess(for: urls)
        defer { withExtendedLifetime(access) {} }
        return try? await rank(urls, evidence: { url in
            let revision = BurstCloseUpIdentity.revision(url)
            guard let evidence = cache.load(for: url, signature: FaceEvidenceCache.signature(sourceRevision: revision)),
                  BurstCloseUpIdentity.revision(url) == revision
            else { throw Failure.previewUnavailable(url.lastPathComponent) }
            return evidence
        }, eyeState: { url in
            // Cache only, like the face evidence: never decodes or asks Qwen.
            BurstDetectedFaceLoader.eyeStateLoader.cachedEyeStates(for: url)
        }).order
    }

    @concurrent
    static func analyzeAndRank(_ urls: [URL], progress: @MainActor @Sendable (Int) -> Void) async throws -> Result {
        try await rank(urls, progress: progress, evidence: { url in
            try await BurstDetectedFaceLoader.shared.evidence(for: url)
        }, eyeState: { url in
            try? await BurstDetectedFaceLoader.shared.eyeStates(for: url)
        })
    }

    private static func rank(
        _ urls: [URL],
        progress: @MainActor @Sendable (Int) -> Void = { _ in },
        evidence load: (URL) async throws -> FaceEvidenceResult,
        eyeState: (URL) async -> EyeStateResult?,
    ) async throws -> Result {
        guard urls.count >= 2, Set(urls).count == urls.count else { throw Failure.tooFewFrames }
        var previewSize: CGSize?
        var frames: [[FaceEvidence]] = []
        var eyeStates: [EyeState?] = []

        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            await progress(index + 1)
            let name = url.lastPathComponent
            let evidence: FaceEvidenceResult
            do {
                evidence = try await load(url)
            } catch {
                try Task.checkCancellation()
                throw Failure.previewUnavailable(name)
            }
            guard !evidence.faces.isEmpty else { throw Failure.noFace(name) }
            guard frames.isEmpty || evidence.faces.count == frames[0].count else { throw Failure.faceCountsDiffer(name) }
            for face in evidence.faces {
                guard let detail = face.localDetail, detail.isFinite, detail > 0 else {
                    throw Failure.detailUnavailable(name)
                }
            }
            let size = CGSize(width: evidence.previewWidth, height: evidence.previewHeight)
            guard previewSize == nil || previewSize == size else { throw Failure.previewSizesDiffer }
            previewSize = size
            frames.append(evidence.faces)
            // Unavailable eye state leaves the frame where face detail puts it. Eye states
            // describe this frame's faces only when they cover the same faces.
            let eyes = await eyeState(url)
            eyeStates.append(eyes?.faces.count == evidence.faces.count ? eyes?.frameState : nil)
        }

        try Task.checkCancellation()
        let tracks = matchedFaces(frames.map { $0.map(\.normalizedBounds) })
        guard let tracks = tracks.value else { throw Failure.facesUnmatched(urls[tracks.failedFrame].lastPathComponent) }
        for track in tracks {
            guard comparableFaceSizes(track.enumerated().map { frames[$0.offset][$0.element].normalizedBounds.size }) else {
                throw Failure.faceSizesDiffer
            }
        }
        let details = tracks.map { track in
            track.enumerated().map { frames[$0.offset][$0.element].localDetail ?? 0 }
        }
        let scores = groupScores(details)
        let strongest = scores.indices.reduce(0) { best, index in
            scores[index] > scores[best] ? index : best
        }
        let order = EyeAwarePeopleRanking.order(baseline: rankedIndices(details: scores), eyeStates: eyeStates)
        let closed = eyeStates.indices.filter { eyeStates[$0] == .closed }
        return Result(order: order.map { urls[$0] }, mostFaceDetail: urls[strongest],
                      closedEyeFrames: closed.count < urls.count ? closed.map { urls[$0] } : [])
    }

    /// Face matching across frames: `value[face][frame]` is that face's index in the frame,
    /// or nil with the first frame that could not be matched.
    struct FaceTracks: Equatable {
        var value: [[Int]]?
        var failedFrame = 0
    }

    /// Initial experimental tolerance, pending evaluation on labelled group bursts.
    static let minimumFaceOverlap = 0.3

    /// Matches faces frame to frame, each to the face it overlaps most in the previous
    /// frame (intersection over union, at least `minimumFaceOverlap`), one to one.
    /// Every frame must hold the same number of faces. A single face needs no overlap:
    /// there is nothing to confuse it with, and the face-size check still applies.
    static func matchedFaces(_ frames: [[CGRect]]) -> FaceTracks {
        guard let first = frames.first, !first.isEmpty else { return FaceTracks(value: nil) }
        var tracks = first.indices.map { [$0] }
        for (frameIndex, boxes) in frames.enumerated().dropFirst() {
            guard boxes.count == first.count else { return FaceTracks(value: nil, failedFrame: frameIndex) }
            if first.count == 1 {
                tracks[0].append(0)
                continue
            }
            let previous = frames[frameIndex - 1]
            var pairs: [(track: Int, face: Int, overlap: Double)] = []
            for (trackIndex, track) in tracks.enumerated() {
                for (faceIndex, box) in boxes.enumerated() {
                    let overlap = intersectionOverUnion(previous[track[frameIndex - 1]], box)
                    if overlap >= minimumFaceOverlap { pairs.append((trackIndex, faceIndex, overlap)) }
                }
            }
            pairs.sort { $0.overlap == $1.overlap ? ($0.track, $0.face) < ($1.track, $1.face) : $0.overlap > $1.overlap }
            var assigned = [Int?](repeating: nil, count: tracks.count)
            var taken = Set<Int>()
            for pair in pairs where assigned[pair.track] == nil && !taken.contains(pair.face) {
                assigned[pair.track] = pair.face
                taken.insert(pair.face)
            }
            for (trackIndex, face) in assigned.enumerated() {
                guard let face else { return FaceTracks(value: nil, failedFrame: frameIndex) }
                tracks[trackIndex].append(face)
            }
        }
        return FaceTracks(value: tracks)
    }

    static func intersectionOverUnion(_ first: CGRect, _ second: CGRect) -> Double {
        let intersection = first.intersection(second)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        let shared = intersection.width * intersection.height
        let union = first.width * first.height + second.width * second.height - shared
        return union > 0 ? Double(shared / union) : 0
    }

    /// Per frame, the least detailed face, each face's detail divided by its own best
    /// frame so faces of different size and texture compare. `details[face][frame]`.
    /// With one face this is that face's detail relative to its peak.
    static func groupScores(_ details: [[Double]]) -> [Double] {
        guard let frameCount = details.first?.count else { return [] }
        let relative = details.map { face -> [Double] in
            let peak = face.max() ?? 0
            return face.map { peak > 0 ? $0 / peak : 0 }
        }
        return (0 ..< frameCount).map { frame in relative.map { $0[frame] }.min() ?? 0 }
    }

    /// Compare the full range so a gradual change across a burst is also rejected.
    static func comparableFaceSizes(_ sizes: [CGSize]) -> Bool {
        // Initial experimental tolerance, pending evaluation on labeled bursts.
        let maximumRatio = 1.25
        for dimensions in [sizes.map(\.width), sizes.map(\.height)] {
            guard dimensions.allSatisfy({ $0.isFinite && $0 > 0 }),
                  let smallest = dimensions.min(), let largest = dimensions.max(),
                  largest <= smallest * maximumRatio
            else { return false }
        }
        return true
    }

    static func rankedIndices(details: [Double]) -> [Int] {
        guard let peak = details.max() else { return [] }
        return details.indices.sorted {
            let left = Double($0) - 1.5 * (details[$0] / peak)
            let right = Double($1) - 1.5 * (details[$1] / peak)
            return left == right ? $0 < $1 : left < right
        }
    }
}
