//
//  SubjectOutlineMeasurement.swift
//  RawCull
//

import CoreGraphics
import Foundation

/// One photo's outline score, with where it was measured, and the sharpness of the head.
nonisolated struct SubjectOutlineMeasurement: Codable, Equatable, Sendable {
    enum Region: String, Codable, Sendable {
        case outline
        /// No usable outline: a box around the focus point.
        case focusPoint
        /// No usable outline and no focus point: most of the frame.
        case wholeFrame
    }

    let score: Float
    let region: Region
    /// The outline's bounding box in the upright photo, 0…1 from the top left. Nil when no
    /// outline was found. An outline too small to measure keeps its box.
    let outlineBox: CGRect?
    /// `SubjectHeadDetail`'s score. Nil without a clear head.
    var headScore: Float?
    /// The model looked and found neither an animal nor a head.
    var subjectIsMissing = false
    /// Where the focus point landed, compared with every animal and the head. Nil when
    /// there is nothing to compare it with.
    var landing: FocusLanding?
    /// The same compared with the head alone. Nil without a clear head.
    var headLanding: FocusLanding?

    /// Measures inside `outline`, or where the standard fallback measures. Nil when neither works.
    /// `modelAnswered` is false when the model failed, so nothing is known about the subject.
    @concurrent
    static func measure(
        _ image: CGImage, outline: CGImage?, otherOutlines: [CGImage] = [], head: CGImage?,
        focusPoint: CGPoint?, modelAnswered: Bool,
    ) async -> SubjectOutlineMeasurement? {
        guard var measurement = await measure(image, outline: outline, focusPoint: focusPoint) else { return nil }
        if let head {
            measurement.headScore = await SubjectHeadDetail.score(image, inside: head)
            measurement.headLanding = FocusLanding(focusPoint: focusPoint, masks: [head])
        }
        let subject = [outline].compactMap(\.self) + otherOutlines + [head].compactMap(\.self)
        measurement.landing = FocusLanding(focusPoint: focusPoint, masks: subject)
        measurement.subjectIsMissing = modelAnswered && outline == nil && head == nil
        return measurement
    }

    @concurrent
    private static func measure(_ image: CGImage, outline: CGImage?, focusPoint: CGPoint?) async -> SubjectOutlineMeasurement? {
        let box = outline.flatMap(boundingBox)
        if let outline, let score = await SubjectOutlineDetail.score(image, inside: outline) {
            return SubjectOutlineMeasurement(score: score, region: .outline, outlineBox: box)
        }
        guard let score = await SubjectOutlineDetail.score(image, around: focusPoint) else { return nil }
        let usesFocusPoint = focusPoint.map { !SubjectOutlineDetail.isFocusPlaceholder($0) } ?? false
        return SubjectOutlineMeasurement(score: score, region: usesFocusPoint ? .focusPoint : .wholeFrame, outlineBox: box)
    }

    /// Smallest box around the white pixels of `mask`, 0…1 from the top left.
    static func boundingBox(of mask: CGImage) -> CGRect? {
        let width = mask.width, height = mask.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue,
            ) else { return false }
            context.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var left = width, right = -1, top = height, bottom = -1
        for y in 0 ..< height {
            let row = pixels[y * width ..< (y + 1) * width]
            guard let first = row.firstIndex(where: { $0 > 127 }), let last = row.lastIndex(where: { $0 > 127 }) else { continue }
            left = min(left, first - y * width)
            right = max(right, last - y * width)
            top = min(top, y)
            bottom = y
        }
        guard right >= left, bottom >= top else { return nil }
        return CGRect(
            x: Double(left) / Double(width), y: Double(top) / Double(height),
            width: Double(right - left + 1) / Double(width), height: Double(bottom - top + 1) / Double(height),
        )
    }
}
