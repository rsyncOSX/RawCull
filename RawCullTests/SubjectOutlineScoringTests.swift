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
    func `scores saved with the earlier outline setting are stale`() throws {
        let standard = SharpnessScoringModel().scoringSignature
        #expect(standard.outlineVersion == nil)
        let earlier = try JSONEncoder().encode(standard.measuredInsideOutline)
        #expect(try JSONDecoder().decode(SharpnessScoringSignature.self, from: earlier) != standard)
        // Standard scores saved by earlier builds stay valid.
        let old = try JSONEncoder().encode(standard)
        #expect(!String(decoding: old, as: UTF8.self).contains("outlineVersion"))
        #expect(try JSONDecoder().decode(SharpnessScoringSignature.self, from: old) == standard)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `without a head, possibly soft is below half of the burst's sharpest`() {
        func label(_ share: Float) -> OutlineSharpnessLabel {
            OutlineSharpnessLabel(burstRelative: share, headScore: nil, subjectIsMissing: false)
        }
        #expect(label(1) == .sharp)
        #expect(label(0.75) == .sharp)
        #expect(label(0.5) == .good)
        #expect(label(0.499) == .possiblySoft)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `a clear head decides before the burst does`() {
        let limit = SubjectHeadDetail.possiblySoftLimit
        #expect(OutlineSharpnessLabel(burstRelative: 1, headScore: limit - 0.001, subjectIsMissing: false) == .possiblySoft)
        #expect(OutlineSharpnessLabel(burstRelative: 0.3, headScore: limit, subjectIsMissing: false) == .good)
        #expect(OutlineSharpnessLabel(burstRelative: 0.9, headScore: limit, subjectIsMissing: false) == .sharp)
        #expect(OutlineSharpnessLabel(burstRelative: 1, headScore: nil, subjectIsMissing: true) == .noSubject)
    }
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
