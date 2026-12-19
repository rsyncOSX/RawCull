import Foundation

/// Withholds values that cannot be compared across the frames shown together.
///
/// Every sharpness value is relative to its own burst: `BurstRankingEngine`
/// is called with `maxScore` set to the burst's sharpest frame
/// (`SharpnessScoringModel.rankBursts`). So no value compares across bursts,
/// not even the normalized sharpness.
nonisolated enum BurstEvidenceComparability {
    static let differentBursts = "Frames are from different bursts; burst-relative values do not compare"
    static let referenceOutsideBurst = "Reference is outside this burst"
    static let fileChanged = "File changed after scoring"

    static func differentSettings(_ fields: [String]) -> String {
        fields.isEmpty
            ? "Scored with different settings"
            : "Scored with different settings (\(fields.joined(separator: ", ")))"
    }

    /// - Parameters:
    ///   - frames: evidence for every frame shown, reference included.
    ///   - referenceFileID: the pinned reference, when there is one.
    ///   - changedFileIDs: frames whose file changed after they were scored.
    static func compare(
        _ frames: [BurstFrameEvidence],
        referenceFileID: UUID? = nil,
        changedFileIDs: Set<UUID> = [],
    ) -> [BurstFrameEvidence] {
        let selected = frames.filter { $0.fileID != referenceFileID }
        let selectedBursts = Set(selected.map(\.burstID))
        let homeBurst: Int? = selectedBursts.count == 1 ? selectedBursts.first.flatMap(\.self) : nil
        let spansBursts = selectedBursts.count > 1

        // A reference from another burst is withheld anyway, so how it was measured doesn't
        // matter: the soft-frame check ranks some bursts and not others.
        func isOutsideReference(_ frame: BurstFrameEvidence) -> Bool {
            !spansBursts && frame.fileID == referenceFileID && frames.count > 1
                && (frame.burstID == nil || frame.burstID != homeBurst)
        }
        let signatures = frames.filter { !isOutsideReference($0) }.compactMap(\.scoredSignature)
        let mixedSignatureFields = signatures.dropFirst().reduce(into: [String]()) { fields, signature in
            guard let first = signatures.first else { return }
            for field in differingFields(first, signature) where !fields.contains(field) {
                fields.append(field)
            }
        }

        return frames.map { frame in
            var updated = frame
            if changedFileIDs.contains(frame.fileID) {
                updated.withholdAll(reason: fileChanged)
                return updated
            }
            if !mixedSignatureFields.isEmpty, !isOutsideReference(frame) {
                updated.withholdScores(reason: differentSettings(mixedSignatureFields))
            }
            if spansBursts {
                updated.withholdScores(reason: differentBursts)
            } else if isOutsideReference(frame) {
                updated.withholdScores(reason: referenceOutsideBurst)
            }
            return updated
        }
    }

    static func differingFields(_ lhs: SharpnessScoringSignature, _ rhs: SharpnessScoringSignature) -> [String] {
        var fields: [String] = []
        if lhs.scoringSource != rhs.scoringSource { fields.append("source") }
        if lhs.analysisDescriptor != rhs.analysisDescriptor { fields.append("algorithm") }
        if lhs.thumbnailMaxPixelSize != rhs.thumbnailMaxPixelSize { fields.append("size") }
        if lhs.inputPipelineVersion != rhs.inputPipelineVersion { fields.append("input pipeline") }
        if lhs.outlineVersion != rhs.outlineVersion { fields.append("subject outline") }
        return fields
    }
}

nonisolated extension BurstFrameEvidence {
    /// Withholds the burst-relative values and the rank; AF metadata stays.
    mutating func withholdScores(reason: String) {
        for keyPath in [\Self.sharpness, \Self.burstRelativeSharpness, \Self.overall] {
            self[keyPath: keyPath].withhold(reason: reason)
        }
        rank = nil
        sharpnessRank = nil
        leadOverNext = nil
    }

    mutating func withholdAll(reason: String) {
        withholdScores(reason: reason)
        afPoint.withhold(reason: reason)
    }

    /// True when any burst-relative value was withheld.
    var isWithheld: Bool {
        [sharpness, burstRelativeSharpness, overall].contains {
            if case .withheld = $0.availability { true } else { false }
        }
    }
}

nonisolated extension BurstFrameEvidence.Value {
    /// Withholding never hides a more specific reason (loading, stale, missing).
    mutating func withhold(reason: String) {
        // The first reason wins; a more specific state (missing, stale, ...) stays.
        guard availability == .available else { return }
        availability = .withheld(reason: reason)
    }
}
