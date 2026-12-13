import CoreGraphics
import Foundation
@testable import RawCull
import Synchronization
import Testing

/// A stand-in for Qwen: records each crop it is shown and answers from a script.
private final class FakeModel: Sendable {
    private let state: Mutex<(answers: [String], crops: [CGSize], instructions: [String])>

    init(answers: [String]) {
        state = Mutex((answers: answers, crops: [], instructions: []))
    }

    var crops: [CGSize] { state.withLock { $0.crops } }
    var instructions: [String] { state.withLock { $0.instructions } }

    func model(name: String = "fake") -> EyeStateModel {
        EyeStateModel(name: name) { instruction, image in
            self.state.withLock { state in
                state.crops.append(CGSize(width: image.width, height: image.height))
                state.instructions.append(instruction)
                return state.answers.isEmpty ? "open" : state.answers.removeFirst()
            }
        }
    }
}

private struct ModelFailure: Error {}

/// The model the loader sees, swappable during a test.
private final class ModelBox: Sendable {
    private let state = Mutex<EyeStateModel?>(nil)
    var value: EyeStateModel? { state.withLock { $0 } }
    func set(_ value: EyeStateModel?) { state.withLock { $0 = value } }
}

@Suite("Eye state model")
struct EyeStateModelTests {
    @Test func `answers are read as open, closed or unknown`() {
        #expect(EyeStateModel.parse("open") == .open)
        #expect(EyeStateModel.parse("Closed.") == .closed)
        #expect(EyeStateModel.parse(" OPEN\n") == .open)
        #expect(EyeStateModel.parse("open, closed") == .unknown)
        #expect(EyeStateModel.parse("I can't tell") == .unknown)
        #expect(EyeStateModel.parse("") == .unknown)
    }

    @Test func `the eye-line crop is a face-wide square on the eye line`() throws {
        // Face box 200 x 150 at (400, 100) in a 1000 x 500 image; eye line at y = 160.
        let rect = try #require(EyeStateModel.eyeLineRect(imageWidth: 1000, imageHeight: 500,
                                                          faceBounds: CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.3)))
        #expect(rect == CGRect(x: 395, y: 55, width: 210, height: 210))
        // Clipped at the image edge: (-5, -45, 210, 210) keeps its in-image part.
        let edge = try #require(EyeStateModel.eyeLineRect(imageWidth: 1000, imageHeight: 500,
                                                          faceBounds: CGRect(x: 0, y: 0, width: 0.2, height: 0.3)))
        #expect(edge == CGRect(x: 0, y: 0, width: 205, height: 165))
        // Too small, empty and outside faces have no crop.
        #expect(EyeStateModel.eyeLineRect(imageWidth: 1000, imageHeight: 500, faceBounds: CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01)) == nil)
        #expect(EyeStateModel.eyeLineRect(imageWidth: 1000, imageHeight: 500, faceBounds: .zero) == nil)
        #expect(EyeStateModel.eyeLineRect(imageWidth: 1000, imageHeight: 500, faceBounds: CGRect(x: 2, y: 2, width: 0.2, height: 0.2)) == nil)
    }

    @Test func `a clear model verdict decides the face, otherwise the aperture does`() {
        var face = FaceEyeState(id: 0, left: EyeFixture.open, right: EyeFixture.open, yawRadians: 0)
        #expect(face.state == .open && !face.decidedByModel)
        face.model = EyeModelVerdict(state: .closed, answer: "closed")
        #expect(face.state == .closed && face.apertureState == .open && face.decidedByModel)
        face.model = EyeModelVerdict(state: .unknown, answer: "maybe")
        #expect(face.state == .open && !face.decidedByModel)

        var shut = FaceEyeState(id: 1, left: EyeFixture.closed, right: EyeFixture.open, yawRadians: 0)
        shut.model = EyeModelVerdict(state: .open, answer: "open")
        #expect(shut.state == .open, "The model overrides a closed aperture reading too")
    }

    @Test func `the analyzer asks the model once per face, on the eye-line crop`() async throws {
        let fake = FakeModel(answers: ["closed", "Open."])
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.4),
                                                                         CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.3)])
        let image = try EyeFixture.image(width: 400, height: 300)
        let result = try await EyeStateAnalyzer().analyze(image, faces: faces, model: fake.model())
        #expect(result.model == "fake|eye-prompt-\(EyeStateModel.promptVersion)")
        #expect(result.faces.map(\.state) == [.closed, .open])
        #expect(result.faces.map(\.decidedByModel) == [true, true])
        #expect(result.faces.map { $0.model?.answer } == ["closed", "Open."])
        // Gray image: Vision finds no landmarks, so without the model both would be unknown.
        #expect(result.faces.map(\.apertureState) == [.unknown, .unknown])
        #expect(fake.crops == [CGSize(width: 126, height: 126), CGSize(width: 84, height: 84)])
        #expect(fake.instructions.allSatisfy { $0 == EyeStateModel.instruction })
    }

    @Test func `without a model, results are aperture only`() async throws {
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.4)])
        let result = try await EyeStateAnalyzer().analyze(try EyeFixture.image(width: 400, height: 300), faces: faces)
        #expect(result.model == nil && result.faces[0].model == nil)
    }

    @Test func `a model failure falls back to the aperture result and isn't cached`() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "EyeStateModelTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(fileURLWithPath: "/tmp/frame.ARW")
        let fails = Mutex(true)
        let calls = Mutex(0)
        let flaky = EyeStateModel(name: "flaky") { _, _ in
            calls.withLock { $0 += 1 }
            if fails.withLock({ $0 }) { throw ModelFailure() }
            return "closed"
        }
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.4)])
        let image = try EyeFixture.image(width: 400, height: 300)
        let sources = EyeStateSources(revision: { _ in "r1" }, preview: { _ in image }, faceEvidence: { _ in faces },
                                      model: { flaky })
        let loader = EyeStateLoader(sources: sources, cache: EyeStateCache(directory: directory))

        let fallback = try await loader.eyeStates(for: url)
        #expect(fallback.model == nil && fallback.faces[0].model == nil)
        #expect(fallback.modelError?.contains("ModelFailure") == true)
        #expect(fallback.faces[0].state == fallback.faces[0].apertureState)
        #expect(loader.cachedEyeStates(for: url) == nil, "A fallback isn't cached under the model")

        fails.withLock { $0 = false }
        let judged = try await loader.eyeStates(for: url)
        #expect(judged.model == flaky.identity && judged.modelError == nil && judged.faces[0].state == .closed)
        #expect(calls.withLock { $0 } == 2, "The next load asked the model again")
        #expect(loader.cachedEyeStates(for: url) == judged)
    }

    @Test func `cancellation by the model ends the analysis`() async throws {
        let cancelled = EyeStateModel(name: "cancelled") { _, _ in throw CancellationError() }
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.4)])
        let image = try EyeFixture.image(width: 400, height: 300)
        await #expect(throws: CancellationError.self) { try await EyeStateAnalyzer().analyze(image, faces: faces, model: cancelled) }
    }

    @Test func `the cache keeps model and aperture-only results apart`() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "EyeStateModelTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(fileURLWithPath: "/tmp/frame.ARW")
        let fake = FakeModel(answers: ["closed", "closed", "closed"])
        let current = ModelBox()
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)])
        let image = try EyeFixture.image(width: 400, height: 300)
        let sources = EyeStateSources(revision: { _ in "r1" }, preview: { _ in image }, faceEvidence: { _ in faces },
                                      model: { current.value })
        let loader = EyeStateLoader(sources: sources, cache: EyeStateCache(directory: directory))

        let aperture = try await loader.eyeStates(for: url)
        #expect(aperture.model == nil && fake.crops.isEmpty)

        current.set(fake.model(name: "qwen-a"))
        #expect(loader.cachedEyeStates(for: url) == nil, "An aperture-only record doesn't answer for a model")
        let judged = try await loader.eyeStates(for: url)
        #expect(judged.model == "qwen-a|eye-prompt-\(EyeStateModel.promptVersion)" && judged.faces[0].state == .closed)
        _ = try await loader.eyeStates(for: url)
        #expect(fake.crops.count == 1, "The model result is cached")
        #expect(loader.cachedEyeStates(for: url) == judged)

        current.set(fake.model(name: "qwen-b"))
        _ = try await loader.eyeStates(for: url)
        #expect(fake.crops.count == 2, "Another model asks again")

        current.set(nil)
        #expect(try await loader.eyeStates(for: url).model == nil)
        #expect(fake.crops.count == 2)
    }
}
