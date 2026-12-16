import Foundation
import RawCullCore

/// Short sentences on the recommended and second-best Close-up cards, built
/// only from the existing ranking. Never claims subject, eye or AF-point
/// sharpness beyond what was measured, and never merges AI assessments in.
nonisolated enum BurstRecommendationExplanation {
    static func limit(hasAFPoint: Bool, usesOutline: Bool = false) -> String {
        if usesOutline {
            return "Sharpness is measured inside the subject's outline, not on this Close-up region."
        }
        return hasAFPoint
            ? "Sharpness is measured around the AF point, not on this Close-up region."
            : "Sharpness is measured on the main subject area, not on this Close-up region."
    }

    static func points(_ gap: Float) -> String {
        let value = Int((abs(gap) * 100).rounded())
        return switch value {
        case 0: "less than 1 point"
        case 1: "1 point"
        default: "\(value) points"
        }
    }

    /// - Parameter names: file names for the burst's frames, keyed by file ID.
    static func make(
        for evidence: BurstFrameEvidence,
        in result: BurstAnalysisResult?,
        names: [UUID: String],
    ) -> [String] {
        guard let result, !evidence.isWithheld, evidence.overall.availability.isAvailable else { return [] }
        let name = { (id: UUID?) in id.flatMap { names[$0] } ?? "the next frame" }
        let lines: [String] = if evidence.isManualOverride {
            manualOverrideLines(evidence, result: result, name: name)
        } else if evidence.isRecommended {
            recommendedLines(evidence, result: result, name: name)
        } else if evidence.isSecondBest {
            secondBestLines(evidence, result: result, name: name)
        } else {
            []
        }
        return lines.isEmpty ? [] : lines + [limit(hasAFPoint: evidence.hasAFPoint, usesOutline: evidence.usesOutline)]
    }

    private static func manualOverrideLines(
        _ evidence: BurstFrameEvidence, result: BurstAnalysisResult, name: (UUID?) -> String,
    ) -> [String] {
        let algorithmPick = result.candidates.first
        if evidence.isUserPick {
            guard let algorithmPick, algorithmPick.fileID != evidence.fileID,
                  let own = result.candidates.first(where: { $0.fileID == evidence.fileID })
            else { return ["Your pick, also ranked first."] }
            let gap = algorithmPick.overallScore - own.overallScore
            return ["Your pick. The ranking put \(name(algorithmPick.fileID)) first, \(points(gap)) higher."]
        }
        if evidence.isAlgorithmPick {
            return ["Ranked first by ranking score; you picked \(name(result.recommendedFileID))."]
        }
        return []
    }

    private static func recommendedLines(
        _ evidence: BurstFrameEvidence, result: BurstAnalysisResult, name: (UUID?) -> String,
    ) -> [String] {
        var lines: [String] = []
        if let runnerUp = result.candidates.dropFirst().first, let lead = evidence.leadOverNext {
            let ahead = "Ranking score \(points(lead)) ahead of \(name(runnerUp.fileID))"
            if evidence.sharpnessRank == 1 {
                lines.append("Sharpest frame; \(lowercasedFirst(ahead)).")
            } else if let sharper = sharpestID(in: result.candidates) {
                lines.append("\(ahead); \(name(sharper)) measures sharper.")
            } else {
                lines.append("\(ahead).")
            }
        } else {
            lines.append("Only ranked frame in this burst.")
        }
        if let caution = result.cautions.first {
            let title = BurstGroupPresentation.confidenceTitle(
                result.confidence, isSharpest: evidence.sharpnessRank == 1,
            )
            lines.append("\(title): \(lowercasedFirst(caution)).")
        }
        return lines
    }

    private static func secondBestLines(
        _ evidence: BurstFrameEvidence, result: BurstAnalysisResult, name: (UUID?) -> String,
    ) -> [String] {
        guard let algorithmPick = result.candidates.first, let lead = evidence.leadOverNext else { return [] }
        var contrast = "Ranking score \(points(lead)) behind \(name(algorithmPick.fileID))"
        let pickRank = BurstFrameEvidenceBuilder.sharpnessRank(of: algorithmPick.fileID, in: result.candidates)
        if let ownRank = evidence.sharpnessRank, let pickRank, ownRank < pickRank {
            contrast += ", though it measures sharper"
        }
        return [contrast + "."]
    }

    private static func sharpestID(in candidates: [BurstCandidateScore]) -> UUID? {
        candidates.filter { !$0.cautions.contains("Sharpness missing") }
            .max { $0.sharpnessComponent < $1.sharpnessComponent }?.fileID
    }

    private static func lowercasedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }
}
