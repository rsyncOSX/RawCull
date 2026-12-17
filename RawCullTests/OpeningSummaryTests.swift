import Foundation
@testable import RawCull
import Testing

@MainActor
struct OpeningSummaryTests {
    private func rows(
        outline: Bool = false,
        sam3: RawCullAICapabilityStatus = .available(location: nil),
        source: SharpnessScoringSource = .embeddedPreview,
        quality: SharpnessScoringQuality = .fast,
        size: Int = 1024,
    ) -> [OpeningSummaryRow] {
        OpeningSummary.scoring(usesOutline: outline, sam3: sam3, source: source, quality: quality, pixelSize: size)
    }

    @Test
    func `default settings give one reassuring row`() {
        #expect(rows().map(\.title) == ["Fast"])
        #expect(rows().map(\.status) == ["Quickest"])
    }

    @Test
    func `every slower setting is listed, slowest first`() {
        let titles = rows(outline: true, source: .rawDemosaic, quality: .highPrecision, size: 2048).map(\.title)
        #expect(titles == ["Subject Outline", "RAW Demosaic", "High Precision", "2048 px Thumbnails"])
    }

    @Test
    func `the other settings claim no benefit while the outline gives the score`() {
        let unused = "Doesn’t change the outline score"
        #expect(rows(outline: true, quality: .highPrecision).last?.detail == unused)
        #expect(rows(quality: .highPrecision).last?.detail != unused)
        #expect(rows(outline: true, sam3: .missing(expectedLocations: []), quality: .highPrecision).last?.detail != unused)
    }

    @Test
    func `the outline shows a time only when SAM 3 can run`() {
        #expect(rows(outline: true).first?.status == "2–3 s per photo")
        let missing = rows(outline: true, sam3: .missing(expectedLocations: []))
        #expect(missing.first?.status == "Needs SAM 3")
        #expect(missing.first?.state == .problem)
    }

    @Test
    func `models show their own status`() {
        let capabilities = RawCullAICapabilities(
            segmentationModels: [.sam3: .available(location: nil)],
            clipModels: [.dataComp: .missing(expectedLocations: [])],
            semanticSearchByCLIPModel: [:],
            visionFeaturePrint: .available(location: nil),
            subjectMaskStorage: .available(location: nil),
            inProcessMaskGeneration: .available(location: nil),
        )
        let models = OpeningSummary.models(capabilities: capabilities, qwen: .invalid(location: nil, reason: "damaged"))
        #expect(models.map(\.title) == ["SAM 3", "DataComp CLIP", "Qwen3-VL"])
        #expect(models.map(\.state) == [.installed, .notInstalled, .problem])
        #expect(models.map(\.status) == ["Installed", "Not Installed", "Needs Attention"])
    }
}
