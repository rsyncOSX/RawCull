import CoreGraphics
import Foundation
@testable import RawCull
import Synchronization
import Testing

/// A stand-in for the Qwen runtime that answers "closed" and records each request.
private final class FakeQwen: QwenInferenceServing {
    private let requests = Mutex<[QwenVisionRequest]>([])
    var count: Int { requests.withLock { $0.count } }
    var isEmpty: Bool { requests.withLock { $0.isEmpty } }
    var last: QwenVisionRequest? { requests.withLock { $0.last } }

    func inputCapabilities() async -> QwenInputCapabilities? { nil }
    func validate(url _: URL) async -> QwenModelStatus { .notConfigured }
    func clear() async {}
    func respond(to request: QwenVisionRequest) async throws -> String {
        requests.withLock { $0.append(request) }
        return "closed"
    }
}

private final class Switch: Sendable {
    private let state = Mutex(true)
    var isOn: Bool { state.withLock { $0 } }
    func set(_ value: Bool) { state.withLock { $0 = value } }
}

@Suite("Eye state Qwen source")
struct EyeStateQwenSourceTests {
    let image = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!

    @Test func `no model until Settings publishes an available Qwen`() {
        let source = EyeStateQwenSource(isEnabled: { true })
        #expect(source.model() == nil)
        source.publish(FakeQwen(), modelName: nil)
        #expect(source.model() == nil)
        source.publish(nil, modelName: "qwen3_vl_2b")
        #expect(source.model() == nil)
        source.publish(FakeQwen(), modelName: "qwen3_vl_2b")
        #expect(source.model()?.identity == "qwen3_vl_2b|eye-prompt-\(EyeStateModel.promptVersion)")
        source.publish(nil, modelName: nil)
        #expect(source.model() == nil)
    }

    @Test func `the model asks Qwen with the eye-state request`() async throws {
        let qwen = FakeQwen()
        let source = EyeStateQwenSource(isEnabled: { true })
        source.publish(qwen, modelName: "qwen3_vl_2b")
        let answer = try await #require(source.model()).ask(EyeStateModel.instruction, image)
        #expect(answer == "closed" && qwen.count == 1)
        #expect(qwen.last?.instruction == EyeStateModel.instruction)
        #expect(qwen.last?.maximumResponseTokens == EyeStateModel.maximumResponseTokens)
        #expect(qwen.last?.captureDiagnostics == false)
    }

    @Test func `the Settings switch turns the model off`() {
        let enabled = Switch()
        let source = EyeStateQwenSource(isEnabled: { enabled.isOn })
        source.publish(FakeQwen(), modelName: "qwen3_vl_2b")
        #expect(source.model() != nil)
        enabled.set(false)
        #expect(source.model() == nil)
    }

    @Test func `a pause withholds Qwen, even from a model handed out before it`() async throws {
        let qwen = FakeQwen()
        let source = EyeStateQwenSource(isEnabled: { true })
        source.publish(qwen, modelName: "qwen3_vl_2b")
        let earlier = try #require(source.model())
        source.setPaused(true)
        #expect(source.model() == nil)
        await #expect(throws: EyeStateQwenSource.Paused.self) { try await earlier.ask(EyeStateModel.instruction, image) }
        #expect(qwen.isEmpty)
        source.setPaused(false)
        #expect(source.model() != nil)
    }
}
