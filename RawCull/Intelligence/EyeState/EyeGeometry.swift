import CoreGraphics
import Foundation

nonisolated enum EyeGeometry {
    nonisolated struct Measurement: Equatable, Sendable {
        /// Eye width along its long axis, in pixels.
        let widthPixels: Double
        /// Extent perpendicular to the long axis divided by the width.
        let aperture: Double
    }

    /// Measures an eye contour given in pixels. The two most distant points define the
    /// long axis, so the result doesn't depend on head roll. Ported from
    /// RawCull-test/Scripts/PeopleAssessmentPilot.swift. Returns nil for fewer than 4 points or a
    /// degenerate contour.
    static func measure(_ points: [CGPoint]) -> Measurement? {
        guard points.count >= 4, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var axis = CGPoint.zero
        var width: CGFloat = 0
        for first in points {
            for second in points {
                let delta = CGPoint(x: second.x - first.x, y: second.y - first.y)
                let distance = hypot(delta.x, delta.y)
                if distance > width {
                    axis = delta
                    width = distance
                }
            }
        }
        guard width.isFinite, width > 0 else { return nil }
        let projections = points.map { ($0.y * axis.x - $0.x * axis.y) / width }
        guard let low = projections.min(), let high = projections.max() else { return nil }
        return Measurement(widthPixels: Double(width), aperture: Double((high - low) / width))
    }

    /// Converts landmark points, normalized to the face box, into preview pixels.
    /// Only distances matter, so the vertical origin of the face box is irrelevant.
    static func pixelPoints(_ normalized: [CGPoint], faceSizePixels: CGSize) -> [CGPoint] {
        normalized.map { CGPoint(x: $0.x * faceSizePixels.width, y: $0.y * faceSizePixels.height) }
    }

    /// Converts a normalized rectangle with a top-left origin (`FaceEvidence.normalizedBounds`)
    /// into Vision's normalized rectangle with a bottom-left origin.
    static func visionRect(fromTopLeft rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Intersection over union of two rectangles; 0 when they don't overlap.
    static func overlap(_ first: CGRect, _ second: CGRect) -> Double {
        let shared = first.intersection(second)
        guard !shared.isNull, !shared.isEmpty else { return 0 }
        let sharedArea = shared.width * shared.height
        let total = first.width * first.height + second.width * second.height - sharedArea
        return total > 0 ? Double(sharedArea / total) : 0
    }
}
