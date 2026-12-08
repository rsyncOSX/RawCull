import Foundation
@testable import RawCull
import RawCullCore
import Testing

@Suite("Burst recommendation explanation") @MainActor
struct BurstRecommendationExplanationTests {
    typealias Fixture = BurstEvidenceFixture

    private func explain(
        _ id: UUID, in result: BurstAnalysisResult = Fixture.result(), hasAFPoint: Bool = true,
    ) -> [String] {
        BurstRecommendationExplanation.make(
            for: Fixture.evidence(id, in: result, hasAFPoint: hasAFPoint), in: result, names: Fixture.names,
        )
    }

    @Test func `medium confidence states the lead, one caution and the limit`() {
        #expect(explain(Fixture.a) == [
            "Sharpest frame; Best Frame score 9 points ahead of DSC07119.ARW.",
            "Review recommended: top two are close.",
            "Sharpness is measured around the AF point, not on this Close-up region.",
        ])
    }

    @Test func `high confidence without cautions has no caution line`() {
        let lines = explain(Fixture.a, in: Fixture.result(confidence: .high, cautions: []))
        #expect(lines.count == 2)
        #expect(lines.first == "Sharpest frame; Best Frame score 9 points ahead of DSC07119.ARW.")
    }

    @Test func `low confidence shows only the first caution`() {
        let result = Fixture.result(confidence: .low, cautions: ["Exposure or metadata changed", "Top two are close"])
        #expect(explain(Fixture.a, in: result)[1] == "Low confidence: exposure or metadata changed.")
    }

    @Test func `close top two say less than a point`() {
        let result = Fixture.result(candidates: [
            Fixture.candidate(Fixture.a, overall: 0.861, sharpness: 1.0, relative: 1.0),
            Fixture.candidate(Fixture.b, overall: 0.859, sharpness: 0.99, relative: 0.9),
        ])
        #expect(explain(Fixture.a, in: result).first == "Sharpest frame; Best Frame score less than 1 point ahead of DSC07119.ARW.")
    }

    @Test func `leader that is not the sharpest names the sharper frame`() {
        let result = Fixture.result(candidates: [
            Fixture.candidate(Fixture.a, overall: 0.80, sharpness: 0.9, relative: 0.6),
            Fixture.candidate(Fixture.b, overall: 0.75, sharpness: 1.0, relative: 1.0),
        ])
        #expect(explain(Fixture.a, in: result).first
            == "Best Frame score 5 points ahead of DSC07119.ARW; DSC07119.ARW measures sharper.")
        #expect(explain(Fixture.b, in: result).first
            == "Best Frame score 5 points behind DSC07124.ARW, though it measures sharper.")
    }

    @Test func `second best gets a one-line contrast and the limit`() {
        #expect(explain(Fixture.b) == [
            "Best Frame score 9 points behind DSC07124.ARW.",
            "Sharpness is measured around the AF point, not on this Close-up region.",
        ])
    }

    @Test func `other frames get no explanation`() {
        #expect(explain(Fixture.c).isEmpty)
    }

    @Test func `manual override says your pick and names the ranking's pick`() {
        let result = Fixture.result(reviewState: .manualWinnerOverride, recommended: Fixture.b, secondBest: Fixture.a)
        #expect(explain(Fixture.b, in: result).first == "Your pick. The ranking put DSC07124.ARW first, 9 points higher.")
        #expect(explain(Fixture.a, in: result).first == "Ranked first by Best Frame score; you picked DSC07119.ARW.")
        #expect(explain(Fixture.c, in: result).isEmpty)
    }

    @Test func `no AF point changes the limit wording`() {
        #expect(explain(Fixture.a, hasAFPoint: false).last
            == "Sharpness is measured on the main subject area, not on this Close-up region.")
    }

    @Test func `no wording claims eyes, best photo or AF-point sharpness`() {
        let withAF = [Fixture.a, Fixture.b, Fixture.c].flatMap { explain($0) }
        let all = withAF + [Fixture.a, Fixture.b].flatMap { explain($0, hasAFPoint: false) }
        for line in all {
            let lower = line.lowercased()
            #expect(!lower.contains("eye"))
            #expect(!lower.contains("best photo"))
            #expect(!lower.contains("sharp at the af point"))
        }
    }
}
