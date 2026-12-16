//
//  BurstRankingRefreshTests.swift
//  RawCullTests
//

import CoreGraphics
import Foundation
import PhotoAnalysisKit
@testable import RawCull
import RawCullCore
import Testing

/// Re-score in the grid must also reach the bursts that are already analysed.
@MainActor
struct BurstRankingRefreshTests {
    @Test
    func `re-scoring the catalog ranks its bursts again and saves them`() async throws {
        let repository = CoordinatorCacheRepository()
        let (viewModel, files) = try makeAnalysedCatalog(repository: repository)
        let workflow = viewModel.burstWorkflow
        viewModel.selection.selectedFileIDs = []
        let stale = workflow.burstAnalysisResults

        await viewModel.catalogController.calibrateAndScoreCurrentCatalog()

        let scores = viewModel.sharpnessModel.scores
        #expect(scores.count == files.count)
        #expect(workflow.burstAnalysisResults != stale)
        for result in workflow.burstAnalysisResults.values {
            let best = try #require(result.candidates.compactMap { scores[$0.fileID] }.max())
            for candidate in result.candidates {
                let score = try #require(scores[candidate.fileID])
                #expect(abs(candidate.sharpnessComponent - score / best) < 0.001)
            }
        }
        #expect(workflow.burstAnalysisResults[2]?.reviewState == .reviewed)
        #expect(repository.savedSnapshots.last?.sharpnessScores == scores)
    }

    @Test
    func `re-scoring some photos leaves the other bursts and the cache alone`() async throws {
        let repository = CoordinatorCacheRepository()
        let (viewModel, files) = try makeAnalysedCatalog(repository: repository)
        let workflow = viewModel.burstWorkflow
        let stale = workflow.burstAnalysisResults
        // All of the first burst, half of the second.
        viewModel.selection.selectedFileIDs = Set(files.prefix(3).map(\.id))

        await viewModel.catalogController.calibrateAndScoreCurrentCatalog()

        #expect(viewModel.sharpnessModel.scores.count == 3)
        #expect(workflow.burstAnalysisResults[1] != stale[1])
        #expect(workflow.burstAnalysisResults[2] == stale[2])
        #expect(repository.savedSnapshots.isEmpty)
    }

    /// Two analysed bursts of two photos, ranked with scores that no longer apply.
    private func makeAnalysedCatalog(
        repository: CoordinatorCacheRepository,
    ) throws -> (RawCullViewModel, [FileItem]) {
        let image = try #require(makeStripes())
        let adapter = RawCullPhotoAnalysisAdapter(inputLoaderOverride: { file, _, _ in
            PhotoAnalysisInput(image: image, iso: file.iso, normalizedAFPoint: file.normalizedAFPoint)
        })
        let viewModel = makeRawCullViewModel(
            burstAnalysisCacheRepository: repository,
            sharpnessModel: SharpnessScoringModel(analysisAdapterOverride: adapter),
        )
        let root = URL(fileURLWithPath: "/tmp/catalog-\(UUID().uuidString)")
        let files = (0 ..< 4).map { index in
            FileItem(
                url: root.appendingPathComponent("R\(index).ARW"), name: "R\(index).ARW", size: 1,
                dateModified: Date(timeIntervalSince1970: Double(index)), exifData: nil,
                afFocusNormalized: CGPoint(x: 0.5, y: 0.5),
            )
        }
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "Catalog", url: root)
        viewModel.catalog.files = files
        viewModel.catalog.filteredFiles = files
        viewModel.ratings.cullingModel = CullingModel(saveDelayNanoseconds: 0, saveHandler: { _ in })

        let groups = [
            BurstGroup(id: 1, fileIDs: files.prefix(2).map(\.id)),
            BurstGroup(id: 2, fileIDs: files.suffix(2).map(\.id))
        ]
        viewModel.similarityModel.burstGrouping.burstGroups = groups
        let workflow = viewModel.burstWorkflow
        workflow.completedBurstAnalysisContext = CompletedBurstAnalysisContext(
            catalog: root,
            orderedFileIDs: files.map(\.id),
            orderedFilePaths: files.map(\.url.path),
            similaritySignature: viewModel.currentBurstSimilaritySignature,
            generation: viewModel.burstAnalysisGeneration,
        )
        let rankings = SharpnessScoringModel.rankBursts(
            groups: groups,
            filesByID: Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) }),
            scores: Dictionary(uniqueKeysWithValues: zip(files.map(\.id), [0.1, 1, 0.1, 1])),
            saliencyInfo: [:], boundaryEvidence: [], reviewStates: [2: .reviewed],
        )
        workflow.burstReviewSession.applyAnalysis(rankings: rankings, restoredReviewStates: [2: .reviewed])
        return (viewModel, files)
    }
}

private nonisolated func makeStripes() -> CGImage? {
    guard let context = CGContext(
        data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue,
    ) else { return nil }
    for x in stride(from: 0, to: 400, by: 4) {
        context.setFillColor(gray: x % 8 == 0 ? 0.9 : 0.1, alpha: 1)
        context.fill(CGRect(x: x, y: 0, width: 4, height: 300))
    }
    return context.makeImage()
}
