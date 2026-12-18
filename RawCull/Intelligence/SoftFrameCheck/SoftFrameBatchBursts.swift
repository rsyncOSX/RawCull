import Foundation
import RawCullCore

/// Which bursts a soft-frame check over many bursts covers.
enum SoftFrameBatchScope: Equatable {
    /// Bursts where the analysis was unsure between two frames, low confidence first.
    case closestCalls
    /// Every burst, in group order.
    case all
}

/// The bursts that a soft-frame check over many bursts has left to do. Reviewed bursts are
/// skipped, because the photographer is done with them, and so are bursts already checked.
struct SoftFrameBatchBursts {
    struct Candidate {
        let groupID: Int
        let files: [FileItem]
        /// Nil when the burst isn't a close call.
        let closeCallConfidence: BurstDecisionConfidence?
    }

    /// Open, unchecked bursts in group order.
    let open: [Candidate]
    let all: [[FileItem]]
    let closestCalls: [[FileItem]]

    subscript(scope: SoftFrameBatchScope) -> [[FileItem]] {
        switch scope {
        case .all: all
        case .closestCalls: closestCalls
        }
    }

    init(candidates: [Candidate], isReviewed: (Int) -> Bool, isChecked: ([FileItem]) -> Bool) {
        let open = candidates.filter { !isReviewed($0.groupID) && !isChecked($0.files) }
        self.open = open
        all = open.map(\.files)
        closestCalls = (open.filter { $0.closeCallConfidence == .low } + open.filter { $0.closeCallConfidence == .medium })
            .map(\.files)
    }

    /// Bursts with at least two frames in the catalog, in group order.
    static func candidates(groups: [BurstGroup], results: [Int: BurstAnalysisResult], files: [FileItem]) -> [Candidate] {
        let filesByID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return groups.sorted { $0.id < $1.id }.compactMap { group in
            let members = group.fileIDs.compactMap { filesByID[$0] }
            guard group.id != -1, members.count > 1 else { return nil }
            let closeCall = results[group.id].flatMap { BurstBatchAssessment.isClosestCall($0) ? $0.confidence : nil }
            return Candidate(groupID: group.id, files: members, closeCallConfidence: closeCall)
        }
    }
}
