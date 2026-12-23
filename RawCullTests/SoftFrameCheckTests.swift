//
//  SoftFrameCheckTests.swift
//  RawCullTests
//

import CoreGraphics
import Foundation
@testable import RawCull
import RawCullCore
import Testing

@MainActor
@Suite("Soft-frame check", .tags(.smoke))
struct SoftFrameCheckTests {
    private let folder: URL

    init() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("SoftFrameCheck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test func `a checked burst points out the soft frame`() async throws {
        let burst = try makeBurst(["sharp", "soft", "sharp"])
        let check = makeCheck()
        #expect(check.frames(in: burst).isEmpty)
        await run(check, [burst])
        #expect(check.phase == .finished)
        #expect(check.completedPhotos == 3)
        #expect(check.isChecked(burst))
        let frames = check.frames(in: burst)
        #expect(frames[burst[0].id] == .init(burstRelative: 1, region: .outline, landing: .onSubject))
        #expect(frames[burst[1].id]?.label == .possiblySoft)
    }

    @Test func `the highlighted mark takes the thumbnail's one place`() {
        let marks = BurstFrameMarks(isPossiblySoft: true, isFocusOffSubject: true)
        #expect(marks.shownMark(highlighting: nil) == .possiblySoft)
        #expect(marks.shownMark(highlighting: .offSubject) == .offSubject)
        #expect(marks.shownMark(highlighting: .noSubject) == .possiblySoft)
        #expect(BurstFrameMarks().shownMark(highlighting: .offSubject) == nil)
    }

    @Test func `the burst list says which bursts are checked`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let check = makeCheck()
        #expect(BurstSoftFrames(burst: burst, check: check).listSummary == nil)
        await run(check, [burst])
        let marked = try #require(BurstSoftFrames(burst: burst, check: check).listSummary)
        #expect(marked.text == "1 possibly soft")
        #expect(marked.hasMarks)

        let sharp = try makeBurst(["sharp", "sharp"])
        await run(check, [sharp])
        let clean = try #require(BurstSoftFrames(burst: sharp, check: check).listSummary)
        #expect(clean.text == "Soft frames checked")
        #expect(!clean.hasMarks)
    }

    @Test func `a burst that is soft throughout is marked by its heads`() async throws {
        let burst = try makeBurst(["soft", "soft"])
        let withoutHeads = makeCheck()
        await run(withoutHeads, [burst])
        #expect(withoutHeads.frames(in: burst).values.allSatisfy { $0.label == .sharp }, "Compared with each other only")

        let heads = makeAccess(model: "sam3-heads", head: { _ in makeOutline() })
        let check = makeCheck(heads)
        await run(check, [burst])
        #expect(check.frames(in: burst).values.allSatisfy { $0.label == .possiblySoft })
        #expect(check.possiblySoftCounts == (2, 1))
        let evidence = try #require(BurstSoftFrames(burst: burst, check: check).evidence(for: burst[0].id))
        #expect(evidence.text.contains("in the head"))

        let restored = makeCheck(heads)
        await restored.restore(burst)
        #expect(restored.frames(in: burst) == check.frames(in: burst), "The head score is saved")
    }

    @Test func `a photo without an animal says so`() async throws {
        let burst = try makeBurst(["sharp", "sharp"])
        let check = makeCheck(makeAccess { $0 == burst[0].url ? nil : makeOutline() })
        await run(check, [burst])
        let softFrames = BurstSoftFrames(burst: burst, check: check)
        #expect(burst.map { softFrames.hasNoSubject($0.id) } == [true, false])
        #expect(softFrames.possiblySoftCount == 0)
        #expect(softFrames.evidence(for: burst[0].id)?.text.contains("No subject") == true)
        #expect(check.label(for: burst[0].id, burstRelative: 1) == .noSubject)
    }

    @Test func `checking leaves the catalog scores alone`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let model = SharpnessScoringModel()
        let access = makeAccess()
        model.restoreScores([burst[0].id: 0.4, burst[1].id: 0.6], saliency: [:], signature: model.scoringSignature)
        let scores = model.scores, signature = model.scoresSignature, revision = model.scoreRevision
        let check = makeCheck(access)
        await run(check, [burst])
        #expect(check.isChecked(burst))
        #expect(model.scores == scores)
        #expect(model.scoresSignature == signature)
        #expect(model.scoreRevision == revision)
    }

    @Test func `cancelling keeps finished bursts and the next run measures only the rest`() async throws {
        let first = try makeBurst(["sharp", "soft"]), second = try makeBurst(["sharp", "soft"])
        let measured = Recorder()
        let lease = CombinedReviewLease()
        // Holds the first run in the second burst until it is cancelled.
        let check = makeCheck(makeAccess { url in
            measured.add(url)
            if url == second[1].url, measured.count(url) == 1 {
                try await Task.sleep(for: .seconds(60))
            }
            return makeOutline()
        }, lease: lease)
        check.start([first, second]) { true }
        while measured.count(second[1].url) == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(lease.isHeld)
        check.cancel()
        await finish(check)
        #expect(check.phase == .cancelled)
        #expect(!lease.isHeld)
        #expect(check.isChecked(first))
        #expect(!check.isChecked(second))
        #expect(check.frames(in: second).isEmpty, "A half-measured burst has no labels")

        await run(check, [first, second])
        #expect(check.phase == .finished)
        #expect(check.isChecked(second))
        #expect((first + second).map { measured.count($0.url) } == [1, 1, 1, 2])
    }

    @Test func `a new instance restores saved results`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let check = makeCheck()
        await run(check, [burst])

        // A relaunch gives the same photos new identifiers.
        let reloaded = burst.map { makeFile($0.url) }
        let restored = makeCheck(makeAccess { _ in throw CocoaError(.featureUnsupported) })
        await restored.restore(reloaded)
        #expect(restored.isChecked(reloaded))
        #expect(reloaded.map { restored.frames(in: reloaded)[$0.id] } == burst.map { check.frames(in: burst)[$0.id] })
        // Nothing is left to measure, so the failing model is never asked.
        await run(restored, [reloaded])
        #expect(restored.phase == .finished)
    }

    @Test func `a changed photo, method or model makes a result stale`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let url = burst[0].url
        let cache = makeCache()
        let check = makeCheck()
        await run(check, [burst])
        let signature = try #require(SoftFrameCache.Signature(url: url, model: "sam3-a"))
        #expect(cache.load(for: url, signature: signature) != nil)
        let newMethod = try #require(SoftFrameCache.Signature(url: url, model: "sam3-a", methodVersion: signature.methodVersion + 1))
        #expect(cache.load(for: url, signature: newMethod) == nil)

        let newModel = makeCheck(makeAccess(model: "sam3-b"))
        await newModel.restore(burst)
        #expect(!newModel.isChecked(burst))

        try Data("changed".utf8).write(to: url)
        await check.restore(burst)
        #expect(!check.isChecked(burst), "A result on screen goes away when its photo changes")
    }

    @Test func `the AI assessment checks its open bursts for soft frames before Qwen runs`() async throws {
        let burst = try makeBurst(["sharp", "soft", "sharp"])
        let lease = CombinedReviewLease()
        let check = makeCheck(lease: lease)
        let batch = BurstBatchAssessment(
            qwen: FakeMCPPhotoAssessor(identity: .init(name: "fake", generation: 1)), prepareModel: {},
            softFrameCheck: check, lease: lease,
        )
        await runAssessment(batch, burst: burst, softCheck: [burst])
        #expect(batch.phase == .finished)
        #expect(batch.softCheckNote == nil)
        #expect(check.phase == .finished)
        #expect(!check.runsInsideAssessment)
        #expect(check.isChecked(burst))
        #expect(check.frames(in: burst)[burst[1].id]?.label == .possiblySoft)
        #expect(!lease.isHeld)
    }

    @Test func `the AI assessment goes on without SAM 3 and says the check was skipped`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let lease = CombinedReviewLease()
        let missing = SubjectOutlineAccess(isUnavailable: { true }, finder: { nil }, modelIdentity: { nil }, loadImage: { _ in nil })
        let check = makeCheck(missing, lease: lease)
        let batch = BurstBatchAssessment(
            qwen: FakeMCPPhotoAssessor(identity: .init(name: "fake", generation: 1)), prepareModel: {},
            softFrameCheck: check, lease: lease,
        )
        await runAssessment(batch, burst: burst, softCheck: [burst])
        #expect(batch.phase == .finished)
        #expect(batch.completedBursts == 1)
        #expect(batch.softCheckNote?.contains("SAM 3") == true)
        #expect(batch.statusText.contains("Soft frames were not checked."))
        #expect(!check.isChecked(burst))
    }

    @Test func `the MCP report lists the possibly soft frames, softest first, and stays small`() throws {
        let files = (0 ..< 60).map { makeFile(folder.appendingPathComponent("frame\($0).arw")) }
        let frames = files.enumerated().map { (photoID: "p\($0.offset)", file: $0.element) }
        // Frame 0 is the sharpest; frames 10 and up are possibly soft, the last one softest.
        var checked: [UUID: SoftFrameCheck.Frame] = [:]
        for (index, file) in files.enumerated() {
            let share: Float = index == 0 ? 1 : index < 10 ? 0.8 : 0.45 - Float(index) / 1000
            checked[file.id] = .init(burstRelative: share, region: .outline)
        }
        let report = MCPAnalysisController.report(frames: frames, checked: checked)
        let summary = report.summary
        #expect(summary.status == .checked)
        #expect(summary.checkedFrames == 60)
        #expect(summary.sharpestPhotoId == "p0")
        #expect(summary.possiblySoftCount == 50)
        #expect(summary.possiblySoft?.count == MCPPhotoAssessmentResult.SoftFrameCheck.listedFrameLimit)
        #expect(summary.possiblySoft?.first == .init(photoId: "p59", burstRelativeSharpness: 0.391))
        #expect(report.burstRelative["p0"] == 1)
        #expect(report.burstRelative["p5"] == 0.8)

        let result = MCPPhotoAssessmentResult(
            requestId: UUID(), sourceJobId: UUID(), model: "fake", assessedCount: 0, failedCount: 0,
            photos: [], burstId: "b", burstFrameCount: 60, softFrameCheck: summary,
        )
        let data = try JSONEncoder().encode(result)
        #expect(data.count < 8 * 1024, "Well inside the 16 KiB result limit")
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let check = try #require(json["softFrameCheck"] as? [String: Any])
        #expect(check["status"] as? String == "checked")
        #expect(check["reason"] == nil)
    }

    @Test func `a result without the soft-frame check keeps its old shape`() throws {
        let result = MCPPhotoAssessmentResult(
            requestId: UUID(), sourceJobId: UUID(), model: "fake", assessedCount: 1, failedCount: 0,
            photos: [.init(photoId: "p", sourceRank: 1)],
        )
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        #expect(json["softFrameCheck"] == nil)
        let photo = try #require((json["photos"] as? [[String: Any]])?.first)
        #expect(photo["burstRelativeSharpness"] == nil)
        let skipped = try JSONEncoder().encode(MCPPhotoAssessmentResult.SoftFrameCheck.skipped("No SAM 3."))
        #expect(String(decoding: skipped, as: UTF8.self) == #"{"reason":"No SAM 3.","status":"skipped"}"#
            || String(decoding: skipped, as: UTF8.self) == #"{"status":"skipped","reason":"No SAM 3."}"#)
    }

    private func runAssessment(_ batch: BurstBatchAssessment, burst: [FileItem], softCheck: [[FileItem]]) async {
        let plan = BurstBatchAssessment.makePlan(
            catalog: folder, catalogName: "Test", generation: 1,
            groups: [BurstGroup(id: 1, fileIDs: burst.map(\.id))],
            results: [1: BurstAnalysisResult(
                groupID: 1, fileIDs: burst.map(\.id), candidates: [], recommendedFileID: burst[0].id,
                secondBestFileID: burst[1].id, confidence: .medium, reviewState: .algorithmReviewed,
                isSafeForOneClickCulling: true, reasons: [], cautions: [],
            )],
            files: burst,
        )
        batch.start(plan, softCheckBursts: softCheck, navigation: AIAssessmentNavigation()) { true }
        while batch.isRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func `old records are pruned`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        await run(makeCheck(), [burst])
        let cache = makeCache()
        let signature = try #require(SoftFrameCache.Signature(url: burst[0].url, model: "sam3-a"))
        cache.pruneExpiredRecords()
        #expect(cache.load(for: burst[0].url, signature: signature) != nil)
        cache.pruneExpiredRecords(now: .now.addingTimeInterval(31 * 24 * 60 * 60))
        #expect(cache.load(for: burst[0].url, signature: signature) == nil)
    }

    @Test func `a check that can't start says why`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let lease = CombinedReviewLease()
        let other = UUID()
        try lease.acquire(other)
        let held = makeCheck(lease: lease)
        held.start([burst]) { true }
        expectFailure(held, containing: "Another AI task")
        #expect(lease.owner == other)
        lease.release(other)

        held.start([burst], isBusy: true) { true }
        expectFailure(held, containing: "still analyzing")

        let missing = makeCheck(SubjectOutlineAccess(isUnavailable: { true }, finder: { nil }), lease: lease)
        missing.start([burst]) { true }
        expectFailure(missing, containing: "Settings")

        // Known to be missing only after the first model check.
        let late = makeCheck(SubjectOutlineAccess(isUnavailable: { false }, finder: { nil }), lease: lease)
        await run(late, [burst])
        expectFailure(late, containing: "Settings")
        #expect(!lease.isHeld)
    }

    @Test func `a model that always fails gives no results`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let failing = makeCheck(makeAccess { _ in throw CocoaError(.featureUnsupported) })
        await run(failing, [burst])
        expectFailure(failing, containing: "SAM 3 could not be used")
        #expect(!failing.isChecked(burst))
        let restored = makeCheck()
        await restored.restore(burst)
        #expect(!restored.isChecked(burst))
    }

    @Test func `one photo the model fails on is measured without an outline`() async throws {
        let burst = try makeBurst(["sharp", "soft", "sharp"])
        let check = makeCheck(makeAccess { url in
            if url == burst[0].url { throw CocoaError(.fileReadUnknown) }
            return makeOutline()
        })
        await run(check, [burst])
        #expect(check.phase == .finished)
        #expect(check.frames(in: burst)[burst[0].id]?.region == .focusPoint)
        #expect(check.frames(in: burst)[burst[0].id]?.label != .noSubject, "A failed model says nothing about the subject")
        let restored = makeCheck()
        await restored.restore(burst)
        #expect(restored.isChecked(burst), "The model works, so the fallback is saved")
    }

    @Test func `an unreadable photo doesn't stop the burst from being labelled`() async throws {
        let burst = try makeBurst(["sharp", "unreadable", "soft"])
        let check = makeCheck()
        await run(check, [burst])
        #expect(check.isChecked(burst))
        #expect(Set(check.frames(in: burst).keys) == [burst[0].id, burst[2].id])
    }

    @Test func `a catalog change stops the run and publishes nothing more`() async throws {
        let first = try makeBurst(["sharp", "soft"]), second = try makeBurst(["sharp", "soft"])
        let current = Recorder()
        let check = makeCheck(makeAccess { url in
            // The catalog changes while this photo is measured.
            if url == second[0].url { current.add(url) }
            return makeOutline()
        })
        check.start([first, second]) { current.count(second[0].url) == 0 }
        await finish(check)
        expectFailure(check, containing: "changed during the check")
        #expect(check.isChecked(first))
        #expect(check.completedPhotos == 2)
        #expect(!check.isChecked([second[0]]))
    }

    /// Asking for the finder may refresh the models, which stops whoever holds the lease.
    @Test func `waiting for the first model check does not cancel the run`() async throws {
        let burst = try makeBurst(["sharp", "soft"])
        let lease = CombinedReviewLease()
        var access = makeAccess()
        let finder = await access.finder()
        access = SubjectOutlineAccess(isUnavailable: { false }, finder: {
            try? await lease.invalidateAndWait()
            return finder
        }, modelIdentity: { "sam3-a" }, loadImage: access.loadImage)
        let check = makeCheck(access, lease: lease)
        await run(check, [burst])
        #expect(check.phase == .finished)
    }

    @Test func `the outline box is measured from the top left`() async throws {
        let outline = try #require(makeOutline()), image = try #require(makeImage(stripe: 2))
        let box = try #require(SubjectOutlineMeasurement.boundingBox(of: outline))
        // Core Graphics draws from the bottom left: 50…300 up is 150…400 down, of 450.
        #expect(abs(box.minX - 200.0 / 600) < 0.005 && abs(box.width - 200.0 / 600) < 0.005)
        #expect(abs(box.minY - 150.0 / 450) < 0.005 && abs(box.height - 250.0 / 450) < 0.005)
        let none = await SubjectOutlineMeasurement.measure(image, outline: nil, head: nil, focusPoint: nil, modelAnswered: true)
        #expect(none?.region == .wholeFrame && none?.outlineBox == nil)
        let placeholder = await SubjectOutlineMeasurement.measure(
            image, outline: nil, head: nil, focusPoint: CGPoint(x: 0.5, y: 0.5), modelAnswered: true,
        )
        #expect(placeholder?.region == .wholeFrame)
    }

    // MARK: Burst screen

    @Test func `a checked burst decides sharpest, order and marks`() async throws {
        let burst = try makeBurst(["soft", "sharp", "soft"])
        let model = SharpnessScoringModel()
        // The standard score prefers a soft frame, as it can on a small subject.
        model.restoreScores([burst[0].id: 0.9, burst[1].id: 0.5, burst[2].id: 0.4], saliency: [:], signature: model.scoringSignature)
        let check = makeCheck()
        let unchecked = BurstSoftFrames(burst: burst, check: check)
        #expect(!unchecked.isChecked)
        #expect(unchecked.sharpnessScores(standard: model.scores) == model.scores)
        #expect(unchecked.evidence(for: burst[0].id) == nil)
        #expect(unchecked.nextPossiblySoft(after: nil, in: burst) == nil)

        await run(check, [burst])
        let checked = BurstSoftFrames(burst: burst, check: check)
        #expect(checked.possiblySoftCount == 2)
        #expect(burst.map { checked.isPossiblySoft($0.id) } == [true, false, true])
        let scores = checked.sharpnessScores(standard: model.scores)
        #expect(BurstFrameMarks.sharpestID(in: burst, scores: scores) == burst[1].id)
        #expect(SharpnessScoringModel.sortedBySharpness(burst, scores: scores, burstGroupLookup: [:]).first?.id == burst[1].id)
        let evidence = try #require(checked.evidence(for: burst[0].id))
        #expect(evidence.isPossiblySoft)
        #expect(evidence.text.contains("Possibly soft") && evidence.text.contains("on the subject"))

        check.forgetResults()
        #expect(check.phase == .idle && !check.isChecked(burst) && check.totalBursts == 0)
    }

    @Test func `next possibly soft goes forward and starts over`() async throws {
        let burst = try makeBurst(["soft", "sharp", "soft", "sharp"])
        let check = makeCheck()
        await run(check, [burst])
        let softFrames = BurstSoftFrames(burst: burst, check: check)
        #expect(softFrames.nextPossiblySoft(after: nil, in: burst)?.id == burst[0].id)
        #expect(softFrames.nextPossiblySoft(after: burst[0].id, in: burst)?.id == burst[2].id)
        #expect(softFrames.nextPossiblySoft(after: burst[3].id, in: burst)?.id == burst[0].id)
    }

    @Test func `the button follows the check`() async throws {
        let burst = try makeBurst(["sharp", "soft"]), other = try makeBurst(["sharp", "sharp"])
        let gate = Recorder()
        let lease = CombinedReviewLease()
        let check = makeCheck(makeAccess { url in
            while url == burst[1].url, gate.count(url) == 0 {
                try await Task.sleep(for: .milliseconds(5))
            }
            return makeOutline()
        }, lease: lease)
        func state(_ files: [FileItem], _ check: SoftFrameCheck, isBusy: Bool = false) -> SoftFrameButtonState? {
            let softFrames = BurstSoftFrames(burst: files, check: check)
            return SoftFrameButtonState(burst: files, softFrames: softFrames, check: check, isCatalogBusy: isBusy)
        }
        func isBlocked(_ state: SoftFrameButtonState?) -> Bool {
            if case .blocked = state { true } else { false }
        }
        #expect(state([burst[0]], check) == nil, "One frame has nothing to compare with")
        #expect(state(burst, check) == .ready)
        #expect(isBlocked(state(burst, check, isBusy: true)))
        let id = UUID()
        try lease.acquire(id)
        #expect(isBlocked(state(burst, check)))
        lease.release(id)
        #expect(state(burst, makeCheck(SubjectOutlineAccess(isUnavailable: { true }, finder: { nil }))) == .modelMissing)

        check.start([burst]) { true }
        #expect(state(burst, check) == .preparing)
        while check.completedPhotos == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(state(burst, check) == .checking(current: 2, total: 2))
        #expect(isBlocked(state(other, check)))
        check.cancel()
        #expect(state(burst, check) == .cancelling)
        await finish(check)
        #expect(state(burst, check) == .ready)
        gate.add(burst[1].url)
        await run(check, [burst])
        #expect(state(burst, check) == .checked(possiblySoft: 1))
        #expect(state(other, check) == .ready)
    }

    // MARK: Ranking

    @Test func `a checked burst is ranked by the check, and only until its results go away`() async throws {
        let first = try makeBurst(["soft", "sharp", "soft"]), second = try makeBurst(["soft", "sharp"])
        let repository = CoordinatorCacheRepository()
        let viewModel = makeAnalysedCatalog([first, second], repository: repository)
        let workflow = viewModel.burstWorkflow
        let standard = workflow.burstAnalysisResults
        #expect(standard[1]?.recommendedFileID == first[0].id, "The standard score prefers a soft frame")

        let check = makeCheck()
        workflow.bind(softFrameCheck: check)
        await run(check, [first])
        #expect(workflow.burstAnalysisResults[1]?.recommendedFileID == first[1].id)
        #expect(workflow.burstAnalysisResults[1]?.reviewState == .deferred, "Review marks stay")
        #expect(workflow.outlineBurstRelative(for: first[1].id, groupID: 1) == 1)
        #expect(workflow.burstAnalysisResults[2] == standard[2], "The unchecked burst keeps its ranking")
        #expect(!workflow.isRankedByOutline(groupID: 2))

        // New standard scores don't undo the check, and the saved analysis holds only standard rankings.
        await workflow.refreshBurstRankings(scoredFileIDs: Set((first + second).map(\.id)))
        #expect(workflow.burstAnalysisResults[1]?.recommendedFileID == first[1].id)
        let saved = try #require(repository.savedSnapshots.last)
        #expect(saved.results.first { $0.groupID == 1 }?.recommendedFileID == first[0].id)

        check.forgetResults()
        #expect(workflow.burstAnalysisResults == standard)
        #expect(!workflow.isRankedByOutline(groupID: 1))
    }

    /// MCP jobs publish the returned rankings, so they must match what the app shows.
    @Test func `an analysis returns the ranking from saved check results`() async throws {
        let first = try makeBurst(["soft", "sharp", "soft"]), second = try makeBurst(["soft", "sharp"])
        await run(makeCheck(), [first])

        let repository = CoordinatorCacheRepository()
        let viewModel = makeAnalysedCatalog([first, second], repository: repository)
        let workflow = viewModel.burstWorkflow
        // Like a relaunch: the check has results on disk only.
        let check = makeCheck()
        workflow.bind(softFrameCheck: check)
        let files = first + second
        var snapshot = makeCoordinatorSnapshot(
            request: workflow.makeBurstAnalysisPipelineRequest(catalog: folder, files: files, generation: 1),
            groups: viewModel.similarityModel.burstGrouping.burstGroups,
        )
        snapshot.sharpnessScores = viewModel.sharpnessModel.scores
        snapshot.results = Array(workflow.burstAnalysisResults.values)
        repository.snapshot = snapshot

        let result = try #require(await workflow.startBurstAnalysis(catalog: folder, files: files))
        #expect(result.cacheOutcome == .hit)
        #expect(result.rankings.map(\.groupID) == [1, 2])
        #expect(result.rankings.first?.recommendedFileID == first[1].id, "Not the soft frame the standard score prefers")
        #expect(result.rankings.last?.recommendedFileID == second[0].id, "The unchecked burst keeps its ranking")
        #expect(result.rankings == workflow.burstAnalysisResults.values.sorted { $0.groupID < $1.groupID })
    }

    @Test func `a winner the user picked stays after the check`() async throws {
        let burst = try makeBurst(["soft", "sharp", "soft"])
        let viewModel = makeAnalysedCatalog([burst], repository: CoordinatorCacheRepository())
        let workflow = viewModel.burstWorkflow
        viewModel.ratings.cullingModel.upsertBurstWinnerOverride(
            BurstWinnerOverride(winnerFileName: burst[2].name, memberFileNames: burst.map(\.name)), in: folder,
        )
        let check = makeCheck()
        workflow.bind(softFrameCheck: check)
        await run(check, [burst])
        let result = try #require(workflow.burstAnalysisResults[1])
        #expect(result.candidates.first?.fileID == burst[1].id)
        #expect(result.recommendedFileID == burst[2].id)
        #expect(result.reviewState == .manualWinnerOverride)
    }

    @Test func `AI comments cover the best two frames after the check`() async throws {
        let burst = try makeBurst(["soft", "sharp", "sharp"])
        let viewModel = makeAnalysedCatalog([burst], repository: CoordinatorCacheRepository())
        let workflow = viewModel.burstWorkflow
        let lease = CombinedReviewLease()
        let check = makeCheck(lease: lease)
        workflow.bind(softFrameCheck: check)
        func plan() -> BurstBatchAssessment.Plan {
            BurstBatchAssessment.makePlan(
                catalog: folder, catalogName: "Test", generation: 1, groups: viewModel.similarityModel.burstGrouping.burstGroups,
                results: workflow.burstAnalysisResults, files: burst,
            )
        }
        let before = plan()
        #expect(before.items.first?.targets.contains(burst[0].id.uuidString) == true)
        // Without a model the run stops after the check and keeps its plan.
        let batch = BurstBatchAssessment(
            qwen: FakeMCPPhotoAssessor(), prepareModel: {}, softFrameCheck: check, lease: lease,
        )
        let navigation = AIAssessmentNavigation()
        batch.start(before, softCheckBursts: [burst], currentItems: { plan().items }, navigation: navigation) { true }
        while batch.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }
        let targets = try #require(batch.resumablePlan?.items.first?.targets)
        #expect(Set(targets) == Set(burst.suffix(2).map(\.id.uuidString)))
    }

    /// Analysed bursts whose standard scores fall from the first frame to the last. The first is deferred.
    private func makeAnalysedCatalog(_ bursts: [[FileItem]], repository: CoordinatorCacheRepository) -> RawCullViewModel {
        let viewModel = makeRawCullViewModel(burstAnalysisCacheRepository: repository)
        let files = bursts.flatMap(\.self)
        viewModel.catalog.selectedSource = ARWSourceCatalog(name: "Catalog", url: folder)
        viewModel.catalog.files = files
        viewModel.catalog.filteredFiles = files
        viewModel.ratings.cullingModel = CullingModel(saveDelayNanoseconds: 0, saveHandler: { _ in })
        let groups = bursts.enumerated().map { BurstGroup(id: $0.offset + 1, fileIDs: $0.element.map(\.id)) }
        viewModel.similarityModel.burstGrouping.burstGroups = groups
        let scores = Dictionary(uniqueKeysWithValues: bursts.flatMap { burst in
            burst.enumerated().map { ($0.element.id, 0.9 - Float($0.offset) * 0.3) }
        })
        viewModel.sharpnessModel.restoreScores(scores, saliency: [:], signature: viewModel.sharpnessModel.scoringSignature)
        let workflow = viewModel.burstWorkflow
        workflow.completedBurstAnalysisContext = CompletedBurstAnalysisContext(
            catalog: folder, orderedFileIDs: files.map(\.id), orderedFilePaths: files.map(\.url.path),
            similaritySignature: viewModel.currentBurstSimilaritySignature, generation: viewModel.burstAnalysisGeneration,
        )
        workflow.burstReviewSession.applyAnalysis(rankings: SharpnessScoringModel.rankBursts(
            groups: groups, filesByID: Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) }),
            scores: scores, saliencyInfo: [:], boundaryEvidence: [], reviewStates: [1: .deferred],
        ), restoredReviewStates: [1: .deferred])
        return viewModel
    }

    // MARK: Many bursts

    @Test func `many bursts skip reviewed and checked ones and take unsure ones first`() async throws {
        let bursts = try (0 ..< 5).map { _ in try makeBurst(["sharp", "soft"]) }
        let single = try makeBurst(["sharp"])
        let groups = (bursts + [single]).enumerated().map { BurstGroup(id: $0.offset, fileIDs: $0.element.map(\.id)) }
        let confidences: [BurstDecisionConfidence] = [.high, .medium, .low, .low, .medium]
        let results = Dictionary(uniqueKeysWithValues: confidences.enumerated().map { index, confidence in
            let ids = bursts[index].map(\.id)
            return (index, BurstAnalysisResult(
                groupID: index, fileIDs: ids, candidates: [], recommendedFileID: ids[0], secondBestFileID: ids[1],
                confidence: confidence, reviewState: .algorithmReviewed, isSafeForOneClickCulling: true, reasons: [], cautions: [],
            ))
        })
        let check = makeCheck()
        await run(check, [bursts[4]])
        let candidates = SoftFrameBatchBursts.candidates(groups: groups, results: results, files: (bursts + [single]).flatMap(\.self))
        #expect(candidates.map(\.groupID) == [0, 1, 2, 3, 4], "A single image has nothing to compare with")
        let left = SoftFrameBatchBursts(candidates: candidates, isReviewed: { $0 == 3 }, isChecked: check.isChecked)
        #expect(left.all.map { $0[0].id } == [0, 1, 2].map { bursts[$0][0].id })
        #expect(left.closestCalls.map { $0[0].id } == [2, 1].map { bursts[$0][0].id })
        #expect(check.photosToMeasure(in: left.all) == 6)
        #expect(check.photosToMeasure(in: bursts) == 8)
    }

    @Test func `leaving a burst stops its own check but not one over many bursts`() async throws {
        let bursts = try [makeBurst(["sharp", "soft"]), makeBurst(["sharp", "soft"])]
        let gate = Recorder()
        let check = makeCheck(makeAccess { url in
            while url == bursts[1][0].url, gate.count(url) == 0 {
                try await Task.sleep(for: .milliseconds(5))
            }
            return makeOutline()
        })
        let batch = SoftFrameCheck.Batch(scope: .all, catalog: folder, generation: 1)
        check.start(bursts, batch: batch) { true }
        while check.completedPhotos < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(check.completedBursts == 1 && check.totalBursts == 2)
        func state(_ burst: [FileItem]) -> SoftFrameButtonState? {
            SoftFrameButtonState(
                burst: burst, softFrames: BurstSoftFrames(burst: burst, check: check),
                check: check, isCatalogBusy: false,
            )
        }
        #expect(state(bursts[0]) == .checked(possiblySoft: 1), "A finished burst shows its labels during the run")
        if case .blocked = state(bursts[1]) {} else {
            Issue.record("The burst on screen must not offer to cancel the whole run")
        }
        check.cancelCheckOfBurstOnScreen()
        #expect(check.phase == .running)
        gate.add(bursts[1][0].url)
        await finish(check)
        #expect(check.phase == .finished)
        #expect(check.possiblySoftCounts == (2, 2))
        #expect(check.batch == batch)

        let other = try makeBurst(["sharp", "soft"])
        check.start([other]) { true }
        #expect(check.batch == nil)
        check.cancelCheckOfBurstOnScreen()
        await finish(check)
        #expect(check.phase == .cancelled)
    }

    @Test func `the time estimate is rounded up to minutes`() {
        #expect(ScoringTime.text(seconds: 59) == ScoringTime.text(seconds: 1))
        #expect(ScoringTime.text(seconds: 61).contains("2"))
        #expect(ScoringTime.text(seconds: 60) != ScoringTime.text(seconds: 61))
    }

    @Test func `the completion message counts and says where to look`() {
        let found = SoftFrameCheck.completionMessage(bursts: 2, softFrames: 17, softBursts: 1)
        #expect(found == "Check completed for 2 bursts. 17 frames in 1 burst may be soft. Open a burst to see the marked frames.")
        let none = SoftFrameCheck.completionMessage(bursts: 1, softFrames: 0, softBursts: 0)
        #expect(none == "Check completed for 1 burst. No possibly soft frames were found.")
    }

    // MARK: Support

    private func makeCache() -> SoftFrameCache {
        SoftFrameCache(directory: folder.appendingPathComponent("cache"))
    }

    private func makeCheck(_ access: SubjectOutlineAccess? = nil, lease: CombinedReviewLease = CombinedReviewLease()) -> SoftFrameCheck {
        SoftFrameCheck(access: access ?? makeAccess(), cache: makeCache(), lease: lease)
    }

    private func makeAccess(
        model: String = "sam3-a", outline: @escaping @Sendable (URL) async throws -> CGImage? = { _ in makeOutline() },
        head: @escaping @Sendable (URL) -> CGImage? = { _ in nil },
    ) -> SubjectOutlineAccess {
        let finder = FakeFinder(result: outline, headResult: head)
        return SubjectOutlineAccess(isUnavailable: { false }, finder: { finder }, modelIdentity: { model }, loadImage: { url in
            let name = url.lastPathComponent
            return name.hasPrefix("unreadable") ? nil : makeImage(stripe: name.hasPrefix("soft") ? 24 : 2)
        })
    }

    private func makeBurst(_ kinds: [String]) throws -> [FileItem] {
        try kinds.map { kind in
            let url = folder.appendingPathComponent("\(kind)-\(UUID().uuidString).arw")
            try Data(kind.utf8).write(to: url)
            return makeFile(url)
        }
    }

    private func makeFile(_ url: URL) -> FileItem {
        FileItem(url: url, name: url.lastPathComponent, size: 1, dateModified: .now, exifData: nil,
                 afFocusNormalized: CGPoint(x: 0.4, y: 0.4))
    }

    private func run(_ check: SoftFrameCheck, _ bursts: [[FileItem]]) async {
        check.start(bursts) { true }
        await finish(check)
    }

    private func finish(_ check: SoftFrameCheck) async {
        while check.isRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func expectFailure(_ check: SoftFrameCheck, containing text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case let .failed(message) = check.phase else {
            Issue.record("Expected a failure, got \(check.phase)", sourceLocation: sourceLocation)
            return
        }
        #expect(message.contains(text), sourceLocation: sourceLocation)
    }
}

struct FocusLandingTests {
    private let outline = makeOutline()

    @Test(arguments: [
        (CGPoint(x: 0.5, y: 0.6), FocusLanding.onSubject),
        (CGPoint(x: 0.9, y: 0.1), FocusLanding.offSubject),
        (CGPoint(x: 1.0 / 3, y: 0.6), FocusLanding.unclear),
        (CGPoint(x: 0.5, y: 0.5), FocusLanding.noFocusPoint),
    ])
    func `the focus point is placed against the outline`(point: CGPoint, expected: FocusLanding) throws {
        let mask = try #require(outline)
        #expect(FocusLanding(focusPoint: point, masks: [mask]) == expected)
    }

    @Test
    func `no point is told apart from no mask`() {
        #expect(FocusLanding(focusPoint: nil, masks: []) == .noFocusPoint)
        #expect(FocusLanding(focusPoint: CGPoint(x: 0.9, y: 0.9), masks: []) == nil)
    }

    @Test
    func `focus on a second animal is on the subject`() throws {
        let first = try #require(outline)
        let second = try #require(draw { context in
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 480, y: 0, width: 120, height: 120))
        })
        // The second mask is drawn from the bottom left, so it is at the lower right.
        let point = CGPoint(x: 0.9, y: 0.87)
        #expect(FocusLanding(focusPoint: point, masks: [first]) == .offSubject)
        #expect(FocusLanding(focusPoint: point, masks: [first, second]) == .onSubject)
    }

    @Test
    func `a soft frame with focus on it says so`() {
        #expect(FocusLanding.onSubject.title(isSoft: true) == "On subject, but soft")
        #expect(FocusLanding.onSubject.title(isSoft: false) == "Focus on subject")
        #expect(FocusLanding.offSubject.title(isSoft: true) == "Focus landed off the subject")
    }
}

private struct FakeFinder: SubjectOutlineFinding {
    let result: @Sendable (URL) async throws -> CGImage?
    let headResult: @Sendable (URL) -> CGImage?

    func outline(in _: CGImage, fileID _: UUID, url: URL) async throws -> CGImage? {
        try await result(url)
    }

    func head(in _: CGImage, fileID _: UUID, url: URL) async throws -> CGImage? {
        headResult(url)
    }
}

/// Counts how often each photo was seen.
private final nonisolated class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [URL: Int] = [:]

    func add(_ url: URL) {
        lock.withLock { counts[url, default: 0] += 1 }
    }

    func count(_ url: URL) -> Int {
        lock.withLock { counts[url] ?? 0 }
    }
}

private nonisolated let imageSize = CGSize(width: 600, height: 450)

private nonisolated func makeOutline() -> CGImage? {
    draw { context in
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 200, y: 50, width: 200, height: 250))
    }
}

/// Smooth gray stripes; a narrow stripe means fine detail.
private nonisolated func makeImage(stripe: Int) -> CGImage? {
    draw { context in
        for x in 0 ..< Int(imageSize.width) {
            context.setFillColor(gray: 0.5 + 0.4 * CGFloat(sin(Double(x) * .pi / Double(stripe * 2))), alpha: 1)
            context.fill(CGRect(x: CGFloat(x), y: 0, width: 1, height: imageSize.height))
        }
    }
}

private nonisolated func draw(_ body: (CGContext) -> Void) -> CGImage? {
    guard let context = CGContext(
        data: nil, width: Int(imageSize.width), height: Int(imageSize.height), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue,
    ) else { return nil }
    body(context)
    return context.makeImage()
}
