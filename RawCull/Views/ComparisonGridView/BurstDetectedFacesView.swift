import OSLog
import PhotoAnalysisKit
import PhotoEvidenceContracts
import PhotoEvidenceEngine
import SwiftUI

private nonisolated struct BurstDetectedCrop: Identifiable, Sendable {
    let evidence: DetectedFaceCloseUp
    let animalKind: AnimalCloseUpDetector.Kind?
    let crop: CGImage
    var id: Int {
        evidence.id
    }
}

private nonisolated enum BurstFaceStatus: Equatable, Sendable {
    case ready(faces: Int)
    case noFace
    case detailUnavailable
}

/// Bounds the number of concurrent preview decodes and Vision passes for
/// detected-face evidence. Waiters leave promptly when cancelled.
actor BurstEvidenceWorkLimiter {
    static let shared = BurstEvidenceWorkLimiter(limit: 2)
    private let limit: Int
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private(set) var maxObservedActive = 0

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async throws {
        try Task.checkCancellation()
        if active < limit {
            active += 1
            maxObservedActive = max(maxObservedActive, active)
            return
        }
        let id = UUID()
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        guard granted else { throw CancellationError() }
    }

    func release() {
        if waiters.isEmpty {
            active -= 1
        } else {
            // Hand the slot straight to the next waiter.
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }
}

/// The actor owns only the prune timestamp and caches. Decoding and Vision run
/// in `@concurrent` helpers behind a small limiter, so close-up tiles and People
/// Ranking no longer queue behind one another on a single actor.
actor BurstDetectedFaceLoader {
    static let shared = BurstDetectedFaceLoader()
    private let limiter: BurstEvidenceWorkLimiter
    private let cache = FaceEvidenceCache()
    private var nextFaceCachePrune = Date.distantPast

    private final class AnimalRegions {
        let values: [AnimalCloseUpDetector.Region]

        init(_ values: [AnimalCloseUpDetector.Region]) {
            self.values = values
        }
    }

    private let animalCache: NSCache<NSString, AnimalRegions> = {
        let cache = NSCache<NSString, AnimalRegions>()
        cache.countLimit = 64
        return cache
    }()

    init(limiter: BurstEvidenceWorkLimiter = .shared) {
        self.limiter = limiter
    }

    private func limited<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        try await limiter.acquire()
        do {
            let value = try await operation()
            await limiter.release()
            return value
        } catch {
            await limiter.release()
            throw error
        }
    }

    @concurrent private nonisolated static func decodePreview(_ url: URL) async throws -> CGImage {
        try Task.checkCancellation()
        let request = ReviewSourceRequest(url: url, preference: .highQualityPreview,
                                          policy: .appearance, embeddedPreviewMaximumDimension: FaceEvidenceCache.previewMaximumDimension)
        guard let preview = try ReviewEmbeddedPreviewLoader().load(request)?.image else {
            throw CloseUpRenderError.unavailable
        }
        return preview
    }

    /// One shared analyzer. Its Vision passes, like every Vision request in
    /// PhotoAnalysisKit, run one at a time through `VisionRequestGate.shared`:
    /// see https://github.com/rsyncOSX/RawCull/blob/e32a93faee7f9e4f3f7de52ef0068e905b85c862/Docs/visionupdate.md.
    private static let faceAnalyzer = FaceEvidenceAnalyzer()

    @concurrent private nonisolated static func analyzeFaces(_ preview: CGImage) async throws -> FaceEvidenceResult {
        try Task.checkCancellation()
        return try await faceAnalyzer.analyze(preview)
    }

    @concurrent private nonisolated static func detectAnimals(_ preview: CGImage) async throws -> [AnimalCloseUpDetector.Region]? {
        try Task.checkCancellation()
        return try? await AnimalCloseUpDetector.regions(in: preview)
    }

    /// Eye state for the face strip and People Ranking (Intelligence/EyeState). It reuses this
    /// loader's preview decode, work limiter and face evidence, and asks Qwen when
    /// `EyeStateQwenSource` has it.
    static let eyeStateLoader = EyeStateLoader(sources: EyeStateSources(
        revision: { BurstCloseUpIdentity.revision($0) },
        preview: { url in try await BurstDetectedFaceLoader.shared.eyeStatePreview(url) },
        faceEvidence: { url in try await BurstDetectedFaceLoader.shared.evidence(for: url) },
        model: { EyeStateQwenSource.shared.model() },
    ))

    /// Eye states for every detected face in `url`, cache-first.
    func eyeStates(for url: URL) async throws -> EyeStateResult {
        let access = await RawCullCatalogAccess.shared.retainAccess(for: [url])
        defer { withExtendedLifetime(access) {} }
        return try await Self.eyeStateLoader.eyeStates(for: url)
    }

    private func eyeStatePreview(_ url: URL) async throws -> CGImage {
        let access = await RawCullCatalogAccess.shared.retainAccess(for: [url])
        defer { withExtendedLifetime(access) {} }
        return try await limited { try await Self.decodePreview(url) }
    }

    func evidence(for url: URL) async throws -> FaceEvidenceResult {
        let access = await RawCullCatalogAccess.shared.retainAccess(for: [url])
        defer { withExtendedLifetime(access) {} }
        try Task.checkCancellation()
        let revision = BurstCloseUpIdentity.revision(url)
        if let cached = cache.load(for: url, signature: FaceEvidenceCache.signature(sourceRevision: revision)),
           BurstCloseUpIdentity.revision(url) == revision {
            return cached
        }
        return try await loadEvidence(url, revision: revision).result
    }

    private func loadEvidence(_ url: URL, revision: String) async throws -> (preview: CGImage, result: FaceEvidenceResult) {
        try Task.checkCancellation()
        let now = Date.now
        if now >= nextFaceCachePrune {
            cache.pruneExpiredRecords(now: now)
            nextFaceCachePrune = now.addingTimeInterval(24 * 60 * 60)
        }
        let preview = try await limited { try await Self.decodePreview(url) }
        try Task.checkCancellation()

        let signature = FaceEvidenceCache.signature(sourceRevision: revision)
        let cached = cache.load(for: url, signature: signature, width: preview.width, height: preview.height)
        let result: FaceEvidenceResult = if let cached {
            cached
        } else {
            try await limited { try await Self.analyzeFaces(preview) }
        }
        try Task.checkCancellation()
        guard BurstCloseUpIdentity.revision(url) == revision else {
            throw CloseUpRenderError.sourceChanged
        }
        if cached == nil {
            do {
                try cache.save(result, for: url, signature: signature)
            } catch {
                Logger.process.debugMessageOnly("FaceEvidenceCache: WRITE FAILED")
            }
        }
        return (preview, result)
    }

    fileprivate func load(_ url: URL) async throws -> (faces: [BurstDetectedCrop], animals: [BurstDetectedCrop]?, status: BurstFaceStatus) {
        let access = await RawCullCatalogAccess.shared.retainAccess(for: [url])
        defer { withExtendedLifetime(access) {} }
        let revision = BurstCloseUpIdentity.revision(url)
        let (preview, result) = try await loadEvidence(url, revision: revision)
        let animalKey = "\(revision)|\(preview.width)x\(preview.height)" as NSString
        let cachedAnimals = animalCache.object(forKey: animalKey)
        let animalRegions: [AnimalCloseUpDetector.Region]? = if let cachedAnimals {
            cachedAnimals.values
        } else {
            try await limited { try await Self.detectAnimals(preview) }
        }
        try Task.checkCancellation()
        guard BurstCloseUpIdentity.revision(url) == revision else {
            throw CloseUpRenderError.sourceChanged
        }
        if cachedAnimals == nil, let animalRegions {
            animalCache.setObject(AnimalRegions(animalRegions), forKey: animalKey)
        }
        let faces: [BurstDetectedCrop] = result.faces.compactMap { face in
            let target = DetectedFaceCloseUp(id: face.id, normalizedBounds: face.normalizedBounds,
                                             localDetail: face.localDetail)
            guard let crop = DetectedFaceRasterizer.crop(target, from: preview) else { return nil }
            return BurstDetectedCrop(evidence: target, animalKind: nil, crop: crop)
        }
        let animals: [BurstDetectedCrop]? = animalRegions.map { regions in
            regions.enumerated().compactMap { index, region in
                let target = DetectedFaceCloseUp(id: index, normalizedBounds: region.bounds, localDetail: nil)
                guard let crop = DetectedFaceRasterizer.crop(target, from: preview) else { return nil }
                return BurstDetectedCrop(evidence: target, animalKind: region.kind, crop: crop)
            }
        }
        let status: BurstFaceStatus = if result.faces.isEmpty {
            .noFace
        } else if result.faces.allSatisfy({ face in face.localDetail.map { $0.isFinite && $0 > 0 } ?? false }) {
            .ready(faces: result.faces.count)
        } else {
            .detailUnavailable
        }
        return (faces, animals, status)
    }
}

/// Whether the close-ups panel has detected crops, or a problem, to show above the frames.
nonisolated enum BurstDetectedFacesPresence: Equatable, Sendable {
    case empty
    case content

    /// One frame stays hidden until something is found, so checking a photo without a
    /// face does not move the close-up. Several frames stay until every one is empty.
    static func showsSection(urls: [URL], presence: [URL: Self]) -> Bool {
        if urls.count == 1 { return presence[urls[0]] == .content }
        return urls.contains { presence[$0] != .empty }
    }
}

struct BurstDetectedFacesView: View {
    let url: URL
    var onPresence: (BurstDetectedFacesPresence) -> Void = { _ in }

    private enum State {
        case loading
        case loaded(faces: [BurstDetectedCrop], animals: [BurstDetectedCrop]?, status: BurstFaceStatus)
        case unavailable
    }

    /// Eye state loads after the crops are shown; Qwen takes about 0.8 s per face.
    private enum EyeStates {
        case loading
        case loaded(EyeStateResult)
        case unavailable
    }

    @State private var state = State.loading
    @State private var eyes = EyeStates.loading
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch state {
            case .loading:
                Label("Checking…", systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.yellow)

            case let .loaded(faces, animals, status):
                if !faces.isEmpty || animals?.isEmpty == false {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(faces) { face in
                                cropTile(face)
                            }
                            ForEach(animals ?? []) { animal in
                                cropTile(animal)
                            }
                        }
                    }
                }
                if status != .noFace { faceStatusLabel(status) }
                if animals == nil {
                    HStack {
                        Text("Animal close-ups unavailable").font(.caption).foregroundStyle(.secondary)
                        Button("Retry") { retry += 1 }.controlSize(.small)
                    }
                }

            case .unavailable:
                HStack {
                    Label("Face check unavailable", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("Retry") { retry += 1 }.controlSize(.small)
                }
            }
        }
        .task(id: retry) {
            state = .loading
            eyes = .loading
            do {
                try await Task.sleep(for: .milliseconds(150))
                let detections = try await BurstDetectedFaceLoader.shared.load(url)
                try Task.checkCancellation()
                state = .loaded(faces: detections.faces, animals: detections.animals, status: detections.status)
                let isEmpty = detections.status == .noFace && detections.animals?.isEmpty == true
                onPresence(isEmpty ? .empty : .content)
                guard !detections.faces.isEmpty else { return }
            } catch {
                guard !Task.isCancelled else { return }
                state = .unavailable
                onPresence(.content)
                return
            }
            do {
                let result = try await BurstDetectedFaceLoader.shared.eyeStates(for: url)
                try Task.checkCancellation()
                eyes = .loaded(result)
            } catch {
                guard !Task.isCancelled else { return }
                eyes = .unavailable
            }
        }
    }

    private func faceStatusLabel(_ status: BurstFaceStatus) -> some View {
        let title: LocalizedStringKey = switch status {
        case .ready(faces: 1): "Face ready"
        case let .ready(faces): "\(faces) faces ready"
        case .noFace: "No face detected"
        case .detailUnavailable: "Face detail unavailable"
        }
        let ready = if case .ready = status { true } else { false }
        return Label(title, systemImage: ready ? "checkmark.circle" : "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(ready ? Color.green : Color.red)
            .help("Face evidence for this frame, measured from the embedded preview.")
    }

    private func cropTile(_ face: BurstDetectedCrop) -> some View {
        let label: LocalizedStringResource = switch face.animalKind {
        case .head: "Animal head"
        case .eye: "Animal eye"
        case nil: "Detected face \(face.id + 1)"
        }
        return VStack(alignment: .leading, spacing: 3) {
            Image(decorative: face.crop, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(width: 118, height: 92)
                .background(.black)
                .accessibilityLabel(Text(label))
            if face.animalKind != nil {
                Text(label)
            } else {
                switch eyes {
                case .loading: EyeStateBadge(face: nil)
                case let .loaded(result): EyeStateBadge(face: result.face(face.id))
                case .unavailable: EmptyView()
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}
