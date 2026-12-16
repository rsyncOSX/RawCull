import Foundation
import PhotoAnalysisKit
import RawCullCore

/// The measurements behind a burst recommendation for one frame, with where
/// they come from. Read-only: nothing here changes ratings, rankings or caches.
///
/// Wording rules (see Docs/plans/burst-evidence-steps-1-2.md): the stored
/// standard sharpness score is PhotoAnalysisKit's focus ratio, measured around the
/// recorded AF point when there is one, else on the main salient subject, else
/// on the inner frame. It is never measured on the Close-up region, and
/// `focusPointComponent` only records that an AF point exists.
nonisolated struct BurstFrameEvidence: Equatable, Sendable {
    enum Availability: Equatable, Sendable {
        case available
        /// Never scored, or no AF metadata.
        case missing(reason: String)
        /// Analysis running.
        case loading
        case failed(reason: String)
        /// Signature or file revision changed since scoring.
        case stale(reason: String)
        /// Cannot be compared with the other frames shown (set by comparability).
        case withheld(reason: String)

        var isAvailable: Bool {
            self == .available
        }
    }

    struct Value: Equatable, Sendable {
        let title: String
        let value: Float?
        var availability: Availability
        /// For example "Embedded preview · 1024 px · sharpness v8".
        let source: String
        /// For example "Around the recorded AF point".
        let region: String
    }

    let fileID: UUID
    /// The burst the frame belongs to; nil for frames outside any analysed burst.
    let burstID: Int?
    let burstSize: Int
    /// Position in the ranked order, 1-based.
    var rank: Int?
    /// Position by sharpness among the frames with a score, 1-based.
    var sharpnessRank: Int?
    /// The frame the ranking put first.
    let isAlgorithmPick: Bool
    /// The burst's recommended frame (the user's pick under a manual override).
    let isRecommended: Bool
    let isSecondBest: Bool
    let isManualOverride: Bool
    let hasAFPoint: Bool
    let scoredSignature: SharpnessScoringSignature?
    var sharpness: Value
    var burstRelativeSharpness: Value
    var afPoint: Value
    var overall: Value
    /// Ranking score minus the runner-up's for the leader, minus the
    /// leader's for every other frame.
    var leadOverNext: Float?
    let reasons: [String]
    let cautions: [String]

    /// Sharpness was measured inside the subject's outline instead of around the AF point.
    var usesOutline: Bool {
        sharpness.region == BurstFrameEvidenceBuilder.regionOutline
    }

    var isUserPick: Bool {
        isManualOverride && isRecommended
    }
}

nonisolated enum BurstFrameEvidenceBuilder {
    static let regionWithAF = "Around the recorded AF point"
    static let regionWithoutAF = "Main subject area, or the frame centre if none was found"
    static let regionOutline = "Inside the subject's outline, or around the AF point if none was found"

    /// - Parameters:
    ///   - storedSignature: the configuration that produced the scores; nil when unknown.
    ///   - currentSignature: the configuration the app would score with now.
    ///   - hasScore: whether a sharpness score exists for the frame.
    ///   - isScoring: sharpness scoring is running outside a burst analysis run.
    static func evidence(
        for fileID: UUID,
        in result: BurstAnalysisResult?,
        hasScore: Bool,
        hasAFPoint: Bool,
        signature storedSignature: SharpnessScoringSignature?,
        currentSignature: SharpnessScoringSignature,
        progress: BurstAnalysisProgress,
        isScoring: Bool = false,
    ) -> BurstFrameEvidence {
        let candidate = result?.candidates.first { $0.fileID == fileID }
        let signature = storedSignature ?? currentSignature
        let source = sourceDescription(signature)
        let region = if signature.outlineVersion != nil {
            regionOutline
        } else {
            hasAFPoint ? regionWithAF : regionWithoutAF
        }
        let isManualOverride = result?.reviewState == .manualWinnerOverride

        let shared: BurstFrameEvidence.Availability = if progress.step == .scoringSharpness
            || progress.step == .ranking || isScoring
        {
            .loading
        } else if let reason = staleReason(stored: storedSignature, current: currentSignature, hasScore: hasScore) {
            .stale(reason: reason)
        } else if result == nil || candidate == nil {
            .missing(reason: "Burst not analysed")
        } else if !hasScore {
            .missing(reason: "Not scored")
        } else {
            .available
        }

        let relativeAvailability: BurstFrameEvidence.Availability = if shared.isAvailable,
                                                                       candidate?.burstRelativeSharpnessComponent == nil
        {
            .missing(reason: relativeMissingReason(result))
        } else {
            shared
        }

        // A frame with no score is still ranked, on metadata alone.
        let overallAvailability: BurstFrameEvidence.Availability =
            shared == .missing(reason: "Not scored") ? .available : shared

        let afAvailability: BurstFrameEvidence.Availability = hasAFPoint
            ? .available : .missing(reason: "Not recorded")

        let candidates = result?.candidates ?? []
        let rank = candidates.firstIndex { $0.fileID == fileID }.map { $0 + 1 }
        let lead: Float? = if let candidate, let first = candidates.first {
            if first.fileID == fileID {
                candidates.dropFirst().first.map { candidate.overallScore - $0.overallScore }
            } else {
                candidate.overallScore - first.overallScore
            }
        } else {
            nil
        }

        return BurstFrameEvidence(
            fileID: fileID,
            burstID: result?.groupID,
            burstSize: result?.fileIDs.count ?? 0,
            rank: rank,
            sharpnessRank: hasScore ? sharpnessRank(of: fileID, in: candidates) : nil,
            isAlgorithmPick: candidates.first?.fileID == fileID,
            isRecommended: result?.recommendedFileID == fileID,
            isSecondBest: !isManualOverride && result?.secondBestFileID == fileID,
            isManualOverride: isManualOverride,
            hasAFPoint: hasAFPoint,
            scoredSignature: storedSignature,
            sharpness: .init(title: "Sharpness", value: candidate?.sharpnessComponent,
                             availability: shared, source: source, region: region),
            burstRelativeSharpness: .init(title: "Burst-relative", value: candidate?.burstRelativeSharpnessComponent,
                                          availability: relativeAvailability, source: source, region: region),
            afPoint: .init(title: "AF point", value: nil, availability: afAvailability,
                           source: "Camera metadata", region: hasAFPoint ? regionWithAF : ""),
            overall: .init(title: "Ranking score", value: candidate?.overallScore,
                           availability: overallAvailability, source: source,
                           region: "Sharpness, AF metadata, subject and exposure combined"),
            leadOverNext: lead,
            reasons: candidate?.reasons ?? [],
            cautions: candidate?.cautions ?? [],
        )
    }

    static func sourceDescription(_ signature: SharpnessScoringSignature) -> String {
        // Outline scoring always reads the full-size preview; the size and source settings don't apply.
        if let version = signature.outlineVersion {
            return "Full-size embedded preview · subject outline v\(version)"
        }
        let source = switch signature.scoringSource {
        case .embeddedPreview: "Embedded preview"
        case .rawDemosaic: "RAW demosaic"
        }
        let version = signature.analysisDescriptor.map { " · sharpness v\($0.algorithmVersion)" } ?? ""
        return "\(source) · \(signature.thumbnailMaxPixelSize) px\(version)"
    }

    /// Names the signature fields that changed, or nil when the scores match.
    static func staleReason(
        stored: SharpnessScoringSignature?,
        current: SharpnessScoringSignature,
        hasScore: Bool,
    ) -> String? {
        guard let stored else {
            return hasScore ? "Scoring settings unknown" : nil
        }
        let fields = BurstEvidenceComparability.differingFields(stored, current)
        guard !fields.isEmpty else { return nil }
        return BurstEvidenceComparability.differentSettings(fields)
    }

    private static func relativeMissingReason(_ result: BurstAnalysisResult?) -> String {
        let scored = result?.candidates.count { !$0.cautions.contains("Sharpness missing") } ?? 0
        return scored < 2 ? "Fewer than two frames scored" : "Frames too similar to spread"
    }

    static func sharpnessRank(of fileID: UUID, in candidates: [BurstCandidateScore]) -> Int? {
        let scored = candidates.filter { !$0.cautions.contains("Sharpness missing") }
        guard let own = scored.first(where: { $0.fileID == fileID }) else { return nil }
        return scored.count { $0.sharpnessComponent > own.sharpnessComponent } + 1
    }
}
