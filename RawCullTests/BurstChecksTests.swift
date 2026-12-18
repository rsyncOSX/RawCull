@testable import RawCull
import Testing

@Suite("Burst checks panel")
@MainActor
struct BurstChecksTests {
    /// A scored catalog with 20 bursts that had no checks yet.
    private let ready = BurstChecks.Input(
        photoCount: 574, scoredPhotos: 574, resultsAreAvailable: true, burstCount: 20,
        softBurstsLeft: 20, softBurstsLeftInAll: 20, aiPhotos: 40,
    )

    private func checks(_ change: (inout BurstChecks.Input) -> Void = { _ in }) -> BurstChecks {
        var input = ready
        change(&input)
        return BurstChecks(input)
    }

    @Test func `the button names what it runs`() {
        let both = checks()
        #expect(both.softFrames == .willRun && both.aiComments == .willRun)
        #expect(both.runTitle == "Run Soft Frames and AI Comments")
        #expect(checks { $0.wantsSoftFrames = false }.runTitle == "Run AI Comments")
        #expect(checks { $0.wantsAIComments = false }.runTitle == "Run Soft Frames")
        let none = checks { $0.wantsSoftFrames = false; $0.wantsAIComments = false }
        #expect(!none.runsSoftFrames && !none.runsAIComments)
        #expect(none.softFrames == .notRun && none.aiComments == .notRun)
    }

    @Test func `scoring says whether it includes soft frames`() {
        let standard = checks { $0.isScoring = true }
        #expect(standard.sharpness == .scoring)
        #expect(standard.softFrames == .notIncludedInScoring && standard.aiComments == .notIncludedInScoring)
        #expect(!standard.offersSoftFrames && !standard.offersAIComments)
        #expect(checks { $0.isScoring = true; $0.scoringIncludesSoftFrames = true }.softFrames == .includedInScoring)
    }

    @Test func `outline scores leave only AI comments to run`() {
        let outline = checks {
            $0.scoresIncludeSoftFrames = true
            $0.softCheckedBursts = 20
            $0.softBurstsLeft = 0
            $0.softBurstsLeftInAll = 0
        }
        #expect(outline.softFrames == .doneWithScoring)
        #expect(!outline.offersSoftFrames)
        #expect(outline.runTitle == "Run AI Comments")
    }

    @Test func `sharpness says whether it used the outline`() {
        #expect(checks().sharpnessOutline == .off)
        #expect(checks { $0.scoresIncludeSoftFrames = true }.sharpnessOutline == .on)
        #expect(checks { $0.scoringIncludesSoftFrames = true }.sharpnessOutline == .off, "The setting changed after scoring")
        #expect(checks { $0.isScoring = true; $0.scoringIncludesSoftFrames = true }.sharpnessOutline == .on)
        #expect(checks { $0.scoredPhotos = 0; $0.scoringIncludesSoftFrames = true }.sharpnessOutline == .on)
    }

    @Test func `checked close calls leave the other bursts`() {
        let closeCalls = checks { $0.softCheckedBursts = 18; $0.softBurstsLeft = 0; $0.softBurstsLeftInAll = 2 }
        #expect(closeCalls.softFrames == .doneBursts(18, of: 20))
        #expect(closeCalls.offersSoftFrames && !closeCalls.runsSoftFrames)
    }

    @Test func `missing models are named`() {
        let noSAM3 = checks { $0.isSAM3Missing = true }
        #expect(noSAM3.softFrames == .needsSAM3 && !noSAM3.offersSoftFrames)
        #expect(noSAM3.runTitle == "Run AI Comments")
        let noQwen = checks { $0.isAIUnavailable = true }
        #expect(noQwen.aiComments == .unavailable && !noQwen.offersAIComments)
    }

    @Test func `a run shows what is running and what comes next`() {
        let soft = checks { $0.run = .softFramesThenAI(burst: 3, of: 20) }
        #expect(soft.softFrames == .running(burst: 3, of: 20) && soft.aiComments == .runsNext)
        let assessing = checks { $0.run = .aiComments(burst: 6, of: 20); $0.softCheckedBursts = 20 }
        #expect(assessing.softFrames == .doneBursts(20, of: 20))
        #expect(assessing.aiComments == .running(burst: 6, of: 20))
        let softOnly = checks { $0.run = .softFrames(burst: nil, of: 20); $0.aiAssessedBursts = 20 }
        #expect(softOnly.aiComments == .doneBursts(20, of: 20))
    }

    @Test func `running AI comments again says how many it deletes`() {
        let again = checks { $0.aiAssessedBursts = 20; $0.aiCommentCount = 40 }
        #expect(again.aiComments == .willReplace(40))
        #expect(again.aiComments.text == "Replaces 40 comments")
        #expect(again.aiCommentsEffect.contains("Deletes all present AI comments"))
        let kept = checks { $0.aiAssessedBursts = 20; $0.aiCommentCount = 40; $0.wantsAIComments = false }
        #expect(kept.aiComments == .doneBursts(20, of: 20))
        #expect(!kept.aiCommentsEffect.contains("Deletes"))
        #expect(kept.aiCommentsEffect.contains("until you quit"))
    }
}
