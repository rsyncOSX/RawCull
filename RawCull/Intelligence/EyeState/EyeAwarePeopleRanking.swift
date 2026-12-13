import Foundation

/// Adjusts People Ranking's order with eye state. RawCull's `PeopleRankingPreview`
/// orders frames by face detail; this moves frames whose single face has closed eyes
/// after every other frame. Nothing else moves.
nonisolated enum EyeAwarePeopleRanking {
    /// - Parameters:
    ///   - baseline: frame indices in People Ranking's order (`rankedIndices(details:)`).
    ///   - eyeStates: per frame, in frame-index order; `nil` when unavailable.
    /// - Returns: closed-eye frames last, each group in baseline order. The baseline is
    ///   returned unchanged when every frame is closed, when none is, or when the inputs
    ///   don't describe the same frames.
    static func order(baseline: [Int], eyeStates: [EyeState?]) -> [Int] {
        guard Set(baseline) == Set(eyeStates.indices), baseline.count == eyeStates.count else { return baseline }
        let isClosed = { (index: Int) in eyeStates[index] == .closed }
        let closed = baseline.filter(isClosed)
        guard !closed.isEmpty, closed.count < baseline.count else { return baseline }
        return baseline.filter { !isClosed($0) } + closed
    }

    /// The same adjustment applied to the frames themselves. Frames are returned unchanged
    /// when the baseline doesn't cover exactly these frames.
    static func order<Frame>(_ frames: [Frame], baseline: [Int], eyeStates: [EyeState?]) -> [Frame] {
        guard baseline.count == frames.count, Set(baseline) == Set(frames.indices) else { return frames }
        return order(baseline: baseline, eyeStates: eyeStates).map { frames[$0] }
    }
}
