import Foundation
import PhotoAnalysisKit
import PhotoEvidenceContracts
@testable import RawCull
import RawCullCore
import Testing

/// Shared fixtures for the burst evidence suites.
@MainActor
enum BurstEvidenceFixture {
    static let a = UUID()
    static let b = UUID()
    static let c = UUID()
    static let names = [a: "DSC07124.ARW", b: "DSC07119.ARW", c: "DSC07118.ARW"]

    static var signature: SharpnessScoringSignature {
        SharpnessScoringSignature(thumbnailMaxPixelSize: 1024, config: FocusDetectorConfig())
    }

    static func candidate(
        _ id: UUID, overall: Float, sharpness: Float, relative: Float?, scored: Bool = true,
    ) -> BurstCandidateScore {
        BurstCandidateScore(
            fileID: id, overallScore: overall, sharpnessComponent: sharpness,
            burstRelativeSharpnessComponent: relative, focusPointComponent: 0.7,
            saliencyComponent: 0.6, metadataComponent: 0.7, confidence: .medium,
            reasons: scored ? ["Sharpness measured"] : [], cautions: scored ? [] : ["Sharpness missing"],
        )
    }

    /// Ranked a, b, c; a leads b by 0.09.
    static func result(
        groupID: Int = 8,
        confidence: BurstDecisionConfidence = .medium,
        cautions: [String] = ["Top two are close"],
        reviewState: BurstReviewState = .none,
        candidates: [BurstCandidateScore]? = nil,
        recommended: UUID? = nil,
        secondBest: UUID? = nil,
    ) -> BurstAnalysisResult {
        let ranked = candidates ?? [
            candidate(a, overall: 0.86, sharpness: 1.0, relative: 1.0),
            candidate(b, overall: 0.77, sharpness: 0.9, relative: 0.6),
            candidate(c, overall: 0.60, sharpness: 0.7, relative: 0.0)
        ]
        return BurstAnalysisResult(
            groupID: groupID, fileIDs: [a, b, c], candidates: ranked,
            recommendedFileID: recommended ?? ranked.first?.fileID,
            secondBestFileID: secondBest ?? ranked.dropFirst().first?.fileID,
            confidence: confidence, reviewState: reviewState, isSafeForOneClickCulling: false,
            reasons: [], cautions: cautions,
        )
    }

    static func evidence(
        _ id: UUID,
        in result: BurstAnalysisResult? = result(),
        hasScore: Bool = true,
        hasAFPoint: Bool = true,
        stored: SharpnessScoringSignature? = signature,
        current: SharpnessScoringSignature = signature,
        progress: BurstAnalysisProgress = BurstAnalysisProgress(),
    ) -> BurstFrameEvidence {
        BurstFrameEvidenceBuilder.evidence(
            for: id, in: result, hasScore: hasScore, hasAFPoint: hasAFPoint,
            signature: stored, currentSignature: current, progress: progress,
        )
    }
}

@Suite("Burst frame evidence") @MainActor
struct BurstFrameEvidenceTests {
    typealias Fixture = BurstEvidenceFixture

    @Test func `available values carry rank, lead and provenance`() {
        let leader = Fixture.evidence(Fixture.a)
        #expect(leader.sharpness.availability == .available)
        #expect(leader.sharpness.value == 1.0)
        #expect(leader.rank == 1)
        #expect(leader.sharpnessRank == 1)
        #expect(leader.isRecommended && leader.isAlgorithmPick && !leader.isSecondBest)
        #expect(abs((leader.leadOverNext ?? 0) - 0.09) < 0.0001)
        #expect(leader.sharpness.region == BurstFrameEvidenceBuilder.regionWithAF)
        #expect(leader.sharpness.source.hasPrefix("Embedded preview · 1024 px · sharpness v"))

        let second = Fixture.evidence(Fixture.b)
        #expect(second.isSecondBest)
        #expect(second.rank == 2)
        #expect(abs((second.leadOverNext ?? 0) + 0.09) < 0.0001)
    }

    @Test func `outline scores say where they were measured`() {
        var outline = Fixture.signature
        outline.outlineVersion = 1
        // The source setting doesn't apply to outline scoring.
        outline.scoringSource = .rawDemosaic
        let result = Fixture.result()
        let evidence = Fixture.evidence(Fixture.a, in: result, stored: outline, current: outline)
        #expect(evidence.sharpness.availability == .available)
        #expect(evidence.usesOutline)
        #expect(evidence.sharpness.region == BurstFrameEvidenceBuilder.regionOutline)
        #expect(evidence.sharpness.source == "Full-size embedded preview · subject outline v1")
        #expect(!Fixture.evidence(Fixture.a).usesOutline)

        let text = BurstRecommendationExplanation.make(for: evidence, in: result, names: Fixture.names)
        #expect(text.last == "Sharpness is measured inside the subject's outline, not on this Close-up region.")
        let provenance = BurstCloseUpEvidencePresenter.provenance(outline, shownAsRAW: false)
        #expect(provenance == "Scored on Full-size embedded preview · subject outline v1")
        let card = BurstCloseUpEvidencePresenter.frameEvidence(
            evidence, confidence: nil, explanation: [], isOtherBurst: false, scoredWith: outline, shownAsRAW: false,
        )
        #expect(!card.lines.map { "\($0.detail) \($0.help)" }.joined().contains("measured around"))
        #expect(card.lines.first?.detail == "outline")
    }

    @Test(arguments: [BurstAnalysisStep.scoringSharpness, .ranking])
    func `values are loading while analysis runs`(step: BurstAnalysisStep) {
        let evidence = Fixture.evidence(Fixture.a, progress: BurstAnalysisProgress(step: step))
        #expect(evidence.sharpness.availability == .loading)
        #expect(evidence.burstRelativeSharpness.availability == .loading)
        #expect(evidence.overall.availability == .loading)
        #expect(evidence.afPoint.availability == .available)
    }

    @Test func `stale names each changed signature field`() {
        var source = Fixture.signature
        source.scoringSource = .rawDemosaic
        #expect(Fixture.evidence(Fixture.a, current: source).sharpness.availability
            == .stale(reason: "Scored with different settings (source)"))

        var size = Fixture.signature
        size.thumbnailMaxPixelSize = 512
        #expect(Fixture.evidence(Fixture.a, current: size).sharpness.availability
            == .stale(reason: "Scored with different settings (size)"))

        var pipeline = Fixture.signature
        pipeline.inputPipelineVersion = 0
        #expect(Fixture.evidence(Fixture.a, current: pipeline).overall.availability
            == .stale(reason: "Scored with different settings (input pipeline)"))

        var outline = Fixture.signature
        outline.outlineVersion = 1
        #expect(Fixture.evidence(Fixture.a, current: outline).sharpness.availability
            == .stale(reason: "Scored with different settings (subject outline)"))

        var algorithm = Fixture.signature
        algorithm.analysisDescriptor = nil
        #expect(Fixture.evidence(Fixture.a, current: algorithm).burstRelativeSharpness.availability
            == .stale(reason: "Scored with different settings (algorithm)"))

        #expect(Fixture.evidence(Fixture.a, stored: nil).sharpness.availability == .stale(reason: "Scoring settings unknown"))
    }

    @Test func `missing score keeps the ranking score but not sharpness`() {
        let result = Fixture.result(candidates: [
            Fixture.candidate(Fixture.a, overall: 0.86, sharpness: 1.0, relative: nil),
            Fixture.candidate(Fixture.b, overall: 0.40, sharpness: 0, relative: nil, scored: false)
        ])
        let unscored = Fixture.evidence(Fixture.b, in: result, hasScore: false)
        #expect(unscored.sharpness.availability == .missing(reason: "Not scored"))
        #expect(unscored.burstRelativeSharpness.availability == .missing(reason: "Not scored"))
        #expect(unscored.overall.availability == .available)
        #expect(unscored.sharpnessRank == nil)

        let scored = Fixture.evidence(Fixture.a, in: result)
        #expect(scored.burstRelativeSharpness.availability == .missing(reason: "Fewer than two frames scored"))
    }

    @Test func `missing AF point is reported and changes the region`() {
        let evidence = Fixture.evidence(Fixture.a, hasAFPoint: false)
        #expect(evidence.afPoint.availability == .missing(reason: "Not recorded"))
        #expect(evidence.sharpness.region == BurstFrameEvidenceBuilder.regionWithoutAF)
        #expect(evidence.sharpness.availability == .available)
    }

    @Test func `frame outside any analysed burst is missing`() {
        let evidence = Fixture.evidence(UUID(), in: nil)
        #expect(evidence.burstID == nil)
        #expect(evidence.sharpness.availability == .missing(reason: "Burst not analysed"))
        #expect(evidence.overall.availability == .missing(reason: "Burst not analysed"))
    }

    @Test func `manual override marks your pick and the ranking's pick`() {
        let result = Fixture.result(reviewState: .manualWinnerOverride, recommended: Fixture.b, secondBest: Fixture.a)
        let pick = Fixture.evidence(Fixture.b, in: result)
        #expect(pick.isUserPick)
        #expect(!pick.isSecondBest)
        let ranked = Fixture.evidence(Fixture.a, in: result)
        #expect(ranked.isAlgorithmPick && !ranked.isRecommended && !ranked.isSecondBest)
    }

    @Test func `high confidence says sharpest only when the first frame measured sharpest`() {
        let sharpest = Fixture.result(confidence: .high)
        #expect(BurstGroupPresentation.recommendationBadge(for: sharpest.candidates[0], in: sharpest) == "Sharpest")
        #expect(BurstCloseUpEvidencePresenter.badge(
            Fixture.evidence(Fixture.a, in: sharpest), confidence: .high, isOtherBurst: false,
        ).0 == "★ Recommended · Clearly sharpest")

        let other = Fixture.result(confidence: .high, candidates: [
            Fixture.candidate(Fixture.a, overall: 0.86, sharpness: 0.9, relative: 0.6),
            Fixture.candidate(Fixture.b, overall: 0.70, sharpness: 1.0, relative: 1.0)
        ])
        #expect(BurstGroupPresentation.recommendationBadge(for: other.candidates[0], in: other) == "Suggested")
        #expect(BurstCloseUpEvidencePresenter.badge(
            Fixture.evidence(Fixture.a, in: other), confidence: .high, isOtherBurst: false,
        ).0 == "★ Recommended · Clear lead")
        #expect(BurstGroupPresentation.confidenceTitle(.low) == "Low confidence")
    }

    @Test func `presenter keeps rows short and moves detail to help`() {
        let card = BurstCloseUpEvidencePresenter.frameEvidence(
            Fixture.evidence(Fixture.a), confidence: .medium, explanation: [], isOtherBurst: false,
            scoredWith: Fixture.signature, shownAsRAW: true,
        )
        #expect(card.badge == "★ Recommended · Medium confidence")
        #expect(card.lines.map(\.title) == ["Sharpness", "Burst-relative", "Ranking score", "AF point"])
        #expect(card.lines[0].displayText == "100% · AF area")
        #expect(card.lines[1].displayText == "100% · #1 of 3")
        #expect(card.lines[2].displayText == "86% · #1 · +9 pts")
        #expect(card.lines[3].displayText == "Recorded · scored around it")
        #expect(card.lines[0].help.contains("not on the Close-up region"))
        #expect(card.provenance == "Scored on embedded preview; shown as developed RAW")
    }

    @Test func `folded scoring shows sharpness and rank`() {
        let card = BurstCloseUpEvidencePresenter.frameEvidence(
            Fixture.evidence(Fixture.a), confidence: nil, explanation: [], isOtherBurst: false,
            scoredWith: Fixture.signature, shownAsRAW: false,
        )
        #expect(card.collapsedSummary == "100% · #1 of 3")
        let loading = Fixture.evidence(Fixture.a, progress: BurstAnalysisProgress(step: .scoringSharpness))
        #expect(BurstCloseUpEvidencePresenter.summary(loading) == nil)
    }

    @Test func `detected faces stay hidden until there is something to show`() {
        let a = URL(filePath: "/a.arw"), b = URL(filePath: "/b.arw")
        typealias Presence = BurstDetectedFacesPresence
        #expect(!Presence.showsSection(urls: [a], presence: [:]))
        #expect(!Presence.showsSection(urls: [a], presence: [a: .empty]))
        #expect(Presence.showsSection(urls: [a], presence: [a: .content]))
        #expect(Presence.showsSection(urls: [a, b], presence: [a: .empty]))
        #expect(!Presence.showsSection(urls: [a, b], presence: [a: .empty, b: .empty]))
        #expect(!Presence.showsSection(urls: [], presence: [:]))
    }
}
