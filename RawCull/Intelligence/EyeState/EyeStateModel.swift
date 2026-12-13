import CoreGraphics
import Foundation

/// A vision-language model that judges eye state from a crop around the eyes. RawCull wires
/// it to its installed Qwen model (`QwenInferenceRuntime.respond`); without one, eye state
/// falls back to the aperture measurement.
///
/// On 75 labeled faces (19 closed, 2026-12-13), Qwen3-VL 2B on the eye-line crop of RawCull's
/// 1600 px preview caught 10 closed faces and called no open face closed, against 9 and 1 for
/// the aperture alone. See RawCull-test/Docs/Features/EyeState.md, Calibration.
nonisolated struct EyeStateModel: Sendable {
    /// Bump when the instruction, the crop or the answer parsing changes.
    static let promptVersion = 1

    static let instruction = "Look at this person's eyes. Are both eyes open, or is at least one eye closed? "
        + "Answer with one word: open or closed."

    /// Enough for the one-word answer.
    static let maximumResponseTokens = 4

    /// Identifies the model, for example its name; part of the cache signature, so results
    /// from different models or prompt versions are never mixed.
    let name: String
    /// Sends the instruction and the crop to the model and returns its raw text answer.
    let ask: @Sendable (_ instruction: String, _ image: CGImage) async throws -> String

    var identity: String {
        "\(name)|eye-prompt-\(Self.promptVersion)"
    }

    /// Asks the model about one face. Cancellation and model errors propagate; an answer
    /// that is neither open nor closed becomes an `unknown` verdict.
    func verdict(preview: CGImage, faceBounds: CGRect) async throws -> EyeModelVerdict? {
        guard let crop = Self.eyeLineCrop(preview, faceBounds: faceBounds) else { return nil }
        try Task.checkCancellation()
        let answer = try await ask(Self.instruction, crop)
        return EyeModelVerdict(state: Self.parse(answer), answer: String(answer.prefix(40)))
    }

    /// A square as wide as the face (plus 5%), centered on the eye line about 40% down the
    /// face box, clipped to the image. `faceBounds` is normalized with a top-left origin, like
    /// `FaceEvidence.normalizedBounds`. Nil when the crop would be smaller than 16 pixels.
    static func eyeLineCrop(_ image: CGImage, faceBounds: CGRect) -> CGImage? {
        guard let rect = eyeLineRect(imageWidth: image.width, imageHeight: image.height, faceBounds: faceBounds) else { return nil }
        return image.cropping(to: rect)
    }

    static func eyeLineRect(imageWidth: Int, imageHeight: Int, faceBounds: CGRect) -> CGRect? {
        let width = CGFloat(imageWidth), height = CGFloat(imageHeight)
        let box = CGRect(x: faceBounds.minX * width, y: faceBounds.minY * height,
                         width: faceBounds.width * width, height: faceBounds.height * height)
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nil }
        let side = box.width * 1.05
        let center = CGPoint(x: box.midX, y: box.minY + box.height * 0.4)
        let square = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard !square.isNull, square.width >= 16, square.height >= 16 else { return nil }
        return square
    }

    /// Reads a one-word answer. Anything that says both or neither is unknown.
    static func parse(_ answer: String) -> EyeState {
        let text = answer.lowercased()
        let closed = text.contains("closed"), open = text.contains("open")
        switch (closed, open) {
        case (true, false): return .closed
        case (false, true): return .open
        default: return .unknown
        }
    }
}

/// The model's answer for one face.
nonisolated struct EyeModelVerdict: Codable, Equatable, Sendable {
    let state: EyeState
    /// The raw answer, truncated, for the badge's help text and the report.
    let answer: String
}
