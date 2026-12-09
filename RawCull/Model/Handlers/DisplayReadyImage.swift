import AppKit
import CoreGraphics

/// Prepares a zoom image for display before SwiftUI sees it.
///
/// When SwiftUI shows a `CGImage`, Core Animation first copies it into a
/// decoded bitmap in the display's color space. An embedded JPG preview from
/// ImageIO is still compressed (it is decoded lazily), and a developed RAW
/// render is in sRGB, so that copy decodes or color-converts the whole image
/// while the main thread waits in the frame commit.
///
/// Drawing the image here, off the main actor, into a bitmap that already has
/// the display's color space and Core Animation's pixel layout moves that work
/// to a background thread.
///
/// The prepared image is for drawing only. Pixel readers (clipping overlay,
/// histogram, focus analysis) keep using the original sRGB image.
nonisolated enum DisplayReadyImage {
    @concurrent
    static func prepare(_ image: CGImage, colorSpace: CGColorSpace) async -> CGImage {
        let width = image.width
        let height = image.height
        // Keep 16-bit images at 16 bits; only their color space changes.
        let isDeep = image.bitsPerComponent > 8
        let bitsPerComponent = isDeep ? 16 : 8
        let bitmapInfo = isDeep
            ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder16Little.rawValue
            : CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard width > 0, height > 0, !Task.isCancelled,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent,
                  bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo,
              )
        else { return image }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Prepares `image` for the main screen's color space.
    static func prepareForMainScreen(_ image: CGImage) async -> CGImage {
        let colorSpace = await MainActor.run { NSScreen.main?.colorSpace?.cgColorSpace }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return await prepare(image, colorSpace: colorSpace)
    }
}
