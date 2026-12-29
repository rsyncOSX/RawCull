import CoreGraphics
@testable import RawCull
import Testing

@Suite("Stage clearance layout")
struct StageClearanceLayoutTests {
    /// A view that fills up to `ideal` and shrinks down to `minimum`.
    private func place(width: CGFloat, clearance: CGFloat, ideal: CGFloat, minimum: CGFloat) -> (minX: CGFloat, maxX: CGFloat) {
        let fitted: (CGFloat) -> CGFloat = { max(minimum, min(ideal, $0)) }
        let result = StageClearanceLayout.placement(
            in: width, margin: 116, trailingClearance: clearance, fittedWidth: fitted,
        )
        return (result.minX, result.minX + fitted(result.offeredWidth))
    }

    @Test func `is centred without a panel`() {
        let frame = place(width: 1508, clearance: 0, ideal: 1060, minimum: 500)
        #expect(frame.minX == 224)
        #expect(frame.maxX == 1284)
    }

    @Test func `narrows from the trailing side and keeps its leading edge`() {
        let frame = place(width: 1508, clearance: 328, ideal: 1060, minimum: 500)
        #expect(frame.minX == 224)
        #expect(frame.maxX == 1180)
    }

    @Test func `does not move when the panel does not reach it`() {
        let frame = place(width: 1508, clearance: 328, ideal: 600, minimum: 600)
        #expect(frame.minX == 454)
        #expect(frame.maxX == 1054)
    }

    @Test func `moves only when it cannot get narrower`() {
        let frame = place(width: 1300, clearance: 328, ideal: 750, minimum: 750)
        #expect(frame.minX == 222)
        #expect(frame.maxX == 972)
    }

    @Test func `never passes the leading margin`() {
        let frame = place(width: 1000, clearance: 328, ideal: 750, minimum: 750)
        #expect(frame.minX == 116)
    }
}
