import CoreGraphics
import Foundation
@testable import RawCull
import Testing

/// Regression tests for the comparison lost in RawCull-test's full run of 31 December 2026
/// (RawCull 3.5.6): for six unrelated photos Qwen wrote one claim per photo until its
/// answer was cut off, and the comparison had no retry.
@Suite("Combined Review comparison repair")
struct CombinedReviewComparisonRepairTests {
    /// Qwen's answer as recorded, cut off in the last evidence ID.
    static let recordedCutOffAnswer = #"""
    {
      "comparability": "unrelated",
      "decision": "abstain",
      "preferred": [],
      "reason": "Different scenes; retain individual reports.",
      "claims": [
        {
          "imageIDs": [
            "0215ECD2-F5AD-41BD-8661-5E431D03F10C"
          ],
          "claim": {
            "text": "blurred, out-of-focus photograph of a grassy hillside",
            "type": "composition",
            "evidence": [
              {
                "kind": "observation",
                "id": "0215ECD2-F5AD-41BD-8661-5E431D03F10C"
              }
            ],
            "uncertainty": "limits",
            "contradictions": []
          }
        },
        {
          "imageIDs": [
            "02FEF629-2725-4A5C-AB47-8AF8B7A6E35B"
          ],
          "claim": {
            "text": "wooden church with a steep roof and a tall spire",
            "type": "composition",
            "evidence": [
              {
                "kind": "observation",
                "id": "02FEF629-2725-4A5C-AB47-8AF8B7A6E35B"
              }
            ],
            "uncertainty": "limits",
            "contradictions": []
          }
        },
        {
          "imageIDs": [
            "86020551-310E-47DF-A605-10C1FB03AAAE"
          ],
          "claim": {
            "text": "herd of deer in a grassy field with a large male deer standing",
            "type": "composition",
            "evidence": [
              {
                "kind": "observation",
                "id": "86020551-310E-47DF-A605-10C1FB03AAAE"
              }
            ],
            "uncertainty": "limits",
            "contradictions": []
          }
        },
        {
          "imageIDs": [
            "DE900D02-BA54-4AC1-8FF1-B86F96CAA6A8"
          ],
          "claim": {
            "text": "single dark-colored duck swims in a shallow, rippling pond",
            "type": "composition",
            "evidence": [
              {
                "kind": "observation",
                "id": "DE900D02-BA54-4AC1-8FF1-B86F96CAA6A8"
              }
            ],
            "uncertainty": "limits",
            "contradictions": []
          }
        },
        {
          "imageIDs": [
            "E282AFC6-2502-406E-88D3-D9AE638091B6"
          ],
          "claim": {
            "text": "bird in flight over a grassy field with dense green foliage",
            "type": "composition",
            "evidence": [
              {
                "kind": "observation",
                "id": "E282AFC6-2502-406E-88D3-D9AE638
    """#
    static let unrelated = #"{"comparability":"unrelated","decision":"abstain","preferred":[],"reason":"Different scenes; retain individual reports.","claims":[]}"#

    @Test @MainActor func `a cut-off comparison is asked for again and completes`() async throws {
        let (feature, backend) = try await review(images: 6, comparisons: [Self.recordedCutOffAnswer, Self.unrelated])
        let run = try #require(feature.manifest)
        #expect(run.work.allSatisfy { $0.state == .completed })
        #expect(feature.selectionReport?.comparability == .unrelated)
        #expect(feature.selectionReport?.reason == "Different scenes; retain individual reports.")
        let comparison = try #require(run.work.first { $0.stage == .comparison })
        #expect(comparison.attempts == 2)
        #expect(comparison.diagnostic?.check == "json.completeObject")
        #expect(run.budget.attempts[.repair] == 1)
        let prompts = await backend.comparisonPrompts
        #expect(prompts.count == 2)
        #expect(prompts.last == prompts[0] + "\n" + CombinedReviewResponse.repairInstruction(for: .init(.json, "json.completeObject"), comparison: true))
        try run.validate()
    }

    @Test @MainActor func `a comparison cut off twice fails without losing the reports`() async throws {
        let (feature, backend) = try await review(images: 2, comparisons: [Self.recordedCutOffAnswer, Self.recordedCutOffAnswer])
        #expect(await backend.comparisonPrompts.count == 2)
        #expect(feature.manifest?.work.filter { $0.state != .completed }.map(\.stage) == [.comparison])
        #expect(feature.selectionReport?.decision == .abstain)
        #expect(feature.selectionReport?.preferred.isEmpty == true)
        #expect(feature.results.allSatisfy { $0.report != nil })
    }

    @Test @MainActor func `a valid comparison is asked for once, for up to eight photos`() async throws {
        for images in [2, 8] {
            let (feature, backend) = try await review(images: images, comparisons: [Self.unrelated])
            #expect(feature.manifest?.work.allSatisfy { $0.state == .completed } == true)
            #expect(feature.manifest?.budget.attempts[.repair, default: 0] == 0)
            let prompts = await backend.comparisonPrompts
            #expect(prompts.count == 1)
            #expect(prompts.first?.contains("claims=[] unless comparable") == true)
        }
    }

    @Test func `comparison feedback fits the room kept for it`() {
        for issue in [ReviewValidationIssue(.json, "json.completeObject"),
                      .init(.schema, "schema.requiredFieldOrType", field: "claims.0.claim.evidence.0.kind"),
                      .init(.unknownID, "comparison.knownReference", field: "claims.evidence")] {
            #expect(CombinedReviewResponse.canRepair(issue))
            let text = "\n" + CombinedReviewResponse.repairInstruction(for: issue, comparison: true)
            #expect(text.contains("claims must be [] unless"))
            #expect(text.utf8.count <= CombinedReviewFeature.comparisonFeedbackReserve)
        }
    }

    @MainActor private func review(images: Int, comparisons: [String]) async throws -> (CombinedReviewFeature, ComparisonBackend) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8, bytesPerRow: 512,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 128, height: 96))
        let png = try ReviewImageSource.pngData(for: #require(context.makeImage()))
        let files = try (0 ..< images).map { index in
            let url = root.appendingPathComponent("image-\(index).png")
            try png.write(to: url)
            return ReviewSelectedFile(id: UUID(), url: url, name: url.lastPathComponent)
        }
        let backend = ComparisonBackend(comparisons: comparisons)
        let feature = CombinedReviewFeature(store: ReviewArtifactStore(root: root.appendingPathComponent("store")),
                                            lease: CombinedReviewLease(), backendFactory: { backend })
        feature.preset = .full
        await feature.analyze(files)
        return (feature, backend)
    }
}

/// Answers each step with a valid response, and the comparison with the given ones in order.
/// The context and image tokens are those of the installed Qwen model.
private actor ComparisonBackend: CombinedReviewBackendServing {
    private var comparisons: [String]
    private(set) var comparisonPrompts: [String] = []

    init(comparisons: [String]) {
        self.comparisons = comparisons
    }

    func models() -> [String: ReviewModelSnapshot] {
        ["qwen": .init(identity: "fake", runtimeVersion: "test", preprocessing: "stretch", encoderWidth: 448, encoderHeight: 448, contextTokens: 4096, imageTokens: 196)]
    }

    func respond(instruction: String, image _: CGImage, tokens _: Int) throws -> String {
        if instruction.contains("Compare for goal:") {
            comparisonPrompts.append(instruction)
            guard !comparisons.isEmpty else { throw ReviewRunError.modelUnavailable }
            return comparisons.removeFirst()
        }
        if instruction.contains("concepts") {
            return #"{"observations":"Centered visible subject. Soft illumination.","uncertainty":"Overview lacks fine detail","concepts":[{"query":"bird","displayName":"Bird","reason":"Visible subject"}]}"#
        }
        if let line = instruction.split(separator: "\n").first(where: { $0.contains("Region ID:") }) {
            let region = line.components(separatedBy: "Region ID: ")[1].components(separatedBy: ". Purpose:")[0]
            return #"{"regionID":""# + region + #"","targetIdentified":true,"criteria":{"composition":"Centered subject","exposure":"Soft illumination","visibility":"Visible subject","detail":"Visible texture"},"uncertainty":"Limited resolution"}"#
        }
        return #"{"composition":null,"exposure":null,"visibility":null,"detail":null}"#
    }

    func segment(image _: CGImage, file _: ReviewFileSnapshot, concept _: String) throws -> [ObjectInstanceDeduplicator.Candidate] {
        throw ReviewRunError.modelUnavailable
    }

    func clip(image _: CGImage, criteria _: String, model _: ReviewModelSnapshot) throws -> CombinedReviewCLIPResult {
        throw ReviewRunError.modelUnavailable
    }
}
