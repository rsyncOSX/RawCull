import Foundation
@testable import RawCull
import RawCullCore
import Testing

/// RC-02: reviewed and deferred marks must survive long catalog paths, a deleted burst
/// cache and reindexing, and a failed save must be visible.
@MainActor
@Suite("Burst review mark persistence")
struct BurstReviewMarkPersistenceTests {
    private let catalog = ARWSourceCatalog(
        name: "Catalog", url: URL(fileURLWithPath: "/tmp/marks-\(UUID().uuidString)", isDirectory: true),
    )

    private func directory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCullMarkTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func signature(_ names: String...) -> BurstGroupSignature {
        BurstGroupSignature(memberKeys: names)
    }

    private func snapshot(
        files: [FileItem], catalog: URL? = nil, marks: [BurstReviewStateSnapshot],
    ) -> BurstAnalysisCacheSnapshot {
        var snapshot = makeBurstSnapshot(
            catalog: catalog ?? self.catalog.url, files: files,
            groups: [BurstGroup(id: 0, fileIDs: files.map(\.id))],
            results: [makeCullingBurstResult(groupID: 0, files: files)],
            reviewStateSnapshots: marks,
        )
        snapshot.embeddings = [:]
        snapshot.similarityArtifactSetDigest = BurstAnalysisCache.artifactSetDigest(files: files, artifacts: [:])
        return snapshot
    }

    private func open(
        _ snapshot: BurstAnalysisCacheSnapshot?, files: [FileItem], culling: CullingModel,
    ) async -> RawCullViewModel {
        let viewModel = makeRawCullViewModel(
            similarityService: SuspendingSimilarityService(probe: SimilarityEmbeddingSuspensionProbe()),
            similarityArtifactStore: makeIsolatedSimilarityArtifactStore(),
            burstAnalysisCacheRepository: TestBurstAnalysisCacheRepository(load: { _, _, _, _, _ in snapshot }),
        )
        viewModel.ratings.cullingModel = culling
        viewModel.catalog.selectedSource = catalog
        viewModel.catalog.files = files
        #expect(await viewModel.burstWorkflow.restoreExistingFullCatalogBurstAnalysis())
        return viewModel
    }

    @Test
    func `marks are written with the ratings and read back`() async throws {
        let url = directory().appendingPathComponent("savedfiles.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = CullingModel(saveHandler: { try await WriteSavedFilesJSON.write($0, to: url) })
        model.updateRating(fileName: "A.ARW", rating: 4, in: catalog.url)
        model.updateBurstReviewStates(
            [signature("A.ARW", "B.ARW"): .reviewed, signature("C.ARW", "D.ARW"): .deferred], in: catalog.url,
        )
        model.updateBurstReviewStates([signature("C.ARW", "D.ARW"): .none], in: catalog.url)
        #expect(await model.flushPersistence())

        guard case let .loaded(files) = ReadSavedFilesJSON(savedFilesURL: url).read() else {
            Issue.record("The saved file could not be read")
            return
        }
        let saved = try #require(files.first)
        #expect(saved.burstReviewStates == [.init(signature: signature("A.ARW", "B.ARW"), state: .reviewed)])
        #expect(saved.filerecords?.first?.rating == 4)
    }

    @Test
    func `a mark survives a cache without marks, and removing it survives a cache that has it`() async throws {
        let files = [makeCullingTestFile("A.ARW"), makeCullingTestFile("B.ARW")]
        let culling = CullingModel(saveHandler: { _ in })
        let first = await open(snapshot(files: files, marks: []), files: files, culling: culling)
        first.burstWorkflow.markBurstGroupReviewed(groupID: 0)

        let second = await open(snapshot(files: files, marks: []), files: files, culling: culling)
        #expect(second.burstWorkflow.burstReviewStates == [0: .reviewed])
        #expect(second.burstWorkflow.burstAnalysisResults[0]?.reviewState == .reviewed)
        #expect(!second.burstWorkflow.toggleBurstGroupReviewed(groupID: 0))

        let key = try #require(BurstGroupSignature(files: files, catalog: catalog.url))
        let third = await open(
            snapshot(files: files, marks: [.init(signature: key, state: .reviewed)]), files: files, culling: culling,
        )
        #expect(third.burstWorkflow.burstReviewStates.isEmpty)
    }

    @Test
    func `marks from an earlier version are saved with the ratings when restored`() async throws {
        let files = [makeCullingTestFile("A.ARW"), makeCullingTestFile("B.ARW")]
        let key = try #require(BurstGroupSignature(files: files, catalog: catalog.url))
        let culling = CullingModel(saveHandler: { _ in })
        let cached = snapshot(files: files, marks: [.init(signature: key, state: .deferred)])
        let viewModel = await open(cached, files: files, culling: culling)
        #expect(viewModel.burstWorkflow.burstReviewStates == [0: .deferred])
        #expect(culling.burstReviewStates(in: catalog.url) == [.init(signature: key, state: .deferred)])
    }

    @Test
    func `reindexing saves cached marks before deleting an unusable cache`() async throws {
        let files = [makeCullingTestFile("A.ARW"), makeCullingTestFile("B.ARW")]
        let key = try #require(BurstGroupSignature(files: files, catalog: catalog.url))
        let cached = snapshot(files: files, marks: [.init(signature: key, state: .reviewed)])
        let culling = CullingModel(saveHandler: { _ in })
        var marksAtDeletion: [BurstReviewStateSnapshot]?
        let viewModel = makeRawCullViewModel(burstAnalysisCacheRepository: TestBurstAnalysisCacheRepository(
            migrationLoad: { _ in cached },
            delete: { marksAtDeletion = culling.burstReviewStates(in: $0) },
        ))
        viewModel.ratings.cullingModel = culling
        viewModel.catalog.selectedSource = catalog
        viewModel.catalog.files = files
        await viewModel.burstWorkflow.reindexBurstAnalysis()
        #expect(marksAtDeletion == [.init(signature: key, state: .reviewed)])
    }

    @Test
    func `a long catalog path can be cached`() async {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = BurstAnalysisCache(cacheDirectory: root)
        let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "mappe/", count: 60), isDirectory: true)
        let files = [makeCullingTestFile("A.ARW"), makeCullingTestFile("B.ARW")]
        #expect(await cache.save(snapshot(files: files, catalog: long, marks: []), catalog: long))
        #expect(await cache.loadMigrationCandidate(catalog: long)?.catalogPath == long.path)
        await cache.delete(catalog: long)
        #expect(await cache.loadMigrationCandidate(catalog: long) == nil)
    }

    @Test
    func `a snapshot with an earlier file name is read, then replaced`() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = BurstAnalysisCache(cacheDirectory: root)
        let files = [makeCullingTestFile("A.ARW"), makeCullingTestFile("B.ARW")]
        let saved = snapshot(files: files, marks: [])
        #expect(await cache.save(saved, catalog: catalog.url))
        let current = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let name = Data(catalog.url.path.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        try FileManager.default.moveItem(at: current, to: root.appendingPathComponent("\(name).json"))

        #expect(await cache.loadMigrationCandidate(catalog: catalog.url) != nil)
        #expect(await cache.save(saved, catalog: catalog.url))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [current.lastPathComponent])
    }

    @Test(arguments: [true, false])
    func `deleting the cache first saves marks of catalogs not opened since`(canSave: Bool) async {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = BurstAnalysisCache(cacheDirectory: root)
        let files = [makeCullingTestFile("A.ARW"), makeCullingTestFile("B.ARW")]
        let mark = BurstReviewStateSnapshot(signature: signature("A.ARW", "B.ARW"), state: .reviewed)
        #expect(await cache.save(snapshot(files: files, marks: [mark]), catalog: catalog.url))
        let culling = CullingModel(saveHandler: { _ in
            if !canSave { throw CocoaError(.fileWriteOutOfSpace) }
        })

        #expect(await culling.importBurstReviewStates(from: cache) == canSave)
        #expect(culling.burstReviewStates(in: catalog.url) == [mark])
        #expect((culling.persistenceError == nil) == canSave)
    }
}
