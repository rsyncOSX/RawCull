import Foundation
import PhotoEvidenceContracts
@testable import RawCull
import RawCullCore
import Testing

@Suite("Burst evidence comparability") @MainActor
struct BurstEvidenceComparabilityTests {
    typealias Fixture = BurstEvidenceFixture

    @Test func `frames from one burst keep every value`() {
        let compared = BurstEvidenceComparability.compare([Fixture.evidence(Fixture.a), Fixture.evidence(Fixture.b)])
        #expect(compared.allSatisfy { !$0.isWithheld })
        #expect(compared.map(\.rank) == [1, 2])
    }

    @Test func `frames from different bursts withhold scores on every card`() {
        let other = Fixture.result(groupID: 9)
        let compared = BurstEvidenceComparability.compare([Fixture.evidence(Fixture.a), Fixture.evidence(Fixture.b, in: other)])
        for frame in compared {
            #expect(frame.sharpness.availability == .withheld(reason: BurstEvidenceComparability.differentBursts))
            #expect(frame.burstRelativeSharpness.availability
                == .withheld(reason: BurstEvidenceComparability.differentBursts))
            #expect(frame.overall.availability == .withheld(reason: BurstEvidenceComparability.differentBursts))
            #expect(frame.rank == nil && frame.leadOverNext == nil)
            #expect(frame.afPoint.availability == .available)
        }
    }

    @Test func `frames scored under different signatures withhold scores`() {
        var size = Fixture.signature
        size.thumbnailMaxPixelSize = 512
        let compared = BurstEvidenceComparability.compare([
            Fixture.evidence(Fixture.a),
            Fixture.evidence(Fixture.b, stored: size, current: size),
        ])
        let reason = BurstEvidenceComparability.differentSettings(["size"])
        #expect(compared.allSatisfy { $0.sharpness.availability == .withheld(reason: reason) })
        #expect(compared.allSatisfy { $0.overall.availability == .withheld(reason: reason) })
    }

    @Test func `stale signature is reported as stale, not withheld`() {
        var current = Fixture.signature
        current.scoringSource = .rawDemosaic
        let compared = BurstEvidenceComparability.compare([
            Fixture.evidence(Fixture.a, current: current), Fixture.evidence(Fixture.b, current: current),
        ])
        #expect(compared.allSatisfy {
            $0.sharpness.availability == .stale(reason: "Scored with different settings (source)")
        })
    }

    @Test func `file changed after scoring withholds only that frame`() {
        let compared = BurstEvidenceComparability.compare(
            [Fixture.evidence(Fixture.a), Fixture.evidence(Fixture.b)], changedFileIDs: [Fixture.b],
        )
        #expect(!compared[0].isWithheld)
        #expect(compared[1].sharpness.availability == .withheld(reason: BurstEvidenceComparability.fileChanged))
        #expect(compared[1].afPoint.availability == .withheld(reason: BurstEvidenceComparability.fileChanged))
    }

    @Test func `missing score on one frame does not withhold the others`() {
        let compared = BurstEvidenceComparability.compare([Fixture.evidence(Fixture.a), Fixture.evidence(Fixture.b, hasScore: false)])
        #expect(!compared[0].isWithheld)
        #expect(compared[1].sharpness.availability == .missing(reason: "Not scored"))
    }

    @Test func `reference outside the burst withholds only the reference`() {
        let reference = UUID()
        let other = BurstAnalysisResult(
            groupID: 3, fileIDs: [reference],
            candidates: [Fixture.candidate(reference, overall: 0.9, sharpness: 1, relative: nil)],
            recommendedFileID: reference, secondBestFileID: nil, confidence: .low,
            reviewState: .none, isSafeForOneClickCulling: false, reasons: [], cautions: [],
        )
        let compared = BurstEvidenceComparability.compare(
            [Fixture.evidence(Fixture.a), Fixture.evidence(Fixture.b), Fixture.evidence(reference, in: other)],
            referenceFileID: reference,
        )
        #expect(!compared[0].isWithheld && !compared[1].isWithheld)
        #expect(compared[2].sharpness.availability
            == .withheld(reason: BurstEvidenceComparability.referenceOutsideBurst))
        #expect(compared[2].overall.availability
            == .withheld(reason: BurstEvidenceComparability.referenceOutsideBurst))
    }

    @Test func `reference inside the burst keeps its values`() {
        let compared = BurstEvidenceComparability.compare(
            [Fixture.evidence(Fixture.a), Fixture.evidence(Fixture.c)], referenceFileID: Fixture.c,
        )
        #expect(compared.allSatisfy { !$0.isWithheld })
    }

    @Test func `withheld card shows a short row label and the full reason once`() {
        let compared = BurstEvidenceComparability.compare(
            [Fixture.evidence(Fixture.a), Fixture.evidence(Fixture.b, in: Fixture.result(groupID: 9))],
        )
        let card = BurstCloseUpEvidencePresenter.frameEvidence(
            compared[1], confidence: .medium, explanation: [], isOtherBurst: true,
            scoredWith: Fixture.signature, shownAsRAW: false,
        )
        #expect(card.badge == "Other burst")
        #expect(card.lines[0].state == .withheld)
        #expect(card.lines[0].displayText == "Not comparable")
        #expect(card.explanation == [BurstEvidenceComparability.differentBursts + "."])
    }
}
