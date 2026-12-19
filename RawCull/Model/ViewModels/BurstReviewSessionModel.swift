import Foundation
import Observation
import RawCullCore

/// Application-lifetime review decisions, independent of image and viewport state.
@MainActor
@Observable
final class BurstReviewSessionModel {
    private(set) var results: [Int: BurstAnalysisResult] = [:] {
        didSet { contentRevision &+= 1 }
    }

    private(set) var contentRevision: UInt64 = 0
    /// What the soft-frame check measured in the bursts it ranks: each frame's share of the
    /// burst's sharpest, by group. Other bursts are ranked with the standard scores.
    private(set) var outlineScores: [Int: [UUID: Float]] = [:]
    /// The standard rankings the check replaced, put back when its results go away.
    @ObservationIgnored private var replacedRankings: [Int: BurstAnalysisResult] = [:]
    private(set) var reviewStates: [Int: BurstReviewState] = [:]
    var queueFilter: BurstReviewQueueFilter = .all
    var activeComparisonGroupID: Int?
    var lastUndoEntry: BurstUndoEntry?

    func applyAnalysis(rankings: [BurstAnalysisResult], restoredReviewStates: [Int: BurstReviewState]) {
        reviewStates = restoredReviewStates
        replaceRankings(Dictionary(uniqueKeysWithValues: rankings.map { ($0.groupID, $0) }))
    }

    /// Takes standard rankings. The soft-frame check's rankings must be applied again afterwards.
    func replaceRankings(_ rankings: [Int: BurstAnalysisResult]) {
        outlineScores = [:]
        replacedRankings = [:]
        results = rankings
    }

    /// Every burst ranked with the standard scores. These are saved; the soft-frame check
    /// saves its own measurements, and its rankings are made from them.
    var standardResults: [Int: BurstAnalysisResult] {
        results.merging(replacedRankings.map { groupID, ranking in
            var ranking = ranking
            ranking.reviewState = results[groupID]?.reviewState ?? ranking.reviewState
            return (groupID, ranking)
        }, uniquingKeysWith: { _, standard in standard })
    }

    /// Ranks bursts with the soft-frame check's `rankings`, made from `scores`, and puts the
    /// standard ranking back for bursts with empty scores.
    func applyOutlineRankings(_ rankings: [BurstAnalysisResult], scores: [Int: [UUID: Float]]) {
        var updated = results
        for (groupID, groupScores) in scores where groupScores.isEmpty {
            outlineScores[groupID] = nil
            if var standard = replacedRankings.removeValue(forKey: groupID) {
                standard.reviewState = results[groupID]?.reviewState ?? standard.reviewState
                updated[groupID] = standard
            }
        }
        for var ranking in rankings {
            guard let present = results[ranking.groupID], let groupScores = scores[ranking.groupID] else { continue }
            if replacedRankings[ranking.groupID] == nil {
                replacedRankings[ranking.groupID] = present
            }
            ranking.reviewState = present.reviewState
            updated[ranking.groupID] = ranking
            outlineScores[ranking.groupID] = groupScores
        }
        results = updated
    }

    /// Regrouping restores explicit workflow states before recomputing rankings.
    func restoreReviewStates(_ states: [Int: BurstReviewState]) {
        reviewStates = states
    }

    func applyManualWinnerOverride(groupID: Int, winnerID: UUID) {
        reviewStates[groupID] = .manualWinnerOverride
        guard var result = results[groupID] else { return }
        result.recommendedFileID = winnerID
        result.secondBestFileID = result.candidates.first { $0.fileID != winnerID }?.fileID
        result.reviewState = .manualWinnerOverride
        results[groupID] = result
    }

    /// Returns whether the caller should persist the decision. Manual overrides
    /// retain their existing result and do not trigger another persistence request.
    func markDecisionApplied(groupID: Int, scopedGroups: [BurstGroup]) -> Bool {
        if results[groupID]?.reviewState == .manualWinnerOverride {
            reviewStates[groupID] = .manualWinnerOverride
            return false
        }
        setReviewState(.decisionApplied, groupID: groupID, scopedGroups: scopedGroups)
        return true
    }

    func synchronizeResultReviewStateAfterUndo(groupID: Int) {
        guard var result = results[groupID] else { return }
        result.reviewState = reviewStates[groupID] ?? .none
        results[groupID] = result
    }

    func filteredGroups(in scopedGroups: [BurstGroup]) -> [BurstGroup] {
        switch queueFilter {
        case .all:
            return scopedGroups.filter { $0.fileIDs.count > 1 }

        case .singleImages:
            return scopedGroups.filter { $0.fileIDs.count == 1 }

        case .needsReview, .deferred, .markedReviewed, .reviewed:
            break
        }

        return scopedGroups.filter { group in
            guard group.fileIDs.count > 1 else { return false }
            guard let result = results[group.id] else {
                return queueFilter == .needsReview
            }
            return BurstReviewQueuePolicy.includes(result, filter: queueFilter)
        }
    }

    func reviewState(groupID: Int, scopedGroups: [BurstGroup]) -> BurstReviewState {
        guard groupID == -1 else {
            return reviewStates[groupID] ?? results[groupID]?.reviewState ?? .none
        }
        let groups = scopedGroups.filter { $0.fileIDs.count == 1 }
        guard let first = groups.first else { return .none }
        let state = reviewStates[first.id] ?? .none
        return groups.allSatisfy { (reviewStates[$0.id] ?? .none) == state } ? state : .none
    }

    func setReviewState(_ state: BurstReviewState, groupID: Int, scopedGroups: [BurstGroup]) {
        if groupID == -1 {
            for group in scopedGroups where group.fileIDs.count == 1 {
                setReviewState(state, groupID: group.id, scopedGroups: scopedGroups)
            }
            return
        }
        switch state {
        case .none:
            reviewStates.removeValue(forKey: groupID)

        default:
            reviewStates[groupID] = state
        }
        if var result = results[groupID] {
            result.reviewState = state
            results[groupID] = result
        }
    }

    func reset() {
        replaceRankings([:])
        reviewStates = [:]
        queueFilter = .all
        activeComparisonGroupID = nil
        lastUndoEntry = nil
    }
}
