import CoreGraphics
import Foundation
import PhotoAnalysisKit

typealias FocusDetectorConfig = PhotoAnalysisKit.SharpnessConfiguration
typealias FocusFailureKind = PhotoAnalysisKit.FocusFailureKind
typealias FocusMaskRegionSource = PhotoAnalysisKit.FocusMaskRegionSource
typealias FocusPatchRanking = PhotoAnalysisKit.FocusPatchRanking
typealias FocusEvidence = PhotoAnalysisKit.FocusEvidence
typealias FocusCalibrationResult = PhotoAnalysisKit.FocusCalibrationResult

/// Focus masks use every pixel already present in the decoded preview.
/// This centralizes the policy so a future memory cap cannot diverge by view or orientation.
nonisolated enum FocusMaskAnalysisResolutionPolicy {
    /// Calibration uses a stable preview size, independent of scalar scoring
    /// quality. The displayed mask still analyzes every decoded preview pixel.
    nonisolated static let calibrationMaximumPixelSize = 1616
    /// Masks render the embedded preview, so the visual threshold is measured there.
    nonisolated static let calibrationSource: SharpnessScoringSource = .embeddedPreview

    /// Edge energy depends on decode size, so a calibrated threshold only fits images
    /// near the size it was measured at. Analysis previews that load larger or smaller
    /// renders call this to measure their mask at the calibrated scale. Returns the
    /// image unchanged when it is already within 5% of the calibration size.
    nonisolated static func calibrationScaled(_ image: CGImage) -> CGImage {
        let longSide = max(image.width, image.height)
        let target = calibrationMaximumPixelSize
        guard longSide > 0, abs(longSide - target) * 20 > target else { return image }
        let scale = Double(target) / Double(longSide)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
              )
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    nonisolated static func prepare(_ image: CGImage) -> CGImage {
        image
    }
}

/// RawCull presentation metadata layered over PhotoAnalysisKit's neutral result.
nonisolated struct SharpnessBreakdown: Equatable, Sendable {
    let finalScore: Float
    let globalScore: Float?
    let subjectScore: Float?
    let afPointScore: Float?
    let blurGateSigma: Float
    let subjectLabel: String?
    let subjectConfidence: Float?
    let focusFailureKind: FocusFailureKind
    var focusMaskRegionSource: FocusMaskRegionSource?
    var focusMaskVisualThreshold: Float?
    var focusEvidence: FocusEvidence?
    /// Gain-invariant focus ratio (0…1) — RawCull's ranking key. See
    /// `SharpnessScoringModel.scores`.
    var focusRatio: Float?
    /// Noise σ measured in the image when measured noise compensation is on.
    var measuredNoiseSigma: Float?
    var scoringSource: SharpnessScoringSource = .embeddedPreview

    init(
        finalScore: Float,
        globalScore: Float?,
        subjectScore: Float?,
        afPointScore: Float?,
        blurGateSigma: Float,
        subjectLabel: String?,
        subjectConfidence: Float?,
        focusFailureKind: FocusFailureKind,
        focusMaskRegionSource: FocusMaskRegionSource? = nil,
        focusMaskVisualThreshold: Float? = nil,
        focusEvidence: FocusEvidence? = nil,
        focusRatio: Float? = nil,
        measuredNoiseSigma: Float? = nil,
        scoringSource: SharpnessScoringSource = .embeddedPreview,
    ) {
        self.finalScore = finalScore
        self.globalScore = globalScore
        self.subjectScore = subjectScore
        self.afPointScore = afPointScore
        self.blurGateSigma = blurGateSigma
        self.subjectLabel = subjectLabel
        self.subjectConfidence = subjectConfidence
        self.focusFailureKind = focusFailureKind
        self.focusMaskRegionSource = focusMaskRegionSource
        self.focusMaskVisualThreshold = focusMaskVisualThreshold
        self.focusEvidence = focusEvidence
        self.focusRatio = focusRatio
        self.measuredNoiseSigma = measuredNoiseSigma
        self.scoringSource = scoringSource
    }

    init(
        package breakdown: PhotoAnalysisKit.SharpnessBreakdown,
        scoringSource: SharpnessScoringSource,
    ) {
        self.init(
            finalScore: breakdown.finalScore,
            globalScore: breakdown.globalScore,
            subjectScore: breakdown.subjectScore,
            afPointScore: breakdown.afPointScore,
            blurGateSigma: breakdown.blurGateSigma,
            subjectLabel: breakdown.subjectLabel,
            subjectConfidence: breakdown.subjectConfidence,
            focusFailureKind: breakdown.focusFailureKind,
            focusMaskRegionSource: breakdown.focusMaskRegionSource,
            focusMaskVisualThreshold: breakdown.focusMaskVisualThreshold,
            focusEvidence: breakdown.focusEvidence,
            focusRatio: breakdown.focusRatio,
            measuredNoiseSigma: breakdown.measuredNoiseSigma,
            scoringSource: scoringSource,
        )
    }
}

extension PhotoAnalysisKit.FocusFailureKind {
    nonisolated var title: String {
        switch self {
        case .none: "None"
        case .motionBlur: "Motion blur"
        case .missedFocus: "Missed focus"
        }
    }
}

extension PhotoAnalysisKit.FocusMaskRegionSource {
    nonisolated var title: String {
        switch self {
        case .none: "None"
        case .saliency: "Saliency"
        case .afPoint: "AF point"
        case .saliencyAndAF: "AF + saliency"
        }
    }
}

extension PhotoAnalysisKit.FocusEvidenceRegion {
    nonisolated var title: String {
        switch self {
        case .none: "None"
        case .afCenter: "AF center"
        case .afNeighborhood: "AF neighborhood"
        case .afPoint: "AF point"
        case .saliency: "Saliency"
        case .global: "Global"
        case .mixed: "Mixed"
        }
    }
}

extension PhotoAnalysisKit.FocusEvidenceOverlayStyle {
    nonisolated var title: String {
        switch self {
        case .subjectEdges: "Subject edges"
        case .globalEdges: "Muted global edges"
        }
    }
}

extension PhotoAnalysisKit.FocusEvidenceConfidence {
    nonisolated var title: String {
        rawValue.capitalized
    }
}
