import CoreGraphics
import Foundation
import PhotoAnalysisKit
import Vision

nonisolated enum EyeStateError: Error, Equatable {
    /// The preview isn't the one the face evidence was measured on.
    case previewMismatch(expected: CGSize, actual: CGSize)
}

/// Measures eye state for faces RawCull has already detected. Supply the same upright
/// preview that `FaceEvidenceAnalyzer` analyzed, so face IDs and bounds line up.
nonisolated struct EyeStateAnalyzer: Sendable {
    let thresholds: EyeStateThresholds

    init(thresholds: EyeStateThresholds = .initial) {
        self.thresholds = thresholds
    }

    static var landmarksRevision: Int {
        VNDetectFaceLandmarksRequest.defaultRevision
    }

    /// Landmarks for one face, in plain values so they can leave the Vision gate.
    struct Landmarks: Sendable {
        let faceID: Int
        /// Eye contours normalized to the face box; `nil` when Vision found no landmarks.
        let eyes: [[CGPoint]]?
        let yawRadians: Double?
    }

    /// With a model, each face is also judged on its eye-line crop, outside the Vision gate
    /// and one face at a time; the model's answer decides the face when it is open or closed.
    /// If the model fails, the result is aperture only, with `model` nil and `modelError` set;
    /// cancellation still ends the analysis.
    func analyze(_ uprightPreview: CGImage, faces: FaceEvidenceResult, model: EyeStateModel? = nil) async throws -> EyeStateResult {
        try Task.checkCancellation()
        let actual = CGSize(width: uprightPreview.width, height: uprightPreview.height)
        let expected = CGSize(width: faces.previewWidth, height: faces.previewHeight)
        guard actual == expected else { throw EyeStateError.previewMismatch(expected: expected, actual: actual) }
        let boxes = faces.faces.map { (id: $0.id, bounds: $0.normalizedBounds) }
        let landmarks: [Landmarks] = if boxes.isEmpty {
            []
        } else {
            try await VisionRequestGate.shared.run {
                try Self.detectLandmarks(in: uprightPreview, faces: boxes)
            }
        }
        try Task.checkCancellation()
        var states = faces.faces.map { face in
            let found = landmarks.first { $0.faceID == face.id }
            let size = CGSize(width: face.normalizedBounds.width * actual.width,
                              height: face.normalizedBounds.height * actual.height)
            return Self.faceState(id: face.id, eyes: found?.eyes, yawRadians: found?.yawRadians,
                                  faceSizePixels: size, thresholds: thresholds)
        }
        var judgedBy: String?
        var modelError: String?
        if let model {
            do {
                var judged = states
                for (index, face) in faces.faces.enumerated() {
                    judged[index].model = try await model.verdict(preview: uprightPreview, faceBounds: face.normalizedBounds)
                }
                states = judged
                judgedBy = model.identity
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                modelError = String(describing: error)
            }
        }
        return EyeStateResult(
            algorithmVersion: EyeStateResult.algorithmVersion,
            thresholds: thresholds,
            landmarksRevision: Self.landmarksRevision,
            faceDetectorRevision: faces.detectorRevision,
            previewWidth: faces.previewWidth,
            previewHeight: faces.previewHeight,
            faces: states,
            model: judgedBy,
            modelError: modelError,
        )
    }

    /// Classifies one face from its eye contours (normalized to the face box).
    /// Eyes are ordered by position in the image, not by Vision's left/right naming.
    static func faceState(id: Int, eyes: [[CGPoint]]?, yawRadians: Double?, faceSizePixels: CGSize,
                          thresholds: EyeStateThresholds) -> FaceEyeState {
        guard let eyes else {
            return FaceEyeState(id: id, left: .unknown(.noLandmarks), right: .unknown(.noLandmarks), yawRadians: yawRadians)
        }
        let measured = eyes.filter { !$0.isEmpty }
            .sorted { centerX($0) < centerX($1) }
            .map { contour -> EyeMeasurement in
                guard let geometry = EyeGeometry.measure(EyeGeometry.pixelPoints(contour, faceSizePixels: faceSizePixels)) else {
                    return .unknown(.eyeNotFound)
                }
                return thresholds.classify(aperture: geometry.aperture, widthPixels: geometry.widthPixels, yawRadians: yawRadians)
            }
        // A single eye belongs to the half of the face it is in.
        if measured.count == 1, let eye = eyes.first(where: { !$0.isEmpty }), centerX(eye) > 0.5 {
            return FaceEyeState(id: id, left: .unknown(.eyeNotFound), right: measured[0], yawRadians: yawRadians)
        }
        let left = measured.first ?? .unknown(.eyeNotFound)
        let right = measured.count >= 2 ? measured[1] : .unknown(.eyeNotFound)
        return FaceEyeState(id: id, left: left, right: right, yawRadians: yawRadians)
    }

    private static func centerX(_ points: [CGPoint]) -> CGFloat {
        points.map(\.x).reduce(0, +) / CGFloat(points.count)
    }

    /// Runs inside `VisionRequestGate.shared`. Each result is matched back to the input
    /// face it overlaps most, so face IDs survive any reordering by Vision.
    private static func detectLandmarks(in preview: CGImage, faces: [(id: Int, bounds: CGRect)]) throws -> [Landmarks] {
        let inputs = faces.map { face in
            (id: face.id, rect: EyeGeometry.visionRect(fromTopLeft: face.bounds))
        }
        let request = VNDetectFaceLandmarksRequest()
        request.inputFaceObservations = inputs.map {
            VNFaceObservation(requestRevision: VNDetectFaceRectanglesRequest.defaultRevision,
                              boundingBox: $0.rect, roll: nil, yaw: nil, pitch: nil)
        }
        try VNImageRequestHandler(cgImage: preview, orientation: .up).perform([request])
        let observations = request.results ?? []
        return inputs.map { input in
            let match = observations
                .map { (observation: $0, overlap: EyeGeometry.overlap($0.boundingBox, input.rect)) }
                .filter { $0.overlap >= 0.5 }
                .max { $0.overlap < $1.overlap }?.observation
            guard let match, let landmarks = match.landmarks else {
                return Landmarks(faceID: input.id, eyes: nil, yawRadians: match?.yaw?.doubleValue)
            }
            let eyes = [landmarks.leftEye, landmarks.rightEye].compactMap { region -> [CGPoint]? in
                guard let region, region.pointCount > 0 else { return nil }
                return region.normalizedPoints.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            }
            return Landmarks(faceID: input.id, eyes: eyes, yawRadians: match.yaw?.doubleValue)
        }
    }
}
