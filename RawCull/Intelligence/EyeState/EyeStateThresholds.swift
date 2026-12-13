import Foundation

/// Versioned classification limits. Results and cache records carry the full value,
/// so changing any limit (and the version) makes earlier results incompatible.
nonisolated struct EyeStateThresholds: Codable, Equatable, Sendable {
    /// Version 2, from 150 labeled eyes in 62 ARW files (2026-12-13). Version 1 (0.15 / 0.22)
    /// left more open faces unknown and called three open faces closed. Recalibrate with
    /// RawCull-test/Scripts/EvaluateEyeState.py on labeled photos.
    static let initial = EyeStateThresholds(
        version: 2,
        closedBelow: 0.13,
        openAtOrAbove: 0.17,
        minimumEyeWidthPixels: 8,
        maximumYawRadians: 0.6,
    )

    let version: Int
    /// An aperture below this is closed.
    let closedBelow: Double
    /// An aperture at or above this is open. Between the two the eye is unknown.
    let openAtOrAbove: Double
    /// Narrower eyes are unknown: their contour is too coarse to measure an aperture.
    let minimumEyeWidthPixels: Double
    /// A head turned further than this is unknown: the far eye is foreshortened.
    let maximumYawRadians: Double

    var isValid: Bool {
        [closedBelow, openAtOrAbove, minimumEyeWidthPixels, maximumYawRadians].allSatisfy { $0.isFinite && $0 >= 0 }
            && closedBelow <= openAtOrAbove
    }

    func classify(aperture: Double?, widthPixels: Double?, yawRadians: Double?) -> EyeMeasurement {
        guard let widthPixels, widthPixels.isFinite, widthPixels > 0 else {
            return .unknown(.eyeNotFound)
        }
        if let yawRadians, yawRadians.isFinite, abs(yawRadians) > maximumYawRadians {
            return .unknown(.faceTurned, aperture: aperture, widthPixels: widthPixels)
        }
        guard widthPixels >= minimumEyeWidthPixels else {
            return .unknown(.eyeTooSmall, aperture: aperture, widthPixels: widthPixels)
        }
        guard let aperture, aperture.isFinite, aperture >= 0 else {
            return .unknown(.eyeNotFound, widthPixels: widthPixels)
        }
        if aperture < closedBelow {
            return EyeMeasurement(state: .closed, aperture: aperture, widthPixels: widthPixels, reason: nil)
        }
        if aperture >= openAtOrAbove {
            return EyeMeasurement(state: .open, aperture: aperture, widthPixels: widthPixels, reason: nil)
        }
        return .unknown(.ambiguousAperture, aperture: aperture, widthPixels: widthPixels)
    }
}
