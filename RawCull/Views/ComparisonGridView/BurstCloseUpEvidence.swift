import Foundation
import PhotoEvidenceContracts
import RawCullCore

/// One Close-up frame as the workspace sees it.
nonisolated struct BurstCloseUpEvidenceInput: Equatable, Sendable {
    let url: URL
    let fileID: UUID
    let result: BurstAnalysisResult?
    let hasScore: Bool
    let hasAFPoint: Bool
    /// The soft-frame check ranks the frame's burst.
    var usesOutline = false
}

/// Everything shared by the Close-up cards of one burst workspace.
nonisolated struct BurstCloseUpEvidenceContext {
    let groupID: Int
    let names: [UUID: String]
    let storedSignature: SharpnessScoringSignature?
    let currentSignature: SharpnessScoringSignature
    let progress: BurstAnalysisProgress
    let isScoring: Bool
    let shownAsRAW: Bool
}

/// Maps burst evidence to the generic Close-up card evidence. All wording for
/// the cards lives here and in `BurstRecommendationExplanation`.
nonisolated enum BurstCloseUpEvidencePresenter {
    static func frameEvidence(
        _ evidence: BurstFrameEvidence,
        confidence: BurstDecisionConfidence?,
        explanation: [String],
        isOtherBurst: Bool,
        scoredWith signature: SharpnessScoringSignature,
        shownAsRAW: Bool,
    ) -> CloseUpFrameEvidence {
        let (badge, tone) = badge(evidence, confidence: confidence, isOtherBurst: isOtherBurst)
        let region = evidence.usesOutline ? "inside the subject's outline, or around the AF point if none was found"
            : evidence.hasAFPoint ? "around the recorded AF point"
            : "on the main subject area, or the frame centre if none was found"
        let sharpnessHelp = "Relative to the sharpest frame in this burst (100%). Measured \(region), "
            + "not on the Close-up region. \(evidence.sharpness.source)."
        let rankText = evidence.rank.map { "Rank \($0) of \(evidence.burstSize) in the ranked order." } ?? ""
        return CloseUpFrameEvidence(
            badge: badge,
            badgeTone: tone,
            lines: [
                line(evidence.sharpness,
                     detail: evidence.usesOutline ? "outline" : evidence.hasAFPoint ? "AF area" : "subject area",
                     help: sharpnessHelp),
                line(evidence.burstRelativeSharpness,
                     detail: evidence.sharpnessRank.map { "#\($0) of \(evidence.burstSize)" } ?? "",
                     help: "Where this frame sits between the softest (0%) and sharpest (100%) scored "
                         + "frames in this burst. \(sharpnessHelp)"),
                line(evidence.overall,
                     detail: leadText(evidence),
                     help: "Combines sharpness (62%), whether an AF point was recorded (12%), subject (10%) "
                         + "and exposure and metadata stability (16%). \(rankText)"),
                afLine(evidence)
            ],
            provenance: provenance(signature, shownAsRAW: shownAsRAW),
            provenanceHelp: "Scores: \(BurstFrameEvidenceBuilder.sourceDescription(signature)). "
                + "Close-up shows \(shownAsRAW ? "the developed RAW" : "the embedded preview"). "
                + "Values are relative to this burst only.",
            explanation: explanation.isEmpty ? withheldReason(evidence).map { [$0] } ?? [] : explanation,
            summary: summary(evidence),
        )
    }

    /// Shown while the card's scoring is folded. Nil falls back to the sharpness
    /// row, which says why there is no score.
    static func summary(_ evidence: BurstFrameEvidence) -> String? {
        guard evidence.sharpness.availability.isAvailable else { return nil }
        let sharpness = percent(evidence.sharpness.value)
        guard evidence.burstRelativeSharpness.availability.isAvailable, let rank = evidence.sharpnessRank else {
            return sharpness
        }
        return "\(sharpness) · #\(rank) of \(evidence.burstSize)"
    }

    /// The full reason behind a withheld or stale value, shown once per card;
    /// the rows only carry a short label.
    static func withheldReason(_ evidence: BurstFrameEvidence) -> String? {
        for value in [evidence.sharpness, evidence.burstRelativeSharpness, evidence.overall] {
            switch value.availability {
            case let .withheld(reason), let .stale(reason): return reason + "."
            default: continue
            }
        }
        return nil
    }

    /// Builds, compares and formats evidence for every Close-up frame shown.
    static func cards(
        for frames: [BurstCloseUpEvidenceInput], referenceURL: URL?, context: BurstCloseUpEvidenceContext,
    ) -> [URL: CloseUpFrameEvidence] {
        // The soft-frame check drops stale results itself and doesn't depend on the scoring settings.
        let outlineSignature = context.currentSignature.measuredInsideOutline
        let built = frames.map { frame in
            BurstFrameEvidenceBuilder.evidence(
                for: frame.fileID, in: frame.result, hasScore: frame.hasScore, hasAFPoint: frame.hasAFPoint,
                signature: frame.usesOutline ? outlineSignature : context.storedSignature,
                currentSignature: frame.usesOutline ? outlineSignature : context.currentSignature,
                progress: context.progress, isScoring: context.isScoring,
            )
        }
        let referenceID = frames.first { $0.url == referenceURL }?.fileID
        let compared = BurstEvidenceComparability.compare(built, referenceFileID: referenceID)
        var cards: [URL: CloseUpFrameEvidence] = [:]
        for (frame, evidence) in zip(frames, compared) where cards[frame.url] == nil {
            let isOtherBurst = evidence.burstID.map { $0 != context.groupID } ?? false
            let explanation = isOtherBurst ? []
                : BurstRecommendationExplanation.make(for: evidence, in: frame.result, names: context.names)
            cards[frame.url] = frameEvidence(
                evidence, confidence: frame.result?.confidence, explanation: explanation,
                isOtherBurst: isOtherBurst, scoredWith: frame.usesOutline ? outlineSignature : context.storedSignature ?? context.currentSignature,
                shownAsRAW: context.shownAsRAW,
            )
        }
        return cards
    }

    static func badge(
        _ evidence: BurstFrameEvidence, confidence: BurstDecisionConfidence?, isOtherBurst: Bool,
    ) -> (String?, CloseUpFrameEvidence.BadgeTone) {
        if isOtherBurst { return ("Other burst", .neutral) }
        if evidence.isUserPick { return ("Your pick", .manual) }
        if evidence.isManualOverride, evidence.isAlgorithmPick { return ("Ranked first", .neutral) }
        if evidence.isRecommended {
            let level = confidence.map { " · \(confidenceText($0, isSharpest: evidence.sharpnessRank == 1))" } ?? ""
            return ("★ Recommended\(level)", .recommended)
        }
        if evidence.isSecondBest { return ("Ranked second", .secondary) }
        return (nil, .neutral)
    }

    static func confidenceText(_ confidence: BurstDecisionConfidence, isSharpest: Bool) -> String {
        switch confidence {
        case .high: BurstGroupPresentation.confidenceTitle(.high, isSharpest: isSharpest)
        case .medium: "Medium confidence"
        case .low: "Low confidence"
        }
    }

    static func provenance(_ signature: SharpnessScoringSignature, shownAsRAW: Bool) -> String {
        // Outline scoring reads the embedded preview whatever the source setting says.
        let scoredAsRAW = signature.scoringSource == .rawDemosaic && signature.outlineVersion == nil
        let scored = scoredAsRAW ? "RAW demosaic" : "embedded preview"
        guard scoredAsRAW == shownAsRAW else {
            return "Scored on \(scored); shown as \(shownAsRAW ? "developed RAW" : "embedded preview")"
        }
        return "Scored on \(BurstFrameEvidenceBuilder.sourceDescription(signature))"
    }

    static func percent(_ value: Float?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(Int((min(max(value, 0), 1) * 100).rounded()))%"
    }

    static func leadText(_ evidence: BurstFrameEvidence) -> String {
        guard let lead = evidence.leadOverNext, lead.isFinite else {
            return evidence.rank.map { "#\($0)" } ?? ""
        }
        let points = Int((abs(lead) * 100).rounded())
        if evidence.rank == 1 { return "#1 · +\(points) pts" }
        return evidence.rank.map { "#\($0) · −\(points) pts" } ?? "−\(points) pts"
    }

    private static func line(_ value: BurstFrameEvidence.Value, detail: String, help: String) -> CloseUpEvidenceLine {
        let (state, reason) = state(value.availability)
        return CloseUpEvidenceLine(
            title: value.title, value: percent(value.value),
            detail: state == .available ? detail : shortReason(state, reason),
            state: state, help: state == .available || reason.isEmpty ? help : "\(reason). \(help)",
        )
    }

    private static func afLine(_ evidence: BurstFrameEvidence) -> CloseUpEvidenceLine {
        let (state, reason) = state(evidence.afPoint.availability)
        if evidence.usesOutline {
            return CloseUpEvidenceLine(
                title: evidence.afPoint.title,
                detail: state == .available ? "Recorded · not used" : reason,
                state: state,
                help: "Sharpness is measured inside the subject's outline. "
                    + "The AF point is used only when no outline was found.",
            )
        }
        return CloseUpEvidenceLine(
            title: evidence.afPoint.title,
            detail: state == .available ? "Recorded · scored around it" : reason,
            state: state,
            help: evidence.hasAFPoint
                ? "The camera recorded an AF point and sharpness is measured around it. "
                + "Whether the AF point sits on the subject is not checked."
                : "No AF point in the camera metadata, so sharpness is measured on the main subject area.",
        )
    }

    private static func shortReason(_ state: CloseUpEvidenceState, _ reason: String) -> String {
        switch state {
        case .withheld: "Not comparable"
        case .stale: "Out of date"
        default: reason
        }
    }

    private static func state(_ availability: BurstFrameEvidence.Availability) -> (CloseUpEvidenceState, String) {
        switch availability {
        case .available: (.available, "")
        case let .missing(reason): (.missing, reason)
        case .loading: (.loading, "Measuring…")
        case let .failed(reason): (.failed, reason)
        case let .stale(reason): (.stale, reason)
        case let .withheld(reason): (.withheld, reason)
        }
    }
}
