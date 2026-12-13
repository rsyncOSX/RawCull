import CoreGraphics
import Foundation
@testable import RawCull
import PhotoAnalysisKit
import Synchronization
import Testing

private actor CallCounter {
    private(set) var previews = 0
    private(set) var faces = 0
    func preview() { previews += 1 }
    func face() { faces += 1 }
}

private final class RevisionBox: Sendable {
    private let state = Mutex("r1")
    var value: String { state.withLock { $0 } }
    func set(_ value: String) { state.withLock { $0 = value } }
}

@Suite("Eye state cache and loader")
struct EyeStateLoaderTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "EyeStateTests-" + UUID().uuidString)
    let url = URL(fileURLWithPath: "/tmp/frame.ARW")

    func result(faces: [FaceEyeState] = [], width: Int = 40, height: Int = 30, detector: Int = 3) -> EyeStateResult {
        EyeStateResult(algorithmVersion: EyeStateResult.algorithmVersion, thresholds: .initial,
                       landmarksRevision: EyeStateAnalyzer.landmarksRevision, faceDetectorRevision: detector,
                       previewWidth: width, previewHeight: height, faces: faces)
    }

    @Test func `cache returns only compatible records`() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = EyeStateCache(directory: directory)
        let signature = EyeStateCache.signature(sourceRevision: "r1")
        let saved = result(faces: [FaceEyeState(id: 0, left: EyeFixture.open, right: EyeFixture.open, yawRadians: 0)])
        try cache.save(saved, for: url, signature: signature)
        #expect(cache.load(for: url, signature: signature) == saved)
        #expect(cache.load(for: url, signature: signature, faceDetectorRevision: 3, previewWidth: 40, previewHeight: 30) == saved)
        #expect(cache.load(for: url, signature: EyeStateCache.signature(sourceRevision: "r2")) == nil)
        #expect(cache.load(for: url, signature: signature, faceDetectorRevision: 4) == nil)
        #expect(cache.load(for: url, signature: signature, previewWidth: 80) == nil)
        let stricter = EyeStateThresholds(version: 3, closedBelow: 0.1, openAtOrAbove: 0.2, minimumEyeWidthPixels: 8, maximumYawRadians: 0.6)
        #expect(cache.load(for: url, signature: EyeStateCache.signature(sourceRevision: "r1", thresholds: stricter)) == nil)
        #expect(cache.load(for: URL(fileURLWithPath: "/tmp/other.ARW"), signature: signature) == nil)
    }

    @Test func `loader analyzes once, then serves the cache`() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = CallCounter()
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)])
        let image = try EyeFixture.image(width: 400, height: 300)
        let sources = EyeStateSources(revision: { _ in "r1" },
                                      preview: { _ in await counter.preview(); return image },
                                      faceEvidence: { _ in await counter.face(); return faces })
        let loader = EyeStateLoader(sources: sources, cache: EyeStateCache(directory: directory))
        #expect(loader.cachedEyeStates(for: url) == nil)
        let first = try await loader.eyeStates(for: url)
        let second = try await loader.eyeStates(for: url)
        #expect(first == second && first.faces.map(\.id) == [0])
        #expect(await counter.previews == 1)
        #expect(loader.cachedEyeStates(for: url) == first)
    }

    @Test func `frames without faces never decode a preview`() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = CallCounter()
        let faces = try EyeFixture.faces(width: 40, height: 30, boxes: [])
        let sources = EyeStateSources(revision: { _ in "r1" },
                                      preview: { _ in await counter.preview(); throw CocoaError(.fileReadUnknown) },
                                      faceEvidence: { _ in faces })
        let result = try await EyeStateLoader(sources: sources, cache: EyeStateCache(directory: directory)).eyeStates(for: url)
        #expect(result.faces.isEmpty)
        #expect(await counter.previews == 0)
    }

    @Test func `a file that changes during analysis is not cached`() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let revision = RevisionBox()
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)])
        let image = try EyeFixture.image(width: 400, height: 300)
        let sources = EyeStateSources(revision: { _ in revision.value },
                                      preview: { _ in revision.set("r2"); return image },
                                      faceEvidence: { _ in faces })
        let loader = EyeStateLoader(sources: sources, cache: EyeStateCache(directory: directory))
        await #expect(throws: EyeStateLoaderError.sourceChanged) { try await loader.eyeStates(for: url) }
        // Look under both revisions: a save under the one analysis started with must also fail this.
        #expect(loader.cachedEyeStates(for: url) == nil)
        revision.set("r1")
        #expect(loader.cachedEyeStates(for: url) == nil)
    }

    @Test func `a record from another face detector revision is not used for ranking`() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let faces = try EyeFixture.faces(width: 400, height: 300, boxes: [CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)],
                                         detectorRevision: FaceEvidenceAnalyzer.detectorRevision + 1)
        let image = try EyeFixture.image(width: 400, height: 300)
        let sources = EyeStateSources(revision: { _ in "r1" }, preview: { _ in image }, faceEvidence: { _ in faces })
        let loader = EyeStateLoader(sources: sources, cache: EyeStateCache(directory: directory))
        _ = try await loader.eyeStates(for: url)
        #expect(loader.cachedEyeStates(for: url) == nil)
    }
}

@Suite("Eye-aware People Ranking")
struct EyeAwarePeopleRankingTests {
    @Test func `closed-eye frames move last and keep their order`() {
        // Baseline by face detail: frame 2, then 0, 3, 1. Frames 1 and 2 have closed eyes.
        let order = EyeAwarePeopleRanking.order(baseline: [2, 0, 3, 1], eyeStates: [.open, .closed, .closed, nil])
        #expect(order == [0, 3, 2, 1])
    }

    @Test func `unknown eyes never move a frame`() {
        #expect(EyeAwarePeopleRanking.order(baseline: [1, 0, 2], eyeStates: [.unknown, nil, .open]) == [1, 0, 2])
    }

    @Test func `all closed, none closed or mismatched input keeps the baseline`() {
        #expect(EyeAwarePeopleRanking.order(baseline: [1, 0], eyeStates: [.closed, .closed]) == [1, 0])
        #expect(EyeAwarePeopleRanking.order(baseline: [1, 0], eyeStates: [.open, .open]) == [1, 0])
        #expect(EyeAwarePeopleRanking.order(baseline: [1, 0], eyeStates: [.closed]) == [1, 0])
        #expect(EyeAwarePeopleRanking.order(baseline: [1, 1], eyeStates: [.closed, .open]) == [1, 1])
    }

    @Test func `frames are reordered with their indices`() {
        let frames = ["a.ARW", "b.ARW", "c.ARW"]
        #expect(EyeAwarePeopleRanking.order(frames, baseline: [1, 0, 2], eyeStates: [.open, .closed, .open]) == ["a.ARW", "c.ARW", "b.ARW"])
        #expect(EyeAwarePeopleRanking.order(frames, baseline: [0, 1], eyeStates: [.open, .closed]) == frames)
    }
}

@Suite("Eye state badge")
struct EyeStateBadgeTests {
    @Test func `badges show the face's combined state`() {
        let open = EyeStateBadge.presentation(for: FaceEyeState(id: 0, left: EyeFixture.open, right: EyeFixture.open, yawRadians: 0))
        #expect(open.symbol == "eye" && open.tint == .open && open.help.contains("0.31"))
        let closed = EyeStateBadge.presentation(for: FaceEyeState(id: 0, left: EyeFixture.closed, right: EyeFixture.open, yawRadians: 0))
        #expect(closed.symbol == "eye.slash" && closed.tint == .closed && closed.help.contains("0.06"))
        let turned = EyeStateBadge.presentation(for: FaceEyeState(id: 0, left: .unknown(.faceTurned), right: .unknown(.faceTurned), yawRadians: 0.9))
        #expect(turned.symbol == "questionmark.circle" && turned.tint == .neutral && turned.help.contains("face turned"))
    }

    @Test func `badge help says which method decided`() {
        let contours = EyeStateBadge.presentation(for: FaceEyeState(id: 0, left: EyeFixture.open, right: EyeFixture.open, yawRadians: 0))
        #expect(contours.help.contains("Eye contours:") && !contours.help.contains("eye model"))
        var judged = FaceEyeState(id: 1, left: EyeFixture.open, right: EyeFixture.open, yawRadians: 0)
        judged.model = EyeModelVerdict(state: .closed, answer: "closed")
        let model = EyeStateBadge.presentation(for: judged)
        #expect(model.symbol == "eye.slash" && model.tint == .closed)
        #expect(model.help.contains("Judged by the eye model") && model.help.contains("0.31"))
        // An unclear model answer leaves the aperture in charge, and the help says so.
        judged.model = EyeModelVerdict(state: .unknown, answer: "maybe")
        let unclear = EyeStateBadge.presentation(for: judged)
        #expect(unclear.tint == .open && !unclear.help.contains("eye model"))
        #expect(EyeStateBadge.presentation(for: nil).tint == .neutral)
    }
}
