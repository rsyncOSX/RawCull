//
//  SharpnessScoringTests.swift
//  RawCullVerifyTests
//

import CoreGraphics
import Foundation
import PhotoAnalysisKit
@testable import RawCull
import RawCullCore
import Testing

struct SharpnessScoringTests {
    @Test(.tags(.smoke))
    func `burst relative score compares only with frames of the same burst`() {
        let a1 = UUID(), a2 = UUID(), b1 = UUID(), b2 = UUID(), single = UUID(), unscored = UUID()
        let scores: [UUID: Float] = [a1: 0.2, a2: 0.1, b1: 0.9, b2: 0.45, single: 0.3]
        let lookup = [a1: 1, a2: 1, b1: 2, b2: 2, single: 3, unscored: 1]

        // The best soft frame of a soft burst is still its burst's best.
        #expect(SharpnessScoringModel.burstRelativeScore(for: a1, scores: scores, burstGroupLookup: lookup) == 1)
        #expect(SharpnessScoringModel.burstRelativeScore(for: a2, scores: scores, burstGroupLookup: lookup) == 0.5)
        #expect(SharpnessScoringModel.burstRelativeScore(for: b2, scores: scores, burstGroupLookup: lookup) == 0.5)
        // Nothing to compare against.
        #expect(SharpnessScoringModel.burstRelativeScore(for: single, scores: scores, burstGroupLookup: lookup) == nil)
        #expect(SharpnessScoringModel.burstRelativeScore(for: unscored, scores: scores, burstGroupLookup: lookup) == nil)
        #expect(SharpnessScoringModel.burstRelativeScore(for: a1, scores: scores, burstGroupLookup: [:]) == nil)
    }

    @Test(.tags(.smoke))
    func `ranking score is the focus ratio and featureless subjects rank as zero`() {
        func breakdown(focusRatio: Float?) -> PhotoAnalysisKit.SharpnessBreakdown {
            PhotoAnalysisKit.SharpnessBreakdown(
                finalScore: 0.9, globalScore: 0.9, subjectScore: nil, afPointScore: nil,
                blurGateSigma: 0.03, subjectLabel: nil, subjectConfidence: nil, focusFailureKind: .none,
                focusRatio: focusRatio,
            )
        }
        #expect(RawCullPhotoAnalysisAdapter.rankingScore(for: breakdown(focusRatio: 0.42)) == 0.42)
        #expect(RawCullPhotoAnalysisAdapter.rankingScore(for: breakdown(focusRatio: nil)) == 0)
        #expect(RawCullPhotoAnalysisAdapter.rankingScore(for: breakdown(focusRatio: .nan)) == 0)
        #expect(RawCullPhotoAnalysisAdapter.rankingScore(for: nil) == nil)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `sharpness label maps threshold boundaries`() {
        #expect(SharpnessLabel(score: 0.85, maxScore: 1.0) == .sharp)
        #expect(SharpnessLabel(score: 0.65, maxScore: 1.0) == .good)
        #expect(SharpnessLabel(score: 0.35, maxScore: 1.0) == .check)
        #expect(SharpnessLabel(score: 0.349, maxScore: 1.0) == .soft)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `sharpness label clamps and handles invalid denominator`() {
        #expect(SharpnessLabel(score: 1.4, maxScore: 1.0) == .sharp)
        #expect(SharpnessLabel(score: 0.5, maxScore: 0.0) == .soft)
        #expect(SharpnessLabel(score: 0.5, maxScore: .nan) == .soft)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `auto photo type preserves current focus config`() {
        let model = SharpnessScoringModel()
        model.photoType = .auto

        #expect(model.effectiveFocusConfig == model.focusMaskModel.config)
        #expect(model.focusMaskModel.config == .birdsInFlight)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `photo type presets map to expected scoring emphasis`() {
        let base = FocusDetectorConfig.birdsInFlight
        let wildlife = SharpnessPhotoType.birdsWildlife.packagePreset.applying(to: base)
        let portrait = SharpnessPhotoType.portrait.packagePreset.applying(to: base)
        let landscape = SharpnessPhotoType.landscape.packagePreset.applying(to: base)
        let action = SharpnessPhotoType.generalAction.packagePreset.applying(to: base)

        #expect(wildlife.afRegionRadius == 0.06)
        #expect(wildlife.explicitSalientWeightOverride == 0.85)
        #expect(wildlife.subjectSizeFactor == 0.05)
        #expect(wildlife.isolateMaskToSubject)

        #expect(portrait.explicitSalientWeightOverride == 0.80)
        #expect(portrait.silhouettePenaltyStrength < wildlife.silhouettePenaltyStrength)
        #expect(portrait.afRegionRadius > wildlife.afRegionRadius)
        #expect(portrait.isolateMaskToSubject)

        #expect(landscape.explicitSalientWeightOverride == 0.35)
        #expect(landscape.subjectSizeFactor == 0.0)
        #expect(landscape.afRegionRadius == 0.0)
        #expect(!landscape.isolateMaskToSubject)

        #expect(action.explicitSalientWeightOverride == 0.65)
        #expect(action.afRegionRadius > wildlife.afRegionRadius)
        #expect(action.afRegionRadius < portrait.afRegionRadius)
        #expect(action.isolateMaskToSubject)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `scoring quality maps to compute cost and precision config`() {
        let model = SharpnessScoringModel()
        model.thumbnailMaxPixelSize = 512

        model.scoringQuality = .fast
        #expect(model.effectiveThumbnailMaxPixelSize == 512)
        #expect(model.effectiveFocusConfig.fineDetailBlendWeight == 0)

        model.scoringQuality = .balanced
        #expect(model.effectiveThumbnailMaxPixelSize == 768)
        #expect(model.effectiveFocusConfig.fineDetailBlendWeight == 0.25)

        model.scoringQuality = .highPrecision
        model.thumbnailMaxPixelSize = 0
        #expect(model.effectiveThumbnailMaxPixelSize == 2048)
        #expect(model.effectiveFocusConfig.fineDetailBlendWeight == 0.45)
        #expect(model.effectiveFocusConfig.enableSubjectClassification)

        model.thumbnailMaxPixelSize = 512
        #expect(model.effectiveThumbnailMaxPixelSize == 1024)

        model.thumbnailMaxPixelSize = 1536
        #expect(model.effectiveThumbnailMaxPixelSize == 1536)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `scoring signature uses package analysis descriptor`() throws {
        let model = SharpnessScoringModel()
        model.photoType = .portrait
        model.scoringQuality = .balanced
        model.scoringSource = .rawDemosaic
        model.thumbnailMaxPixelSize = 1536

        let signature = model.scoringSignature
        let descriptor = try #require(signature.analysisDescriptor)

        #expect(
            descriptor
                == PhotoAnalyzer.sharpnessDescriptor(
                    for: model.effectiveFocusConfig,
                ),
        )
        #expect(signature.scoringSource == .rawDemosaic)
        #expect(signature.thumbnailMaxPixelSize == 1536)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `legacy scoring signature decodes as stale`() throws {
        let legacy = """
        {
          "algorithmVersion": 4,
          "isoScalingPolicyVersion": 1,
          "apertureHintPolicyVersion": 1,
          "scoringPhotoType": "auto",
          "scoringQuality": "fast",
          "scoringSource": "embeddedPreview",
          "thumbnailMaxPixelSize": 512,
          "preBlurRadius": 1.92,
          "borderInsetFraction": 0.04,
          "salientWeight": 0.75,
          "subjectSizeFactor": 0.1,
          "silhouettePenaltyStrength": 0.55,
          "afRegionRadius": 0.12,
          "fineDetailBlendWeight": 0.0,
          "stableScoringEnergyMultiplier": 7.62
        }
        """

        let decoded = try JSONDecoder().decode(
            SharpnessScoringSignature.self,
            from: Data(legacy.utf8),
        )
        let current = SharpnessScoringModel().scoringSignature

        #expect(decoded.analysisDescriptor == nil)
        #expect(decoded.scoringSource == .embeddedPreview)
        #expect(decoded.thumbnailMaxPixelSize == 512)
        #expect(decoded != current)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `sharpness sort orders frames within bursts and keeps burst positions`() {
        let model = SharpnessScoringModel()
        let files = (0 ..< 6).map { _ in makeSharpnessTestFile() }
        // Burst 1: files 0, 1, 2. Single: file 3. Burst 2: files 4, 5.
        let lookup = [files[0].id: 1, files[1].id: 1, files[2].id: 1, files[4].id: 2, files[5].id: 2]
        model.scores = [
            files[0].id: 0.2, files[2].id: 0.6,
            files[3].id: 0.99,
            files[4].id: 0.3, files[5].id: 0.3,
        ]
        // Unscored file 1 goes last in its burst; the tie in burst 2 keeps catalog order;
        // the high single score does not jump ahead of burst 1.
        #expect(model.sortedBySharpness(files, burstGroupLookup: lookup).map(\.id) == [
            files[2].id, files[0].id, files[1].id, files[3].id, files[4].id, files[5].id
        ])
        // Without grouping, the whole list is one burst.
        #expect(model.sortedBySharpness(files).map(\.id) == [
            files[3].id, files[2].id, files[4].id, files[5].id, files[0].id, files[1].id
        ])
    }

    @Test(.tags(.smoke))
    @MainActor
    func `best-of-burst-first sort puts each burst's sharpest frame on top`() {
        let model = SharpnessScoringModel()
        let files = (0 ..< 7).map { _ in makeSharpnessTestFile() }
        // Burst 1: files 0, 1, 2. Single: file 3. Burst 2: files 4, 5. Unscored: file 6 (burst 2).
        let lookup = [
            files[0].id: 1, files[1].id: 1, files[2].id: 1,
            files[4].id: 2, files[5].id: 2, files[6].id: 2,
        ]
        model.scores = [
            files[0].id: 0.2, files[1].id: 0.9, files[2].id: 0.6,
            files[3].id: 0.99,
            files[4].id: 0.3, files[5].id: 0.4,
        ]
        #expect(model.sharpnessSortMode == .bestOfBurstFirst)
        // Rank 0 of each burst (in burst order), then rank 1, then rank 2,
        // then singles, then unscored frames.
        #expect(model.sortedForCatalog(files, burstGroupLookup: lookup).map(\.id) == [
            files[1].id, files[5].id,
            files[2].id, files[4].id,
            files[0].id,
            files[3].id,
            files[6].id,
        ])
        model.sharpnessSortMode = .withinBurst
        #expect(model.sortedForCatalog(files, burstGroupLookup: lookup).map(\.id) == [
            files[1].id, files[2].id, files[0].id, files[3].id, files[5].id, files[4].id, files[6].id,
        ])
    }

    @Test(.tags(.smoke))
    @MainActor
    func `sharpness sort sections mark where each burst or rank tier starts`() {
        let model = SharpnessScoringModel()
        let files = (0 ..< 7).map { _ in makeSharpnessTestFile() }
        let lookup = [
            files[0].id: 1, files[1].id: 1, files[2].id: 1,
            files[4].id: 2, files[5].id: 2, files[6].id: 2,
        ]
        model.scores = [
            files[0].id: 0.2, files[1].id: 0.9, files[2].id: 0.6,
            files[3].id: 0.99,
            files[4].id: 0.3, files[5].id: 0.4,
        ]
        func sections(_ mode: SharpnessSortMode) -> [SharpnessSortSection] {
            model.sharpnessSortMode = mode
            return SharpnessSortSections.sections(
                for: model.sortedForCatalog(files, burstGroupLookup: lookup),
                mode: mode, scores: model.scores, burstGroupLookup: lookup,
            )
        }

        let best = sections(.bestOfBurstFirst)
        #expect(best.map(\.kind) == [.rank(0), .rank(1), .rank(2), .singles, .unscored])
        #expect(best.map(\.files.count) == [2, 2, 1, 1, 1])
        #expect(SharpnessSortSections.title(for: best[0], burstNumber: { $0 }) == "Sharpest frame of each burst")

        let within = sections(.withinBurst)
        #expect(within.map(\.kind) == [.burst(groupID: 1), .singles, .burst(groupID: 2)])
        #expect(within.map(\.files.count) == [3, 1, 3])
        #expect(SharpnessSortSections.title(for: within[2], burstNumber: { $0 + 10 }) == "Burst 12")

        // No burst grouping: nothing to mark.
        #expect(SharpnessSortSections.sections(
            for: files, mode: .withinBurst, scores: model.scores, burstGroupLookup: [:],
        ).isEmpty)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `restored scores enable sharpness sorting`() {
        let model = SharpnessScoringModel()
        let file = makeSharpnessTestFile()
        model.applyPreloadedScores([file], preloadedScores: [file.id: 0.8, UUID(): 0.9], preloadedSaliency: [:])
        #expect(model.scores == [file.id: 0.8])
        #expect(model.sortBySharpness)
        model.cancelScoring()
        #expect(model.scores.isEmpty)
        #expect(!model.sortBySharpness)
    }

    @Test(.tags(.smoke))
    func `burst ranking normalises sharpness by each burst's own best frame`() {
        let soft = (0 ..< 2).map { _ in makeSharpnessTestFile() }
        let sharp = (0 ..< 2).map { _ in makeSharpnessTestFile() }
        let groups = [
            BurstGroup(id: 1, fileIDs: soft.map(\.id)),
            BurstGroup(id: 2, fileIDs: sharp.map(\.id))
        ]
        let scores: [UUID: Float] = [soft[0].id: 0.1, soft[1].id: 0.2, sharp[0].id: 0.9, sharp[1].id: 0.6]
        let results = SharpnessScoringModel.rankBursts(
            groups: groups,
            filesByID: Dictionary(uniqueKeysWithValues: (soft + sharp).map { ($0.id, $0) }),
            scores: scores, saliencyInfo: [:], boundaryEvidence: [],
        )
        #expect(results.map(\.recommendedFileID) == [soft[1].id, sharp[0].id])
        // A soft scene's best frame gets the same sharpness component as a sharp scene's.
        let softBest = results[0].candidates.first { $0.fileID == soft[1].id }?.sharpnessComponent
        let sharpBest = results[1].candidates.first { $0.fileID == sharp[0].id }?.sharpnessComponent
        #expect(softBest == 1)
        #expect(sharpBest == 1)
    }

    @Test(.tags(.smoke))
    @MainActor
    func `batch scoring ranks a sharp AF subject above a sharp background`() async throws {
        let sharpCenter = try #require(makeAFDetailTestImage(sharpCenter: true))
        let sharpBackground = try #require(makeAFDetailTestImage(sharpCenter: false))
        let focused = makeSharpnessTestFile(afPoint: CGPoint(x: 0.5, y: 0.5))
        let background = makeSharpnessTestFile(afPoint: CGPoint(x: 0.5, y: 0.5))
        let adapter = RawCullPhotoAnalysisAdapter(inputLoaderOverride: { file, _, _ in
            PhotoAnalysisInput(
                image: file.url == background.url ? sharpBackground : sharpCenter,
                iso: file.iso, normalizedAFPoint: file.normalizedAFPoint,
            )
        })
        let model = SharpnessScoringModel(analysisAdapterOverride: adapter)
        await model.scoreFiles([background, focused])
        let focusedScore = try #require(model.scores[focused.id])
        let backgroundScore = try #require(model.scores[background.id])
        #expect(focusedScore > 0)
        #expect(backgroundScore == 0, "A textureless AF neighbourhood has no measurable focus")
        #expect(model.sortedBySharpness([background, focused]).first?.id == focused.id)
        #expect(model.breakdowns[focused.id]?.focusRatio == focusedScore)
    }

    @Test(.tags(.threadSafety), .timeLimit(.minutes(1)))
    @MainActor
    func `concurrent scoreFiles call awaits in flight scoring`() async throws {
        let gate = SharpnessScoringGate()
        let completion = SharpnessScoringCompletionProbe()
        let image = try #require(makeSharpnessTestImage())
        let adapter = RawCullPhotoAnalysisAdapter(
            inputLoaderOverride: { file, _, _ in
                await gate.markStarted()
                await gate.waitUntilReleased()
                return PhotoAnalysisInput(
                    image: image,
                    iso: file.iso,
                    aperture: file.aperture,
                    normalizedAFPoint: file.normalizedAFPoint,
                )
            },
        )
        let model = SharpnessScoringModel(analysisAdapterOverride: adapter)
        let files = [makeSharpnessTestFile()]

        let first = Task { await model.scoreFiles(files) }
        try await gate.waitForStartedCount(1)

        let second = Task {
            await model.scoreFiles(files)
            await completion.markCompleted(
                sortBySharpness: model.sortBySharpness,
                scoringTotal: model.scoringTotal,
            )
        }

        try await Task.sleep(for: .milliseconds(50))
        #expect(await completion.isCompleted == false)

        await gate.release()
        await first.value
        await second.value

        #expect(await completion.isCompleted)
        #expect(await completion.completedAfterSort)
        #expect(await completion.completedAfterProgressReset)
        #expect(model.scores[files[0].id] != nil)
        #expect(model.breakdowns[files[0].id] != nil)
        #expect(model.sortBySharpness)
        #expect(model.scoringProgress == 0)
        #expect(model.scoringTotal == 0)
    }
}

// MARK: - Numeric helper unit tests

private func makeSharpnessTestFile(afPoint: CGPoint? = nil) -> FileItem {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("rawcull-sharpness-\(UUID().uuidString)")
        .appendingPathExtension("arw")

    return FileItem(
        url: url,
        name: url.lastPathComponent,
        size: 1,
        dateModified: Date(),
        exifData: nil,
        afFocusNormalized: afPoint,
    )
}

private func makeSharpnessTestImage(size: Int = 128) -> CGImage? {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: nil,
              width: size,
              height: size,
              bitsPerComponent: 8,
              bytesPerRow: size * 4,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
          )
    else { return nil }

    context.setFillColor(gray: 0.08, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    context.setFillColor(gray: 0.92, alpha: 1)
    let tile = 8
    for y in stride(from: 0, to: size, by: tile) {
        for x in stride(from: 0, to: size, by: tile)
            where (x / tile + y / tile).isMultiple(of: 2) {
            context.fill(CGRect(x: x, y: y, width: tile, height: tile))
        }
    }
    return context.makeImage()
}

private actor SharpnessScoringGate {
    private var startedCount = 0
    private var released = false
    private var startedWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        startedCount += 1
        var remainingWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
        for waiter in startedWaiters {
            if startedCount >= waiter.0 {
                waiter.1.resume()
            } else {
                remainingWaiters.append(waiter)
            }
        }
        startedWaiters = remainingWaiters
    }

    func waitForStartedCount(_ count: Int) async throws {
        if startedCount >= count {
            return
        }
        await withCheckedContinuation { continuation in
            startedWaiters.append((count, continuation))
        }
    }

    func waitUntilReleased() async {
        if released {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

private actor SharpnessScoringCompletionProbe {
    private var completed = false
    private var observedSortBySharpness = false
    private var observedScoringTotal = Int.max

    var isCompleted: Bool {
        completed
    }

    var completedAfterSort: Bool {
        observedSortBySharpness
    }

    var completedAfterProgressReset: Bool {
        observedScoringTotal == 0
    }

    func markCompleted(sortBySharpness: Bool, scoringTotal: Int) {
        completed = true
        observedSortBySharpness = sortBySharpness
        observedScoringTotal = scoringTotal
    }
}

private func makeAFDetailTestImage(sharpCenter: Bool) -> CGImage? {
    let size = 512
    guard let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    ) else { return nil }
    context.setFillColor(gray: 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    let center = CGRect(x: 192, y: 192, width: 128, height: 128)
    for y in stride(from: 0, to: size, by: 4) {
        for x in stride(from: 0, to: size, by: 4) {
            guard center.contains(CGPoint(x: x, y: y)) == sharpCenter else { continue }
            context.setFillColor(gray: (x / 4 + y / 4).isMultiple(of: 2) ? 0.08 : 0.92, alpha: 1)
            context.fill(CGRect(x: x, y: y, width: 4, height: 4))
        }
    }
    return context.makeImage()
}
