import Foundation

/// Whether an eye, or the eyes of one face, look open in an upright preview.
nonisolated enum EyeState: String, Codable, Sendable, CaseIterable {
    case open
    case closed
    case unknown
}

/// Why an eye is `unknown`. `nil` for open and closed eyes.
nonisolated enum EyeStateReason: String, Codable, Sendable {
    /// Vision returned no landmarks for this face.
    case noLandmarks
    /// The eye contour is missing or has too few points to measure.
    case eyeNotFound
    /// The eye is narrower than `EyeStateThresholds.minimumEyeWidthPixels`.
    case eyeTooSmall
    /// The head is turned more than `EyeStateThresholds.maximumYawRadians`.
    case faceTurned
    /// The aperture lies between the closed and open thresholds.
    case ambiguousAperture
}

/// One eye of one face.
nonisolated struct EyeMeasurement: Codable, Equatable, Sendable {
    let state: EyeState
    /// Eyelid opening divided by eye width; independent of head roll and face size.
    let aperture: Double?
    /// Eye width along its long axis, in preview pixels.
    let widthPixels: Double?
    let reason: EyeStateReason?

    static func unknown(_ reason: EyeStateReason, aperture: Double? = nil, widthPixels: Double? = nil) -> EyeMeasurement {
        EyeMeasurement(state: .unknown, aperture: aperture, widthPixels: widthPixels, reason: reason)
    }
}

/// Eye state for one `FaceEvidence`, identified by the same face ID.
nonisolated struct FaceEyeState: Codable, Equatable, Sendable, Identifiable {
    /// `FaceEvidence.id` of the face this belongs to.
    let id: Int
    /// The eye on the image's left side, which is the subject's right eye.
    let left: EyeMeasurement
    /// The eye on the image's right side.
    let right: EyeMeasurement
    let yawRadians: Double?
    /// The model's verdict on the eye-line crop; nil when no model was available.
    var model: EyeModelVerdict? = nil

    /// The model's verdict when it answered open or closed, otherwise the aperture result.
    var state: EyeState {
        if let model, model.state != .unknown { return model.state }
        return apertureState
    }

    /// The state from the eye contours alone.
    var apertureState: EyeState {
        EyeStatePolicy.combine(left.state, right.state)
    }

    var decidedByModel: Bool {
        model.map { $0.state != .unknown } ?? false
    }
}

nonisolated enum EyeStatePolicy {
    /// Closed if either eye is closed (a wink or half blink is a reject), otherwise
    /// open if either eye is open (a turned face may show one eye), otherwise unknown.
    static func combine(_ first: EyeState, _ second: EyeState) -> EyeState {
        if first == .closed || second == .closed { return .closed }
        if first == .open || second == .open { return .open }
        return .unknown
    }

    /// One frame's state from its faces: closed when any face is closed (one blink
    /// spoils a group photo), open when every face is open, otherwise unknown.
    /// Nil for a frame without faces.
    static func frame(_ faces: [EyeState]) -> EyeState? {
        guard !faces.isEmpty else { return nil }
        if faces.contains(.closed) { return .closed }
        return faces.allSatisfy { $0 == .open } ? .open : .unknown
    }
}

/// Eye states for every face in one `FaceEvidenceResult`, in the same order.
nonisolated struct EyeStateResult: Codable, Equatable, Sendable {
    /// Bump when the measurement or the result format changes.
    /// Version 2 added the model verdict.
    static let algorithmVersion = 2

    let algorithmVersion: Int
    let thresholds: EyeStateThresholds
    let landmarksRevision: Int
    /// `FaceEvidenceResult.detectorRevision` of the faces these eyes belong to.
    let faceDetectorRevision: Int
    let previewWidth: Int
    let previewHeight: Int
    let faces: [FaceEyeState]
    /// `EyeStateModel.identity` of the model that judged the faces; nil for aperture only.
    var model: String? = nil
    /// Why the model couldn't judge these faces; the result is then aperture only and isn't cached.
    var modelError: String? = nil

    func face(_ id: Int) -> FaceEyeState? {
        faces.first { $0.id == id }
    }

    /// The state People Ranking uses for the whole frame (`EyeStatePolicy.frame`).
    var frameState: EyeState? {
        EyeStatePolicy.frame(faces.map(\.state))
    }
}
