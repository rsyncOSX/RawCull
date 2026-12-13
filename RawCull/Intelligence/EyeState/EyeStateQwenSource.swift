import Foundation
import Synchronization

/// Hands the installed Qwen model to eye state (`EyeStateSources.model`).
///
/// Settings publishes the validated Qwen runtime whenever its status changes, and Combined
/// Review pauses this source while it holds its lease, so eye state never competes with a
/// review for Qwen. With Qwen missing, paused, or switched off in Settings › AI, eye state
/// uses the eye contours alone.
nonisolated final class EyeStateQwenSource: Sendable {
    static let shared = EyeStateQwenSource()

    /// UserDefaults key for Settings › AI › "Check eyes with Qwen"; on when absent.
    static let enabledKey = "eyeStateChecksWithQwen"

    /// Thrown by a model handed out before a pause, so that load falls back to the contours
    /// without caching.
    nonisolated struct Paused: Error {}

    private nonisolated struct State: Sendable {
        var qwen: (any QwenInferenceServing)?
        var modelName: String?
        var paused = false
    }

    private let state = Mutex(State())
    private let isEnabled: @Sendable () -> Bool

    init(isEnabled: @escaping @Sendable () -> Bool = {
        UserDefaults.standard.object(forKey: EyeStateQwenSource.enabledKey) as? Bool ?? true
    }) {
        self.isEnabled = isEnabled
    }

    /// Called by Settings with the validated runtime and its model name, or nil when Qwen
    /// isn't available.
    func publish(_ qwen: (any QwenInferenceServing)?, modelName: String?) {
        state.withLock { state in
            state.qwen = modelName == nil ? nil : qwen
            state.modelName = qwen == nil ? nil : modelName
        }
    }

    /// Called by Combined Review's lease when it is acquired and released.
    func setPaused(_ paused: Bool) {
        state.withLock { $0.paused = paused }
    }

    /// The model for one eye-state load, or nil for the contours alone.
    func model() -> EyeStateModel? {
        guard isEnabled() else { return nil }
        let current = state.withLock { $0 }
        guard !current.paused, let qwen = current.qwen, let modelName = current.modelName else { return nil }
        return EyeStateModel(name: modelName) { [self] instruction, image in
            guard !state.withLock({ $0.paused }) else { throw Paused() }
            return try await qwen.respond(to: QwenVisionRequest(
                instruction: instruction, image: image,
                maximumResponseTokens: EyeStateModel.maximumResponseTokens, captureDiagnostics: false,
            ))
        }
    }
}
