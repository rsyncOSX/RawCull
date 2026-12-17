// Qwen's actor-isolated provider and inference lifecycle.
import CoreAILanguageModels
import CoreAIQwenBackend
import CoreGraphics
import Foundation
import FoundationModels
import ImageIO

nonisolated enum QwenModelStatus: Equatable, Sendable {
    case notConfigured
    case checking(URL)
    case available(url: URL, modelName: String)
    case missing(URL)
    case invalid(url: URL, reason: String)

    var isAvailable: Bool {
        if case .available = self {
            true
        } else {
            false
        }
    }
}

nonisolated protocol QwenInferenceServing: AnyObject, Sendable {
    func inputCapabilities() async -> QwenInputCapabilities?
    func validate(url: URL) async -> QwenModelStatus
    func respond(to request: QwenVisionRequest) async throws -> String
    func clear() async
}

nonisolated struct QwenVisionRequest: Sendable {
    let instruction: String
    let image: CGImage
    let maximumResponseTokens: Int
    var captureDiagnostics = true
}

actor QwenInferenceRuntime: QwenInferenceServing {
    private var provider: CoreAIQwenProvider?
    private var model: CoreAIVisionLanguageModel?
    private var capabilities: QwenInputCapabilities?
    private var modelGeneration: UInt64 = 0
    private let generationGate = QwenGenerationGate()
    private var activeGeneration: Task<String, Error>?
    /// The bundle files behind `provider`, to recognize an unchanged model.
    private var validatedBundle: RawCullAIModelResourceSnapshot?
    private var lastUsed = ContinuousClock.now
    private var idleUnloadTask: Task<Void, Never>?
    private var memoryPressureSource: (any DispatchSourceMemoryPressure)?

    /// The loaded model takes several gigabytes, so it is released when unused this long,
    private static let idleLifetime = Duration.seconds(10 * 60)
    /// or this long once memory is short. Not at once: work on many photos pauses between them.
    private static let idleLifetimeUnderPressure = Duration.seconds(30)

    nonisolated struct Identity: Equatable, Sendable {
        let name: String
        let generation: UInt64
    }

    func assessmentIdentity() -> Identity? {
        provider.map { Identity(name: $0.configuration.name, generation: modelGeneration) }
    }

    func validate(url: URL) -> QwenModelStatus {
        let standardizedURL = url.standardizedFileURL
        let bundle = RawCullAIModelResourceSnapshot(candidateURLs: [standardizedURL])
        if let provider, bundle == validatedBundle {
            // Nothing changed: keep the loaded model and any running generation.
            return .available(url: standardizedURL, modelName: provider.configuration.name)
        }
        activeGeneration?.cancel()
        modelGeneration &+= 1
        validatedBundle = nil
        switch CoreAIQwenProvider.factory.capability(in: [standardizedURL]) {
        case let .available(resource):
            do {
                let provider = try CoreAIQwenProvider.factory.makeProvider(from: resource)
                guard provider.configuration.modality == .vision else {
                    resetModel()
                    return .invalid(
                        url: resource.bundleURL,
                        reason: QwenModelError.visionModelRequired.localizedDescription,
                    )
                }
                capabilities = QwenInputCapabilities.inspect(provider: provider, bundleURL: resource.bundleURL)
                self.provider = provider
                validatedBundle = bundle
                model = nil
                return .available(
                    url: resource.bundleURL,
                    modelName: provider.configuration.name,
                )
            } catch {
                resetModel()
                return .invalid(url: standardizedURL, reason: Self.message(for: error))
            }

        case .missing:
            resetModel()
            return .missing(standardizedURL)

        case let .invalid(url, reason):
            resetModel()
            return .invalid(url: url, reason: reason)
        }
    }

    func assessForMCP(rubric: [String], image: CGImage, identity: Identity) async throws -> QwenPhotoAssessment {
        let criteria = "Return the complete structured photograph assessment. Focus evidence on "
            + rubric.joined(separator: ", ")
            + ". Use null score and evidence where unsupported. Use at most 160 characters per evidence sentence."
        for attempt in 0 ..< 2 {
            try Task.checkCancellation()
            guard assessmentIdentity() == identity else { throw MCPAssessmentError.modelChanged }
            let retry = attempt == 0 ? "" : " Return JSON with every required key and no surrounding prose."
            do {
                let response = try await respond(to: .init(
                    instruction: Self.assessmentInstruction(criteria: criteria + retry),
                    image: image, maximumResponseTokens: 512, captureDiagnostics: false,
                ))
                try Task.checkCancellation()
                guard assessmentIdentity() == identity else { throw MCPAssessmentError.modelChanged }
                if let result = try? QwenPhotoAssessment.decodeResponse(response) {
                    return result
                }
            } catch QwenModelError.emptyResponse {
                // Apply the same single retry as for invalid JSON.
            }
        }
        throw QwenModelError.invalidStructuredResponse
    }

    nonisolated enum MCPAssessmentError: Error {
        case modelChanged
    }

    func respond(to request: QwenVisionRequest) async throws -> String {
        guard (1 ... 4096).contains(request.maximumResponseTokens) else {
            throw QwenModelError.invalidTokenLimit
        }
        let requestedGeneration = modelGeneration
        try await generationGate.acquire()
        do {
            try Task.checkCancellation()
            guard modelGeneration == requestedGeneration else { throw CancellationError() }
            guard let provider else { throw QwenModelError.modelUnavailable }
            let generation = modelGeneration
            let task = Task {
                try await self.generate(request: request, provider: provider, generation: generation)
            }
            activeGeneration = task
            let content = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            activeGeneration = nil
            noteModelUsed()
            await generationGate.release()
            return content
        } catch {
            activeGeneration = nil
            noteModelUsed()
            await generationGate.release()
            throw error
        }
    }

    private func generate(
        request: QwenVisionRequest,
        provider: CoreAIQwenProvider,
        generation: UInt64,
    ) async throws -> String {
        let model: CoreAIVisionLanguageModel
        if let loadedModel = self.model {
            model = loadedModel
        } else {
            let loadedModel = try await provider.makeVisionLanguageModel()
            try Task.checkCancellation()
            guard modelGeneration == generation else { throw CancellationError() }
            self.model = loadedModel
            model = loadedModel
        }

        let session = LanguageModelSession(model: model)
        let response = try await session.respond(
            options: GenerationOptions(maximumResponseTokens: request.maximumResponseTokens),
        ) {
            Attachment(request.image)
            request.instruction
        }
        try Task.checkCancellation()
        guard modelGeneration == generation else { throw CancellationError() }
        let content = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if request.captureDiagnostics {
            captureDiagnostic(request: request, response: content)
        }
        guard !content.isEmpty else { throw QwenModelError.emptyResponse }
        return content
    }

    /// Starts the idle countdown again. `provider` stays, so the next request
    /// only has to load the model.
    private func noteModelUsed() {
        guard model != nil else { return }
        lastUsed = .now
        observeMemoryPressure()
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.idleLifetime) } catch { return }
            await self?.unloadModel(ifIdleFor: Self.idleLifetime)
        }
    }

    private func observeMemoryPressure() {
        guard memoryPressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            Task { await self?.unloadModel(ifIdleFor: Self.idleLifetimeUnderPressure) }
        }
        source.resume()
        memoryPressureSource = source
    }

    private func unloadModel(ifIdleFor minimum: Duration) {
        guard activeGeneration == nil, lastUsed.duration(to: .now) >= minimum else { return }
        model = nil
    }

    /// Opt-in retention of the request raster before backend preprocessing, not an encoder tensor.
    private func captureDiagnostic(request: QwenVisionRequest, response: String) {
        guard let path = ProcessInfo.processInfo.environment["RAWCULL_AI_CAPTURE_DIR"], !path.isEmpty else { return }
        struct Capture: Encodable {
            let instruction: String
            let response: String
            let textTruncated: Bool
            let maximumResponseTokens: Int
            let inputWidth: Int
            let inputHeight: Int
            let imageFileName: String
            let inputStage: String
            let capabilities: QwenInputCapabilities?
        }
        let directory = URL(filePath: path, directoryHint: .isDirectory)
        let stem = UUID().uuidString
        let imageName = stem + ".png"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let permissions = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
            guard let permissions, permissions.intValue & 0o077 == 0 else { return }
            let png = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, request.image, nil)
            guard CGImageDestinationFinalize(destination) else { return }
            let imageURL = directory.appendingPathComponent(imageName)
            guard Self.writePrivate(png as Data, to: imageURL) else { return }
            let capture = Capture(instruction: String(request.instruction.prefix(16384)),
                                  response: String(response.prefix(8192)),
                                  textTruncated: request.instruction.count > 16384 || response.count > 8192,
                                  maximumResponseTokens: request.maximumResponseTokens,
                                  inputWidth: request.image.width, inputHeight: request.image.height,
                                  imageFileName: imageName, inputStage: "request raster before backend preprocessing",
                                  capabilities: capabilities)
            let jsonURL = directory.appendingPathComponent(stem + ".json")
            _ = try Self.writePrivate(JSONEncoder().encode(capture), to: jsonURL)
        } catch {
            // Optional diagnostic capture must not change inference outcomes.
        }
    }

    /// Creates the file readable by the user only, with no moment in between.
    private static func writePrivate(_ data: Data, to url: URL) -> Bool {
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    func inputCapabilities() async -> QwenInputCapabilities? {
        capabilities
    }

    func clear() {
        activeGeneration?.cancel()
        modelGeneration &+= 1
        resetModel()
    }

    nonisolated static func assessmentInstruction(criteria: String) -> String {
        """
        Analyze this photograph and answer the user's request:
        \(criteria)

        If the request is a photo assessment, return exactly one JSON object and no
        Markdown using this schema:
        {
          "schemaVersion": 2,
          "subject": "short description of the main subject",
          "compositionScore": 1-5 or null,
          "compositionEvidence": "visible framing evidence" or null,
          "exposureScore": 1-5 or null,
          "exposureEvidence": "visible lighting or tonal evidence" or null,
          "subjectVisibilityScore": 1-5 or null,
          "subjectVisibilityEvidence": "visible extent or occlusion of the main subject" or null,
          "eyesOpen": null,
          "problems": ["up to four short visible problems"],
          "strengths": ["up to four short visible strengths"],
          "confidence": 0.0-1.0
        }

        Include every key. Scores and confidence are model judgments, not measurements.
        Each score needs its own criterion evidence sentence (maximum 240 characters).
        When unsupported, return null for both that score and its evidence. Do not use
        background visibility or texture as evidence of main-subject visibility or detail.
        Eyes and expression remain unknown: this path has no qualified anatomical evidence.
        Assess only the supplied preview; camera processing, resizing and model input
        resolution limit fine detail. Do not infer RAW recovery, eye detail or focus accuracy.
        Base the answer only on visible evidence. If the user's request does not fit
        this assessment schema, answer it normally in plain text.
        """
    }

    private func resetModel() {
        model = nil
        idleUnloadTask?.cancel()
        validatedBundle = nil
        provider = nil
        capabilities = nil
    }

    private static func message(for error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? String(reflecting: error) : description
    }
}

/// Test providers and alternate backends may not expose input diagnostics.
nonisolated extension QwenInferenceServing {
    func inputCapabilities() async -> QwenInputCapabilities? {
        nil
    }
}
