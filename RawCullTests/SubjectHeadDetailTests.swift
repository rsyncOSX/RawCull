import CoreGraphics
import Foundation
@testable import RawCull
import Testing

struct SubjectHeadDetailTests {
    private let head = CGRect(x: 200, y: 150, width: 160, height: 120)

    @Test func `fine detail in the head is sharp and smooth detail is soft`() async throws {
        let mask = try #require(draw { $0.setFillColor(gray: 1, alpha: 1); $0.fill(head) })
        // Wider than the head, so the pattern's own border isn't measured.
        let pattern = head.insetBy(dx: -20, dy: -20)
        let fine = try #require(stripes(2, in: pattern))
        let smooth = try #require(stripes(24, in: pattern))
        let sharp = try #require(await SubjectHeadDetail.score(fine, inside: mask))
        let soft = try #require(await SubjectHeadDetail.score(smooth, inside: mask))
        #expect(sharp > SubjectHeadDetail.possiblySoftLimit)
        #expect(soft < SubjectHeadDetail.possiblySoftLimit)
    }

    @Test func `detail outside the head does not count`() async throws {
        let mask = try #require(draw { $0.setFillColor(gray: 1, alpha: 1); $0.fill(head) })
        let elsewhere = try #require(stripes(2, in: CGRect(x: 0, y: 0, width: 150, height: 450)))
        let score = try #require(await SubjectHeadDetail.score(elsewhere, inside: mask))
        #expect(score < 0.001)
    }

    @Test func `no head or a tiny one gives no score`() async throws {
        let image = try #require(stripes(2, in: head))
        for rect in [CGRect.zero, CGRect(x: 300, y: 200, width: 5, height: 5)] {
            let mask = try #require(draw { $0.setFillColor(gray: 1, alpha: 1); $0.fill(rect) })
            #expect(await SubjectHeadDetail.score(image, inside: mask) == nil)
        }
    }

    /// Smooth gray stripes on a plain background; a narrow stripe means fine detail.
    private func stripes(_ stripe: Int, in rect: CGRect) -> CGImage? {
        draw { context in
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 450))
            for x in Int(rect.minX) ..< Int(rect.maxX) {
                context.setFillColor(gray: 0.5 + 0.4 * CGFloat(sin(Double(x) * .pi / Double(stripe * 2))), alpha: 1)
                context.fill(CGRect(x: CGFloat(x), y: rect.minY, width: 1, height: rect.height))
            }
        }
    }

    private func draw(_ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: 600, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue,
        ) else { return nil }
        body(context)
        return context.makeImage()
    }
}
