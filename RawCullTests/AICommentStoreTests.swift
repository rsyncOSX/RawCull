import Foundation
@testable import RawCull
import Testing

@MainActor
@Suite("Saved AI comments")
struct AICommentStoreTests {
    private let store = AICommentStore(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("AICommentStoreTests-\(UUID().uuidString)"),
    )
    private let catalog = URL(fileURLWithPath: "/tmp/AICommentCatalog", isDirectory: true)
    private let other = URL(fileURLWithPath: "/tmp/OtherCatalog", isDirectory: true)

    private func entry(_ name: String, in catalog: URL) -> AIAssessmentEntry {
        let id = UUID(), run = UUID()
        let photo = MCPPhotoAssessmentResult.Photo(
            photoId: name, assessedImage: .init(width: 1616, height: 1080),
            findings: ["composition": .init(score: 4, evidence: "bird left of center"), "exposure": .init(score: nil, evidence: nil)],
            sourceRank: 1,
        )
        return AIAssessmentEntry(
            request: .init(id: id, catalogID: run, sourceJobID: run, target: .burst("\(run):3"), rubric: BurstBatchAssessment.rubric),
            requestedAt: .now, catalogName: "Test", burstNumber: 3, burstConfidence: "low",
            result: .init(requestId: id, sourceJobId: run, model: "fake", assessedCount: 1, failedCount: 0, photos: [photo]),
            // A date with fractions of a second must come back exactly, or the photo would look changed.
            frames: [.init(id: name, source: .init(relativePath: name, size: 42, modified: Date(timeIntervalSince1970: 1_765_432_109.123_456_7)),
                           rank: 1, outcome: photo)],
            recommendation: name, alternate: nil, sessionCatalog: catalog,
        )
    }

    private func removeStore() {
        try? FileManager.default.removeItem(at: store.directory)
    }

    @Test func `comments come back unchanged after a relaunch`() async {
        defer { removeStore() }
        let first = entry("a.ARW", in: catalog), second = entry("b.ARW", in: catalog)
        let navigation = AIAssessmentNavigation(store: store)
        await navigation.openCatalog(catalog)
        navigation.appendSessionEntry(first)
        navigation.appendSessionEntry(second)
        await navigation.finishSaving()

        let relaunched = AIAssessmentNavigation(store: store)
        await relaunched.openCatalog(catalog)
        #expect(relaunched.sessionEntries == [first, second])
        #expect(relaunched.sessionCatalog(for: first.request) == catalog)
    }

    @Test func `each catalog shows its own comments`() async {
        defer { removeStore() }
        let mine = entry("a.ARW", in: catalog), late = entry("b.ARW", in: catalog)
        let navigation = AIAssessmentNavigation(store: store)
        await navigation.openCatalog(catalog)
        navigation.appendSessionEntry(mine)
        navigation.openFromBurstList(mine.id)
        await navigation.openCatalog(other)
        #expect(navigation.sessionEntries.isEmpty)
        #expect(navigation.presentedID == nil)
        // The burst that was being assessed when the catalog changed.
        navigation.appendSessionEntry(late)
        #expect(navigation.sessionEntries.isEmpty)
        await navigation.openCatalog(catalog)
        #expect(navigation.sessionEntries == [mine, late])
    }

    @Test func `a new run deletes only its own catalog's comments`() async {
        defer { removeStore() }
        let kept = entry("a.ARW", in: other)
        await store.save([kept], for: other)
        await store.save([entry("b.ARW", in: catalog)], for: catalog)
        let navigation = AIAssessmentNavigation(store: store)
        await navigation.openCatalog(catalog)
        navigation.clearSessionEntries(for: catalog)
        await navigation.finishSaving()
        #expect(navigation.sessionEntries.isEmpty)
        #expect(await store.load(for: catalog).isEmpty)
        #expect(await store.load(for: other) == [kept])
    }

    @Test func `clearing the cache deletes the comments of every catalog`() async throws {
        defer { removeStore() }
        await store.save([entry("a.ARW", in: other)], for: other)
        let navigation = AIAssessmentNavigation(store: store)
        await navigation.openCatalog(catalog)
        // Its save may still be waiting when the cache is cleared.
        navigation.appendSessionEntry(entry("b.ARW", in: catalog))
        try await navigation.clearAllSessionEntries()
        #expect(navigation.sessionEntries.isEmpty)
        #expect(await navigation.savedResultsSize() == 0)
        #expect(await store.load(for: catalog).isEmpty)
        #expect(await store.load(for: other).isEmpty)
        // Clearing an empty cache is not an error, and saving works again afterwards.
        try await navigation.clearAllSessionEntries()
        navigation.appendSessionEntry(entry("c.ARW", in: catalog))
        await navigation.finishSaving()
        #expect(await store.load(for: catalog).count == 1)
    }

    @Test func `photo analysis caches are measured and deleted together`() async throws {
        defer { removeStore() }
        let folders = ["soft", "faces", "eyes"].map { store.directory.appendingPathComponent($0) }
        for folder in folders.dropLast() {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 5000).write(to: folder.appendingPathComponent("record.json"))
        }
        let caches = PhotoAnalysisCaches(directories: folders)
        #expect(await caches.usage() >= 10000)
        try await caches.clear()
        #expect(await caches.usage() == 0)
        #expect(Set(PhotoAnalysisCaches().directories.map(\.lastPathComponent)) == ["SoftFrames", "FaceEvidence", "EyeState"])
    }

    @Test func `a damaged file is ignored and can be replaced`() async throws {
        defer { removeStore() }
        let saved = entry("a.ARW", in: catalog)
        await store.save([saved], for: catalog)
        let file = try #require(FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil).first)
        try Data("{".utf8).write(to: file)
        #expect(await store.load(for: catalog).isEmpty)
        await store.save([saved], for: catalog)
        #expect(await store.load(for: catalog) == [saved])
    }
}
