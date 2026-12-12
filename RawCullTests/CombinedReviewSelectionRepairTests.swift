import Foundation
@testable import RawCull
import Testing

/// Regression tests for the Combined Review report-selection failure found on
/// _DSC7903.ARW (RawCull 3.5.3): Qwen echoed the allowed-ID list ("o2,o3") for every
/// category, the repair retry repeated the same answer, and the failed-stage report
/// carried no coverage limitations. The per-category fallback contract stays covered by
/// ReviewDiagnosticsTests. Prototyped and verified in RawCull-test (Docs/Fixes/CombinedReviewSelection.md).
@Suite("Combined Review report selection repair")
struct CombinedReviewSelectionRepairTests {
    /// Qwen's two identical answers for _DSC7903.ARW, recorded in the 6-ARW review run.
    static let recordedEchoAnswer = #"{"composition":"o2,o3","exposure":"o2,o3,o4","visibility":"o2,o3,o4","detail":"o2,o3"}"#

    static func claim(_ type: String, _ id: String) -> ReviewClaim {
        ReviewClaim(text: type + " text", type: type, evidence: [.init(kind: .observation, id: "stored-" + id)], uncertainty: "", contradictions: [])
    }

    @Test func `recorded echo answer is still rejected as a whole, so the retry must fix it`() {
        let candidates = ["composition": ["o2": Self.claim("composition", "o2"), "o3": Self.claim("composition", "o3")],
                          "exposure": ["o2": Self.claim("exposure", "o2")], "visibility": ["o2": Self.claim("visibility", "o2")],
                          "detail": ["o2": Self.claim("detail", "o2")]]
        // The selection contract is unchanged: a comma list is never an eligible row ID.
        #expect(throws: ReviewValidationIssue.self) {
            try CombinedReviewResponse.selectedReport(Self.recordedEchoAnswer, imageID: .init(rawValue: "image"), candidates: candidates,
                                                      limitations: [], regions: [], uninspected: [], incomplete: false,
                                                      preferredRows: ["composition": "o2", "exposure": "o2", "visibility": "o2", "detail": "o2"])
        }
    }

    @Test func `selection repair names the single-ID rule and the list mistake`() {
        let issue = ReviewValidationIssue(.unknownID, "selection.eligibleCriterionRow", field: "selection.composition")
        let repair = CombinedReviewResponse.repairInstruction(for: issue)
        #expect(repair.contains("exactly ONE"))
        #expect(repair.contains(#""o2,o3""#))
        #expect(repair.contains("Previous response failed validation: selection.eligibleCriterionRow"))
        // CombinedReviewExecution reserves 480 bytes for validation feedback.
        for field in ["composition", "exposure", "visibility", "detail"] {
            let text = CombinedReviewResponse.repairInstruction(for: .init(.unknownID, "selection.eligibleCriterionRow", field: "selection." + field))
            #expect(("\n" + text).utf8.count <= 480)
        }
    }

    @Test func `report rules tell the model not to copy the allowed list`() {
        #expect(CombinedReviewFeature.reportSelectionRules.contains("Never copy a whole list"))
        #expect(CombinedReviewFeature.reportSelectionRules.contains("Each value is ONE eligible row ID string or null to abstain."))
    }

    @Test func `coverage limitations name every missing criterion`() {
        let image = ReviewImageID(rawValue: "image")
        let none = CombinedReviewFeature.coverageLimitations(imageID: image, claims: [])
        #expect(none.map(\.id.rawValue) == ["composition", "exposure", "visibility", "detail"].map { "image:coverage:" + $0 })
        let some = CombinedReviewFeature.coverageLimitations(imageID: image, claims: [Self.claim("composition", "o2"), Self.claim("detail", "o3")])
        #expect(some.map(\.id.rawValue) == ["image:coverage:exposure", "image:coverage:visibility"])
        #expect(some.allSatisfy { $0.relatedEvidence.isEmpty && $0.reason.hasPrefix("No supported ") })
    }
}
