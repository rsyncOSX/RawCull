//
//  SubjectOutlineDetail.swift
//  RawCull
//

import Accelerate
import CoreGraphics
import Foundation
import RawParserKit

/// Finds the outline of the animal, and of its head, in a photo.
nonisolated protocol SubjectOutlineFinding: Sendable {
    /// A grayscale mask, white on the animal and the same size as `image`, or nil
    /// when there is no clear animal.
    func outline(in image: CGImage, fileID: UUID, url: URL) async throws -> CGImage?
    /// Every clear animal, the one `outline` returns first.
    func outlines(in image: CGImage, fileID: UUID, url: URL) async throws -> [CGImage]
    /// The same for the animal's head.
    func head(in image: CGImage, fileID: UUID, url: URL) async throws -> CGImage?
}

extension SubjectOutlineFinding {
    nonisolated func outlines(in image: CGImage, fileID: UUID, url: URL) async throws -> [CGImage] {
        try await outline(in: image, fileID: fileID, url: url).map { [$0] } ?? []
    }
}

/// Sharpness measured only inside the animal's outline, in the full-size preview.
///
/// The standard score measures a box around the focus point in a reduced preview. For a
/// small or distant animal that box is mostly background, and slight blur is lost in the
/// reduction. On the tested bursts this score put soft frames below sharp ones far more
/// often. Compare scores only within a burst. See `make soft-frames SOFT_ARGS=--outline`
/// in RawCull-test for how it was measured.
nonisolated enum SubjectOutlineDetail {
    /// Saved with the scores; raise it when a change alters the numbers.
    static let version = 1
    /// Longest side of the image the outline is found in.
    static let outlineImageSize = 2048

    /// Blur before measuring, in full-size pixels. It hides noise without hiding fine detail.
    private static let blurRadius: Float = 2
    /// Rows measured at a time, so a 60-megapixel frame doesn't need several full-size copies.
    private static let stripHeight = 512
    private static let percentile = 0.995
    private static let minimumPixelCount = 200
    /// Half the side of the box around the focus point, as in the standard score.
    private static let focusBoxRadius = 0.075
    private static let frameInset = 0.04

    /// The upright full-size embedded preview, or nil when the file has none.
    @concurrent
    static func fullSizePreview(for url: URL) async -> CGImage? {
        if let sony = OrientationNormalizedImageLoader.loadSonyEmbeddedPreview(from: url) {
            return sony
        }
        guard let format = RawFormatRegistry.format(for: url),
              let image = await format.extractEmbeddedPreview(from: url, fullSize: true)
        else { return nil }
        return OrientationNormalizedImageLoader.applyingSourceOrientation(to: image, from: url) ?? image
    }

    /// `image` reduced for outline finding. Nil only when no bitmap can be made.
    @concurrent
    static func outlineImage(from image: CGImage) async -> CGImage? {
        let scale = min(1, Double(outlineImageSize) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
              )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Detail inside the outline. Nil when the outline is too small to measure.
    @concurrent
    static func score(_ image: CGImage, inside outline: CGImage) async -> Float? {
        guard let mask = grayPixels(outline) else { return nil }
        return score(image, mask: mask, width: outline.width, height: outline.height)
    }

    /// The same measure without an outline: in a box around the focus point, or over most of
    /// the frame. It keeps such a frame comparable with the others in its burst.
    @concurrent
    static func score(_ image: CGImage, around focusPoint: CGPoint?) async -> Float? {
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: frameInset, dy: frameInset)
        let box: CGRect = if let focusPoint, !isFocusPlaceholder(focusPoint) {
            // Moved inside the frame instead of clipped, so a point at the edge is measured over the same area.
            CGRect(
                x: min(max(focusPoint.x - focusBoxRadius, frame.minX), frame.maxX - 2 * focusBoxRadius),
                y: min(max(focusPoint.y - focusBoxRadius, frame.minY), frame.maxY - 2 * focusBoxRadius),
                width: 2 * focusBoxRadius, height: 2 * focusBoxRadius,
            )
        } else {
            frame
        }
        let width = 512
        let height = max(1, image.height * width / max(image.width, 1))
        var mask = [UInt8](repeating: 0, count: width * height)
        for y in 0 ..< height {
            for x in 0 ..< width where box.contains(CGPoint(
                x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height),
            )) {
                mask[y * width + x] = 255
            }
        }
        return score(image, mask: mask, width: width, height: height)
    }

    /// Sony cameras report the middle of the frame when they have no focus lock.
    static func isFocusPlaceholder(_ point: CGPoint) -> Bool {
        abs(point.x - 0.5) < 0.003 && abs(point.y - 0.5) < 0.003
    }

    // MARK: - Measuring

    /// The measured pixels, at mask resolution.
    private struct Region {
        let inside: [Bool]
        let width: Int
        let height: Int

        /// Drops `edge` pixels along the border, so the background can't count through the blur.
        init(mask: [UInt8], width: Int, height: Int, edge: Int) {
            self.width = width
            self.height = height
            inside = (0 ..< width * height).map { index in
                guard mask[index] > 127 else { return false }
                let x = index % width, y = index / width
                for dy in [-edge, 0, edge] where (0 ..< height).contains(y + dy) {
                    for dx in [-edge, 0, edge] where (0 ..< width).contains(x + dx) {
                        if mask[(y + dy) * width + x + dx] < 128 {
                            return false
                        }
                    }
                }
                return true
            }
        }

        /// Smallest rectangle around the measured pixels.
        var bounds: CGRect? {
            var left = width, right = -1, top = height, bottom = -1
            for y in 0 ..< height {
                for x in 0 ..< width where inside[y * width + x] {
                    left = min(left, x); right = max(right, x)
                    top = min(top, y); bottom = max(bottom, y)
                }
            }
            guard right >= left, bottom >= top else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }
    }

    /// Strength of the finest detail, times the fourth root of the area: an animal that comes
    /// closer shows less detail per pixel, and this evens that out within a burst.
    private static func score(_ image: CGImage, mask: [UInt8], width: Int, height: Int) -> Float? {
        let reach = Double(margin(blurRadius: blurRadius)) * Double(width) / Double(image.width)
        return detail(
            in: image, mask: mask, width: width, height: height,
            blurRadius: blurRadius, edge: max(2, Int(reach.rounded(.up))),
        ).map { $0.strength * Float($0.pixelCount).squareRoot().squareRoot() }
    }

    /// How far the blur and the edge filter reach, in full-size pixels.
    private static func margin(blurRadius: Float) -> Int {
        Int((3 * blurRadius).rounded(.up)) + 2
    }

    /// Strength of the finest detail where `mask` is white, leaving out `edge` mask pixels along
    /// its border. Nil when too few pixels are left.
    static func detail(
        in image: CGImage, mask: [UInt8], width maskWidth: Int, height maskHeight: Int, blurRadius: Float, edge: Int,
    ) -> (strength: Float, pixelCount: Int)? {
        let scale = Double(image.width) / Double(maskWidth)
        let margin = margin(blurRadius: blurRadius)
        let region = Region(mask: mask, width: maskWidth, height: maskHeight, edge: edge)
        guard let bounds = region.bounds else { return nil }
        let area = CGRect(
            x: bounds.minX * scale, y: bounds.minY * scale, width: bounds.width * scale, height: bounds.height * scale,
        )
        .insetBy(dx: -Double(margin), dy: -Double(margin)).integral
        .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard area.width > 2, area.height > 2 else { return nil }

        // A histogram instead of every value: 4 bytes per pixel would be a lot for a close-up.
        var histogram = [Int](repeating: 0, count: 1 << 16)
        var count = 0
        let left = Int(area.minX), width = Int(area.width)
        for firstRow in stride(from: Int(area.minY), to: Int(area.maxY), by: stripHeight) {
            let lastRow = min(firstRow + stripHeight, Int(area.maxY))
            let stripTop = max(firstRow - margin, 0), stripBottom = min(lastRow + margin, image.height)
            let height = stripBottom - stripTop
            guard let strip = image.cropping(to: CGRect(x: left, y: stripTop, width: width, height: height)),
                  let pixels = grayPixels(strip)
            else { return nil }
            let smooth = blurred(pixels, width: width, height: height, radius: blurRadius)
            for row in max(firstRow, 1) ..< min(lastRow, image.height - 1) {
                let maskRow = min(Int(Double(row) / scale), region.height - 1) * region.width
                let offset = (row - stripTop) * width
                for x in 1 ..< width - 1
                    where region.inside[maskRow + min(Int(Double(left + x) / scale), region.width - 1)] {
                    let i = offset + x
                    let edge = abs(4 * smooth[i] - smooth[i - 1] - smooth[i + 1] - smooth[i - width] - smooth[i + width])
                    histogram[min(Int(edge * 65536), 65535)] += 1
                    count += 1
                }
            }
        }
        guard count >= minimumPixelCount else { return nil }
        var remaining = Int(Double(count) * percentile)
        let bin = histogram.firstIndex { remaining -= $0; return remaining < 0 } ?? histogram.count - 1
        return ((Float(bin) + 0.5) / 65536, count)
    }

    static func grayPixels(_ image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue,
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Gaussian blur of 0…255 pixels as 0…1 floats.
    private static func blurred(_ pixels: [UInt8], width: Int, height: Int, radius blurRadius: Float) -> [Float] {
        let radius = Int((3 * blurRadius).rounded(.up))
        var kernel = (-radius ... radius).map { exp(-Float($0 * $0) / (2 * blurRadius * blurRadius)) }
        kernel = vDSP.divide(kernel, vDSP.sum(kernel))
        var source = vDSP.divide(vDSP.integerToFloatingPoint(pixels, floatingPointType: Float.self), 255)
        var rows = source, result = source
        func buffer(_ bytes: UnsafeMutableRawBufferPointer) -> vImage_Buffer {
            vImage_Buffer(
                data: bytes.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                rowBytes: width * MemoryLayout<Float>.stride,
            )
        }
        let size = UInt32(kernel.count), flags = vImage_Flags(kvImageEdgeExtend)
        source.withUnsafeMutableBytes { sourceBytes in
            rows.withUnsafeMutableBytes { rowBytes in
                result.withUnsafeMutableBytes { resultBytes in
                    var input = buffer(sourceBytes), middle = buffer(rowBytes), output = buffer(resultBytes)
                    vImageConvolve_PlanarF(&input, &middle, nil, 0, 0, kernel, 1, size, 0, flags)
                    vImageConvolve_PlanarF(&middle, &output, nil, 0, 0, kernel, size, 1, 0, flags)
                }
            }
        }
        return result
    }
}
