//
//  SubjectOutlineScoringTests.swift
//  RawCullTests
//

import CoreGraphics
import Foundation
import PhotoAnalysisKit
@testable import RawCull
import RawCullCore
import Testing

struct SubjectOutlineScoringTests {
    @Test(.tags(.smoke))
    func `only detail inside the outline counts`() async throws {
        let outline = try #require(makeOutline())
        let sharp = try #require(makeImage(subjectStripe: 2, backgroundStripe: nil))
        let soft = try #require(makeImage(subjectStripe: 24, backgroundStripe: nil))
        let softOnSharp = try #require(makeImage(subjectStripe: 24, backgroundStripe: 2))

        let sharpScore = try #require(await SubjectOutlineDetail.score(sharp, inside: outline))
        let softScore = try #require(await SubjectOutlineDetail.score(soft, inside: outline))
        let softOnSharpScore = try #require(await SubjectOutlineDetail.score(softOnSharp, inside: outline))
        #expect(softScore < sharpScore)
        #expect(abs(softOnSharpScore - softScore) < softScore * 0.01, "A sharp background must not change the score")
    }

    @Test(.tags(.smoke))
    func `an empty outline gives no score but the fallback always does`() async throws {
        let image = try #require(makeImage(subjectStripe: 2, backgroundStripe: 2))
        let empty = try #require(makeOutline(rect: .zero))
        #expect(await SubjectOutlineDetail.score(image, inside: empty) == nil)
        // Around the point, at the very edge, with no point, and with Sony's "no focus" centre.
        for point in [CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0, y: 1), nil, CGPoint(x: 0.4984, y: 0.502)] {
            #expect(await SubjectOutlineDetail.score(image, around: point) != nil)
        }
        #expect(SubjectOutlineDetail.isFocusPlaceholder(CGPoint(x: 0.4984, y: 0.502)))
        #expect(!SubjectOutlineDetail.isFocusPlaceholder(CGPoint(x: 0.48, y: 0.5)))
    }

    @Test(.tags(.smoke))
    @MainActor
    func `outline scores have their own signature and need an available model`() throws {
        let model = SharpnessScoringModel()
        let standard = model.scoringSignature
        #expect(standard.outlineVersion == nil)

        model.usesOutline = true
        #expect(model.scoringSignature == standard, "Without a model the standard score applies")
        model.outlineAccess = access(unavailable: true)
        #expect(model.outlineSeconds(photoCount: 10) == nil)
        #expect(model.scoringSignature == standard)
        model.outlineAccess = access(unavailable: false)
        #expect(model.scoresInsideOutline)
        #expect(model.outlineSeconds(photoCount: 10) == 25)
        #expect(model.scoringSignature != standard)

        let data = try JSONEncoder().encode(model.scoringSignature)
        #expect(try JSONDecoder().decode(SharpnessScoringSignature.self, from: data) == model.scoringSignature)
        // Scores saved before outline scoring existed stay valid.
        let old = try JSONEncoder().encode(standard)
        #expect(!String(decoding: old, as: UTF8.self).contains("outlineVersion"))
        #expect(try JSONDecoder().decode(SharpnessScoringSignature.self, from: old) == standard)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `scoring uses the outline for every file and keeps a score without one`() async throws {
        let image = try #require(makeImage(subjectStripe: 2, backgroundStripe: 2))
        let files = (0 ..< 3).map { _ in makeFile() }
        let model = makeModel(image: image, finder: FakeOutlineFinder { url in
            if url == files[1].url { throw CocoaError(.fileReadUnknown) }
            return url == files[2].url ? nil : makeOutline()
        })
        model.usesOutline = true
        await model.scoreFiles(files)
        #expect(model.scores.count == 3)
        #expect(model.currentScoresUseOutline)
        #expect(model.hasCurrentScores)
        #expect(model.outlineSecondsPerPhoto < 2.5, "the fake finder is faster than SAM 3")
        #expect(model.scoresSignature == model.scoringSignature)
        #expect(model.outlineNotice == nil)
        #expect(!model.isScoring)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `a failing model falls back to standard scores for the whole run`() async throws {
        let image = try #require(makeImage(subjectStripe: 2, backgroundStripe: 2))
        let files = (0 ..< 4).map { _ in makeFile() }
        let failing = makeModel(image: image, finder: FakeOutlineFinder { _ in throw CocoaError(.featureUnsupported) })
        failing.usesOutline = true
        await failing.scoreFiles(files)

        let standard = makeModel(image: image, finder: nil)
        await standard.scoreFiles(files)
        #expect(!standard.scores.isEmpty)
        #expect(failing.scores == standard.scores)
        #expect(failing.scoresSignature == standard.scoresSignature)
        #expect(failing.scoringSignature == standard.scoringSignature)
        #expect(failing.outlineNotice != nil)
        #expect(standard.outlineNotice == nil)

        // Turning the setting off and on tries the model again.
        failing.usesOutline = false
        failing.usesOutline = true
        #expect(failing.scoresInsideOutline)
        #expect(failing.outlineNotice == nil)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `possibly soft is below half of the burst's sharpest and only for outline scores`() {
        #expect(OutlineSharpnessLabel(burstRelative: 1) == .sharp)
        #expect(OutlineSharpnessLabel(burstRelative: 0.75) == .sharp)
        #expect(OutlineSharpnessLabel(burstRelative: 0.5) == .good)
        #expect(OutlineSharpnessLabel(burstRelative: 0.499) == .possiblySoft)

        let files = [makeFile(), makeFile()]
        let scores = [files[0].id: Float(1.2), files[1].id: Float(0.3)]
        let candidates = SharpnessScoringModel.rankBursts(
            groups: [BurstGroup(id: 1, fileIDs: files.map(\.id))],
            filesByID: Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) }),
            scores: scores, saliencyInfo: [:], boundaryEvidence: [],
        )[0].candidates
        let model = SharpnessScoringModel()
        model.outlineAccess = access(unavailable: false)
        model.restoreScores(scores, saliency: [:], signature: model.scoringSignature)
        #expect(candidates.allSatisfy { model.outlineBurstRelative(for: $0.fileID, in: candidates) == nil })
        model.usesOutline = true
        model.restoreScores(scores, saliency: [:], signature: model.scoringSignature)
        #expect(candidates.compactMap { model.outlineBurstRelative(for: $0.fileID, in: candidates) } == [1, 0.25])
        // New scores count at once, also when the ranking is older.
        model.restoreScores([files[0].id: 0.3, files[1].id: 1.2], saliency: [:], signature: model.scoringSignature)
        #expect(candidates.compactMap { model.outlineBurstRelative(for: $0.fileID, in: candidates) } == [0.25, 1])
    }
}

private struct FakeOutlineFinder: SubjectOutlineFinding {
    let result: @Sendable (URL) throws -> CGImage?

    func outline(in _: CGImage, fileID _: UUID, url: URL) async throws -> CGImage? {
        try result(url)
    }
}

@MainActor
private func access(unavailable: Bool) -> SubjectOutlineAccess {
    SubjectOutlineAccess(isUnavailable: { unavailable }, finder: { nil })
}

@MainActor
private func makeModel(image: CGImage, finder: FakeOutlineFinder?) -> SharpnessScoringModel {
    let adapter = RawCullPhotoAnalysisAdapter(inputLoaderOverride: { file, _, _ in
        PhotoAnalysisInput(image: image, iso: file.iso, normalizedAFPoint: file.normalizedAFPoint)
    })
    let model = SharpnessScoringModel(analysisAdapterOverride: adapter)
    if let finder {
        model.outlineAccess = SubjectOutlineAccess(isUnavailable: { false }, finder: { finder }, loadImage: { _ in image })
    }
    return model
}

private func makeFile() -> FileItem {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("outline-\(UUID().uuidString).arw")
    return FileItem(
        url: url, name: url.lastPathComponent, size: 1, dateModified: Date(), exifData: nil,
        afFocusNormalized: CGPoint(x: 0.4, y: 0.4),
    )
}

private nonisolated let imageSize = CGSize(width: 600, height: 450)
private nonisolated let subjectRect = CGRect(x: 200, y: 100, width: 200, height: 250)

private nonisolated func makeOutline(rect: CGRect = subjectRect) -> CGImage? {
    draw { context in
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
    }
}

/// Smooth gray stripes; a narrow stripe means fine detail. Nil leaves the background plain.
private nonisolated func makeImage(subjectStripe: Int, backgroundStripe: Int?) -> CGImage? {
    func fill(_ context: CGContext, _ rect: CGRect, period: Int) {
        for x in Int(rect.minX) ..< Int(rect.maxX) {
            context.setFillColor(gray: 0.5 + 0.4 * CGFloat(sin(Double(x) * .pi / Double(period * 2))), alpha: 1)
            context.fill(CGRect(x: CGFloat(x), y: rect.minY, width: 1, height: rect.height))
        }
    }
    return draw { context in
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(origin: .zero, size: imageSize))
        if let backgroundStripe {
            fill(context, CGRect(origin: .zero, size: imageSize), period: backgroundStripe)
        }
        fill(context, subjectRect, period: subjectStripe)
    }
}

private nonisolated func draw(_ body: (CGContext) -> Void) -> CGImage? {
    guard let context = CGContext(
        data: nil, width: Int(imageSize.width), height: Int(imageSize.height), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue,
    ) else { return nil }
    body(context)
    return context.makeImage()
}
