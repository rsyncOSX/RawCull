import CoreGraphics
import Foundation
import PhotoAnalysisKit
@testable import RawCull
import Testing

/// Fixtures shared by the eye-state suites.
enum EyeFixture {
    /// An eye contour: an ellipse with the given width and height, rotated by `roll`.
    static func contour(width: Double, height: Double, center: CGPoint = .zero, roll: Double = 0, points: Int = 16) -> [CGPoint] {
        (0 ..< points).map { index in
            let angle = Double(index) / Double(points) * 2 * .pi
            let x = width / 2 * cos(angle), y = height / 2 * sin(angle)
            return CGPoint(x: center.x + CGFloat(x * cos(roll) - y * sin(roll)),
                           y: center.y + CGFloat(x * sin(roll) + y * cos(roll)))
        }
    }

    /// FaceEvidenceResult has no public initializer; decode it like RawCull's own tests do.
    static func faces(width: Int, height: Int, boxes: [CGRect], detectorRevision: Int = 3) throws -> FaceEvidenceResult {
        struct Face: Encodable { let id: Int; let normalizedBounds: CGRect; let localDetail: Double? }
        struct Result: Encodable {
            let algorithmVersion: Int, detectorRevision: Int, previewWidth: Int, previewHeight: Int, faces: [Face]
        }
        let value = Result(algorithmVersion: FaceEvidenceAnalyzer.algorithmVersion, detectorRevision: detectorRevision,
                           previewWidth: width, previewHeight: height,
                           faces: boxes.enumerated().map { Face(id: $0, normalizedBounds: $1, localDetail: 1) })
        return try JSONDecoder().decode(FaceEvidenceResult.self, from: JSONEncoder().encode(value))
    }

    static func image(width: Int, height: Int, gray: CGFloat = 0.5) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    static let open = EyeMeasurement(state: .open, aperture: 0.31, widthPixels: 24, reason: nil)
    static let closed = EyeMeasurement(state: .closed, aperture: 0.06, widthPixels: 24, reason: nil)
}

@Suite("Eye geometry")
struct EyeGeometryTests {
    @Test(arguments: [0.0, 0.5, -1.2])
    func `aperture is height over width and ignores head roll`(roll: Double) throws {
        let measured = try #require(EyeGeometry.measure(EyeFixture.contour(width: 40, height: 12, roll: roll)))
        #expect(abs(measured.widthPixels - 40) < 0.01)
        #expect(abs(measured.aperture - 0.3) < 0.01)
    }

    @Test func `a nearly flat contour measures as closed-like`() throws {
        let measured = try #require(EyeGeometry.measure(EyeFixture.contour(width: 30, height: 1.5)))
        #expect(measured.aperture < 0.06)
    }

    @Test func `degenerate contours are not measured`() {
        #expect(EyeGeometry.measure([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 2, y: 0)]) == nil)
        #expect(EyeGeometry.measure(Array(repeating: CGPoint(x: 3, y: 3), count: 6)) == nil)
        #expect(EyeGeometry.measure([CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 2, y: 1), CGPoint(x: 0, y: 1)]) == nil)
    }

    @Test func `face-relative points scale to pixels`() {
        let pixels = EyeGeometry.pixelPoints([CGPoint(x: 0.5, y: 0.25)], faceSizePixels: CGSize(width: 200, height: 100))
        #expect(pixels == [CGPoint(x: 100, y: 25)])
    }

    @Test func `top-left rectangles convert to Vision's bottom-left origin`() {
        let vision = EyeGeometry.visionRect(fromTopLeft: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        #expect(abs(vision.minX - 0.1) < 1e-9 && abs(vision.minY - 0.4) < 1e-9)
        #expect(abs(vision.width - 0.3) < 1e-9 && abs(vision.height - 0.4) < 1e-9)
        #expect(abs(EyeGeometry.overlap(vision, vision) - 1) < 1e-9)
        #expect(EyeGeometry.overlap(vision, CGRect(x: 0.8, y: 0.8, width: 0.1, height: 0.1)) == 0)
    }
}

@Suite("Eye state classification")
struct EyeStateClassificationTests {
    let thresholds = EyeStateThresholds.initial

    @Test func `initial thresholds are valid and ordered`() {
        #expect(thresholds.isValid)
        #expect(!EyeStateThresholds(version: 0, closedBelow: 0.3, openAtOrAbove: 0.2, minimumEyeWidthPixels: 8, maximumYawRadians: 0.6).isValid)
    }

    @Test func `apertures fall into closed, ambiguous and open bands`() {
        // Relative to the thresholds, so recalibrating doesn't mean editing this test.
        let (closedBelow, openAtOrAbove) = (thresholds.closedBelow, thresholds.openAtOrAbove)
        #expect(closedBelow < openAtOrAbove, "The unknown band must not be empty")
        #expect(thresholds.classify(aperture: 0, widthPixels: 20, yawRadians: 0).state == .closed)
        #expect(thresholds.classify(aperture: closedBelow - 0.001, widthPixels: 20, yawRadians: 0).state == .closed)
        let ambiguous = thresholds.classify(aperture: closedBelow, widthPixels: 20, yawRadians: 0)
        #expect(ambiguous.state == .unknown && ambiguous.reason == .ambiguousAperture)
        #expect(thresholds.classify(aperture: (closedBelow + openAtOrAbove) / 2, widthPixels: 20, yawRadians: 0).reason == .ambiguousAperture)
        #expect(thresholds.classify(aperture: openAtOrAbove, widthPixels: 20, yawRadians: 0).state == .open)
        #expect(thresholds.classify(aperture: 0.35, widthPixels: 20, yawRadians: nil).state == .open)
    }

    @Test func `small, turned and missing eyes are unknown with a reason`() {
        #expect(thresholds.classify(aperture: 0.3, widthPixels: 5, yawRadians: 0).reason == .eyeTooSmall)
        #expect(thresholds.classify(aperture: 0.05, widthPixels: 30, yawRadians: -0.8).reason == .faceTurned)
        #expect(thresholds.classify(aperture: nil, widthPixels: nil, yawRadians: 0).reason == .eyeNotFound)
        #expect(thresholds.classify(aperture: .nan, widthPixels: 30, yawRadians: 0).reason == .eyeNotFound)
        // Measurements are kept for calibration even when the state is unknown.
        #expect(thresholds.classify(aperture: 0.3, widthPixels: 5, yawRadians: 0).aperture == 0.3)
    }

    @Test(arguments: [
        (EyeState.open, EyeState.open, EyeState.open),
        (.open, .closed, .closed),
        (.closed, .unknown, .closed),
        (.open, .unknown, .open),
        (.unknown, .unknown, .unknown)
    ])
    func `a face is closed if either eye is, else open if either eye is`(first: EyeState, second: EyeState, expected: EyeState) {
        #expect(EyeStatePolicy.combine(first, second) == expected)
        #expect(EyeStatePolicy.combine(second, first) == expected)
    }

    @Test func `eyes are ordered by image position, not by input order`() {
        let face = CGSize(width: 200, height: 200)
        let openRight = EyeFixture.contour(width: 0.15, height: 0.05, center: CGPoint(x: 0.7, y: 0.6))
        let closedLeft = EyeFixture.contour(width: 0.15, height: 0.005, center: CGPoint(x: 0.3, y: 0.6))
        let state = EyeStateAnalyzer.faceState(id: 4, eyes: [openRight, closedLeft], yawRadians: 0.1,
                                               faceSizePixels: face, thresholds: thresholds)
        #expect(state.id == 4)
        #expect(state.left.state == .closed && state.right.state == .open)
        #expect(state.state == .closed)
    }

    @Test func `missing landmarks and a missing eye stay unknown`() {
        let none = EyeStateAnalyzer.faceState(id: 0, eyes: nil, yawRadians: nil, faceSizePixels: CGSize(width: 100, height: 100), thresholds: thresholds)
        #expect(none.state == .unknown && none.left.reason == .noLandmarks && none.right.reason == .noLandmarks)
        let oneEye = EyeStateAnalyzer.faceState(id: 0, eyes: [EyeFixture.contour(width: 0.2, height: 0.07)], yawRadians: 0,
                                                faceSizePixels: CGSize(width: 200, height: 200), thresholds: thresholds)
        #expect(oneEye.left.state == .open && oneEye.right.reason == .eyeNotFound && oneEye.state == .open)
        let rightEye = EyeStateAnalyzer.faceState(
            id: 0, eyes: [EyeFixture.contour(width: 0.2, height: 0.07, center: CGPoint(x: 0.7, y: 0.6))], yawRadians: 0,
            faceSizePixels: CGSize(width: 200, height: 200), thresholds: thresholds,
        )
        #expect(rightEye.left.reason == .eyeNotFound && rightEye.right.state == .open && rightEye.state == .open)
    }

    @Test func `results round-trip and expose the frame state`() throws {
        let result = EyeStateResult(algorithmVersion: 1, thresholds: thresholds, landmarksRevision: 3, faceDetectorRevision: 3,
                                    previewWidth: 10, previewHeight: 10,
                                    faces: [FaceEyeState(id: 0, left: EyeFixture.closed, right: EyeFixture.open, yawRadians: nil)])
        let decoded = try JSONDecoder().decode(EyeStateResult.self, from: JSONEncoder().encode(result))
        #expect(decoded == result)
        #expect(decoded.frameState == .closed)
        #expect(decoded.face(0)?.state == .closed && decoded.face(1) == nil)
        let two = EyeStateResult(algorithmVersion: 1, thresholds: thresholds, landmarksRevision: 3, faceDetectorRevision: 3,
                                 previewWidth: 10, previewHeight: 10, faces: result.faces + [FaceEyeState(id: 1, left: EyeFixture.open, right: EyeFixture.open, yawRadians: nil)])
        #expect(two.frameState == .closed)
        let open = EyeStateResult(algorithmVersion: 1, thresholds: thresholds, landmarksRevision: 3, faceDetectorRevision: 3,
                                  previewWidth: 10, previewHeight: 10, faces: [two.faces[1]])
        #expect(open.frameState == .open)
    }

    @Test func `any closed face closes the frame`() {
        #expect(EyeStatePolicy.frame([.open, .closed, .unknown]) == .closed)
        #expect(EyeStatePolicy.frame([.open, .open]) == .open)
        #expect(EyeStatePolicy.frame([.open, .unknown]) == .unknown)
        #expect(EyeStatePolicy.frame([]) == nil)
    }
}

@Suite("Eye state analyzer")
struct EyeStateAnalyzerTests {
    @Test func `keeps face IDs and records revisions from a real Vision pass`() async throws {
        let image = try EyeFixture.image(width: 400, height: 300)
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)])
        let result = try await EyeStateAnalyzer().analyze(image, faces: faces)
        #expect(result.faces.map(\.id) == [0])
        #expect(result.previewWidth == 400 && result.previewHeight == 300)
        #expect(result.faceDetectorRevision == 3)
        #expect(result.landmarksRevision == EyeStateAnalyzer.landmarksRevision)
        #expect(result.thresholds == .initial)
    }

    @Test func `no faces needs no Vision pass`() async throws {
        let image = try EyeFixture.image(width: 40, height: 30)
        let result = try await EyeStateAnalyzer().analyze(image, faces: EyeFixture.faces(width: 40, height: 30, boxes: []))
        #expect(result.faces.isEmpty)
    }

    @Test func `rejects a preview the faces weren't measured on`() async throws {
        let image = try EyeFixture.image(width: 40, height: 30)
        await #expect(throws: EyeStateError.self) {
            try await EyeStateAnalyzer().analyze(image, faces: EyeFixture.faces(width: 80, height: 60, boxes: []))
        }
    }
}
