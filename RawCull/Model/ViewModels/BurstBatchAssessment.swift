//
//  BurstBatchAssessment.swift
//  RawCull
//
//  Runs the local Qwen photo assessment on the recommended and alternate
//  frames of every burst in the open catalog — the in-app counterpart of
//  Scripts/AssessBursts.py. The closest-calls scope assesses only bursts
//  whose two top frames are hard to choose between. Results are `AIAssessmentEntry`
//  values, saved per catalog and shown in the existing AI Assessment workspace.
//  When the photographer also chose Soft frames, the open bursts of the plan get
//  that check before Qwen runs, so the assessment's Sharpest mark and the
//  possibly soft frames agree.
//

import CoreGraphics
import Foundation
import Observation
import OSLog
import RawCullCore

@Observable @MainActor
final class BurstBatchAssessment {
    /// Same rubric as Scripts/AssessBursts.py.
    static let rubric = ["composition", "exposure", "subjectVisibility"]

    /// Which bursts a run assesses.
    nonisolated enum Scope: Sendable, Equatable {
        /// Every ranked burst with two or more frames, in group order.
        case all
        /// Low- and medium-confidence bursts with two distinct top frames,
        /// low first, keeping group order within each level.
        case closestCalls
    }

    enum Phase: Equatable {
        case idle
        case preparing
        /// Measuring the frames of the open bursts inside the subject's outline.
        case checkingSoftFrames
        case running
        case cancelling
        case finished
        case cancelled
        case failed(String)
    }

    /// One burst to assess, captured when the run starts.
    nonisolated struct Frame: Sendable {
        let photoID: String
        let url: URL
        let photo: FollowUpSourceSnapshot.Photo
        let rank: Int?
    }

    nonisolated struct Item: Sendable {
        let groupID: Int
        let confidence: String
        /// Members in burst order, with catalog-relative identity.
        let frames: [Frame]
        let recommended: String?
        let alternate: String?

        var targets: [String] {
            [recommended, alternate == recommended ? nil : alternate].compactMap { $0 }
        }
    }

    nonisolated struct Plan: Sendable {
        let catalog: URL
        let catalogName: String
        let generation: Int
        let items: [Item]
        var scope: Scope = .all
    }

    private(set) var phase: Phase = .idle
    private(set) var completedBursts = 0
    private(set) var totalBursts = 0
    private(set) var assessedPhotos = 0
    private(set) var failedPhotos = 0
    private(set) var currentGroupID: Int?
    /// The scope of the current or last run.
    private(set) var scope: Scope = .all
    /// The catalog and burst analysis the current or last run was started for.
    private(set) var runContext: (catalog: URL, generation: Int)?
    /// When the last run was started or continued.
    private(set) var lastStart: ContinuousClock.Instant?
    /// The plan of a cancelled or interrupted run that can be continued.
    private(set) var resumablePlan: Plan?
    /// Bursts of `resumablePlan` already assessed, or tried and failed.
    @ObservationIgnored private var finishedGroupIDs: Set<Int> = []
    /// Open bursts of the current or resumable run still waiting for the soft-frame check.
    @ObservationIgnored private var softCheckBursts: [[FileItem]] = []
    /// The run's bursts as they are ranked now, because the soft-frame check can change the best two frames.
    @ObservationIgnored private var currentItems: (@MainActor () -> [Item])?
    /// Why the soft-frame check of the last run didn't finish, or nil.
    private(set) var softCheckNote: String?

    /// Measured while assessing, and remembered for the next launch. Nil until a photo was assessed.
    private(set) var secondsPerPhoto: Double?
    private nonisolated static let secondsPerPhotoKey = "burstAssessmentSecondsPerPhoto"
    @ObservationIgnored private let timeStore: UserDefaults?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let qwen: (any MCPPhotoAssessing)?
    @ObservationIgnored private let prepareModel: @MainActor () async -> Void
    @ObservationIgnored private let lease: CombinedReviewLease
    let softFrameCheck: SoftFrameCheck?
    /// Why Qwen can't run on this Mac, or nil.
    let unavailableReason: String?

    init(
        qwen: (any MCPPhotoAssessing)?,
        prepareModel: @escaping @MainActor () async -> Void,
        unavailableReason: String? = nil,
        softFrameCheck: SoftFrameCheck? = nil,
        lease: CombinedReviewLease = .shared,
        timeStore: UserDefaults? = nil,
    ) {
        self.timeStore = timeStore
        if let seconds = timeStore?.double(forKey: Self.secondsPerPhotoKey), seconds > 0 {
            secondsPerPhoto = seconds
        }
        self.qwen = qwen
        self.prepareModel = prepareModel
        self.softFrameCheck = softFrameCheck
        self.lease = lease
        self.unavailableReason = qwen == nil
            ? String(localized: "The Qwen assessment model is unavailable.") : unavailableReason
    }

    /// True while another AI task (AI Review or an MCP assessment) holds the shared lease.
    var isBlockedByOtherAIWork: Bool {
        lease.isHeld && !isRunning
    }

    var isRunning: Bool {
        switch phase {
        case .preparing, .checkingSoftFrames, .running, .cancelling: true
        default: false
        }
    }

    /// Bursts left to assess when the last run is continued.
    var remainingBursts: Int {
        guard let resumablePlan else { return 0 }
        return resumablePlan.items.count { !finishedGroupIDs.contains($0.groupID) }
    }

    /// Photos the current run has left to assess.
    var photosLeft: Int {
        resumablePlan?.items.filter { !finishedGroupIDs.contains($0.groupID) }.reduce(0) { $0 + $1.targets.count } ?? 0
    }

    private func recordTime(since start: ContinuousClock.Instant) {
        let seconds = start.duration(to: .now) / .seconds(1)
        // Follows a slower or faster Mac within a few photos without jumping.
        secondsPerPhoto = secondsPerPhoto.map { $0 + (seconds - $0) * 0.2 } ?? seconds
        timeStore?.set(secondsPerPhoto, forKey: Self.secondsPerPhotoKey)
    }

    /// True when a cancelled or interrupted run has bursts left to assess.
    var canResume: Bool {
        !isRunning && remainingBursts > 0
    }

    var fractionCompleted: Double {
        if phase == .checkingSoftFrames, let softFrameCheck {
            return softFrameCheck.totalPhotos == 0
                ? 0 : Double(softFrameCheck.completedPhotos) / Double(softFrameCheck.totalPhotos)
        }
        return totalBursts == 0 ? 0 : Double(completedBursts) / Double(totalBursts)
    }

    var statusText: String {
        switch phase {
        case .idle:
            ""

        case .preparing:
            String(localized: "Loading the Qwen model…")

        case .checkingSoftFrames:
            softFrameCheck.map {
                String(localized: "Checking for soft frames: photo \(min($0.completedPhotos + 1, $0.totalPhotos)) of \($0.totalPhotos)")
            } ?? String(localized: "Checking for soft frames…")

        case .running:
            scope == .closestCalls
                ? String(localized: "Assessing close call \(min(completedBursts + 1, totalBursts)) of \(totalBursts)")
                : String(localized: "Assessing burst \(min(completedBursts + 1, totalBursts)) of \(totalBursts)")

        case .cancelling:
            String(localized: "Cancelling after the current photo…")

        case .finished:
            [Self.completionMessage(scope: scope, bursts: completedBursts, assessed: assessedPhotos, failed: failedPhotos),
             softCheckNote].compactMap(\.self).joined(separator: " ")

        case .cancelled:
            String(localized: "Cancelled after \(completedBursts) of \(totalBursts) bursts.")
                + (canResume ? " " + String(localized: "Continue to assess the rest.") : "")

        case let .failed(message):
            message
        }
    }

    /// Says what was assessed, what failed and where the findings are.
    nonisolated static func completionMessage(scope: Scope, bursts: Int, assessed: Int, failed: Int) -> String {
        let completed = switch (scope, bursts) {
        case (.closestCalls, 1): String(localized: "Assessment completed for 1 close call.")
        case (.closestCalls, _): String(localized: "Assessment completed for \(bursts) close calls.")
        case (.all, 1): String(localized: "Assessment completed for 1 burst.")
        case (.all, _): String(localized: "Assessment completed for \(bursts) bursts.")
        }
        var parts = [completed]
        if assessed > 0 {
            parts.append(assessed == 1
                ? String(localized: "1 photo was assessed.") : String(localized: "\(assessed) photos were assessed."))
        }
        if failed > 0 {
            parts.append(failed == 1
                ? String(localized: "1 photo could not be assessed.")
                : String(localized: "\(failed) photos could not be assessed."))
        }
        if assessed > 0 {
            parts.append(String(localized: "Choose View Results to read the findings."))
        }
        return parts.joined(separator: " ")
    }

    // MARK: Plan

    /// True when the analysis was unsure between two distinct top frames.
    nonisolated static func isClosestCall(_ result: BurstAnalysisResult) -> Bool {
        guard result.confidence != .high, let recommended = result.recommendedFileID,
              let alternate = result.secondBestFileID else { return false }
        return recommended != alternate
    }

    /// Upper bound on the photos a run assesses; files that left the catalog are dropped
    /// only when the plan is made.
    nonisolated static func photoCount(
        groups: [BurstGroup], results: [Int: BurstAnalysisResult], scope: Scope, isReviewed: (Int) -> Bool,
    ) -> Int {
        groups.reduce(0) { count, group in
            guard group.id != -1, group.fileIDs.count > 1, let result = results[group.id],
                  scope == .all || isClosestCall(result), !isReviewed(group.id) else { return count }
            return count + Set([result.recommendedFileID, result.secondBestFileID].compactMap(\.self)).count
        }
    }

    /// Bursts with at least two frames and a ranked recommendation, in group
    /// order; for `.closestCalls`, only the close calls, low confidence first. Reviewed
    /// bursts are left out, because the photographer is done with them.
    static func makePlan(
        catalog: URL, catalogName: String, generation: Int, groups: [BurstGroup],
        results: [Int: BurstAnalysisResult], files: [FileItem], scope: Scope = .all,
        isReviewed: (Int) -> Bool = { _ in false },
    ) -> Plan {
        let root = catalog.standardizedFileURL.pathComponents
        let filesByID = Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items = groups.sorted { $0.id < $1.id }.compactMap { group -> Item? in
            guard group.id != -1, group.fileIDs.count > 1, let result = results[group.id],
                  Set(result.fileIDs) == Set(group.fileIDs),
                  scope == .all || isClosestCall(result), !isReviewed(group.id) else { return nil }
            var ranks: [UUID: Int] = [:]
            for (index, candidate) in result.candidates.enumerated() where ranks[candidate.fileID] == nil {
                ranks[candidate.fileID] = index + 1
            }
            var frames: [Frame] = []
            for id in group.fileIDs {
                guard let file = filesByID[id] else { return nil }
                let path = file.url.standardizedFileURL.pathComponents
                guard path.count > root.count, path.starts(with: root) else { return nil }
                frames.append(Frame(
                    photoID: id.uuidString, url: file.url,
                    photo: .init(relativePath: path.dropFirst(root.count).joined(separator: "/"),
                                 size: file.size, modified: file.dateModified),
                    rank: ranks[id],
                ))
            }
            let item = Item(
                groupID: group.id, confidence: result.confidence.rawValue, frames: frames,
                recommended: result.recommendedFileID?.uuidString,
                alternate: result.secondBestFileID?.uuidString,
            )
            return item.targets.isEmpty ? nil : item
        }
        let ordered = switch scope {
        case .all:
            items

        case .closestCalls:
            // Stable: low before medium, group order within each level.
            items.filter { $0.confidence == BurstDecisionConfidence.low.rawValue }
                + items.filter { $0.confidence != BurstDecisionConfidence.low.rawValue }
        }
        return Plan(catalog: catalog, catalogName: catalogName, generation: generation, items: ordered, scope: scope)
    }

    // MARK: Run

    /// Starts assessing the bursts in `plan`, clearing the present results.
    /// `isStillCurrent` is checked between bursts so a re-analysis or catalog
    /// change stops the run.
    /// `softCheckBursts` are the open bursts of the plan not yet checked for soft frames;
    /// they are checked before Qwen assesses anything. `currentItems` gives the bursts with
    /// their ranking after that check; bursts it leaves out keep the plan's ranking.
    func start(
        _ plan: Plan, softCheckBursts: [[FileItem]] = [],
        currentItems: (@MainActor () -> [Item])? = nil, navigation: AIAssessmentNavigation,
        isStillCurrent: @escaping @MainActor () -> Bool,
    ) {
        guard !isRunning else { return }
        runContext = (plan.catalog, plan.generation)
        lastStart = .now
        guard let qwen, unavailableReason == nil else {
            phase = .failed(unavailableReason ?? String(localized: "The Qwen assessment model is unavailable."))
            return
        }
        scope = plan.scope
        guard !plan.items.isEmpty else {
            phase = .failed(plan.scope == .closestCalls
                ? String(localized: "No close calls to assess: every burst has a clear pick.")
                : String(localized: "No bursts with two or more frames to assess."))
            return
        }
        guard acquireLease() else { return }
        resumablePlan = nil
        finishedGroupIDs = []
        self.softCheckBursts = softFrameCheck == nil ? [] : softCheckBursts
        self.currentItems = currentItems
        softCheckNote = nil
        completedBursts = 0
        totalBursts = plan.items.count
        assessedPhotos = 0
        failedPhotos = 0
        navigation.clearSessionEntries(for: plan.catalog)
        launch(plan, qwen: qwen, navigation: navigation, isStillCurrent: isStillCurrent)
    }

    /// Continues the cancelled or interrupted run with the bursts it had not
    /// finished, keeping the present results. The caller checks that the
    /// bursts are unchanged since `resumablePlan` was made.
    func resume(navigation: AIAssessmentNavigation, isStillCurrent: @escaping @MainActor () -> Bool) {
        guard canResume, let plan = resumablePlan else { return }
        lastStart = .now
        guard let qwen, unavailableReason == nil else {
            phase = .failed(unavailableReason ?? String(localized: "The Qwen assessment model is unavailable."))
            return
        }
        guard isStillCurrent() else {
            discardResumableRun()
            phase = .failed(String(localized: "The bursts changed since the run was cancelled. Start a new assessment."))
            return
        }
        guard acquireLease() else { return }
        scope = plan.scope
        launch(plan, qwen: qwen, navigation: navigation, isStillCurrent: isStillCurrent)
    }

    /// Forgets the run that could be continued, for example when the bursts change.
    func discardResumableRun() {
        guard !isRunning else { return }
        resumablePlan = nil
        finishedGroupIDs = []
        softCheckBursts = []
        currentItems = nil
    }

    /// Forgets the last run completely, because its comments are deleted.
    func forgetLastRun() {
        guard !isRunning else { return }
        discardResumableRun()
        runContext = nil
        lastStart = nil
        softCheckNote = nil
        completedBursts = 0
        totalBursts = 0
        assessedPhotos = 0
        failedPhotos = 0
        phase = .idle
    }

    private var leaseRunID: UUID?

    private func acquireLease() -> Bool {
        let runID = UUID()
        do {
            try lease.acquire(runID)
        } catch {
            phase = .failed(String(localized: "Another AI task is running. Try again when it finishes."))
            return false
        }
        leaseRunID = runID
        lease.invalidateOwner = { [weak self] in self?.cancel() }
        return true
    }

    private func launch(
        _ plan: Plan, qwen: any MCPPhotoAssessing, navigation: AIAssessmentNavigation,
        isStillCurrent: @escaping @MainActor () -> Bool,
    ) {
        guard let runID = leaseRunID else { return }
        // Until the run finishes, a cancel or an interruption can continue it.
        resumablePlan = plan
        currentGroupID = nil
        phase = .preparing

        task = Task { [weak self] in
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep], reason: "RawCull burst AI assessment",
            )
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                self?.lease.release(runID)
                self?.task = nil
            }
            await self?.run(plan, runID: runID, qwen: qwen, navigation: navigation, isStillCurrent: isStillCurrent)
        }
    }

    func cancel() {
        guard isRunning, let task else { return }
        phase = .cancelling
        task.cancel()
    }

    private func run(
        _ plan: Plan, runID: UUID, qwen: any MCPPhotoAssessing, navigation: AIAssessmentNavigation,
        isStillCurrent: @escaping @MainActor () -> Bool,
    ) async {
        defer {
            currentGroupID = nil
            if phase == .finished {
                resumablePlan = nil
                finishedGroupIDs = []
                softCheckBursts = []
            }
        }
        guard await checkSoftFrames(plan, runID: runID, isStillCurrent: isStillCurrent) else { return }
        let plan = isStillCurrent() ? rankedAgain(plan) : plan
        resumablePlan = plan
        if await qwen.assessmentIdentity() == nil {
            await lease.refreshModels(for: runID, prepareModel)
        }
        guard let identity = await qwen.assessmentIdentity() else {
            phase = .failed(String(localized: "The Qwen model could not be loaded. Check AI models in Settings."))
            return
        }
        if !Task.isCancelled {
            phase = .running
        }
        for item in plan.items where !finishedGroupIDs.contains(item.groupID) {
            guard !Task.isCancelled else { break }
            guard isStillCurrent() else {
                resumablePlan = nil
                finishedGroupIDs = []
                softCheckBursts = []
                phase = .failed(String(localized: "The bursts changed during the run. Results so far are kept."))
                return
            }
            currentGroupID = item.groupID
            do {
                let result = try await assess(item, runID: runID, model: identity, qwen: qwen)
                assessedPhotos += result.assessedCount
                failedPhotos += result.failedCount
                if result.assessedCount > 0 {
                    navigation.appendSessionEntry(Self.entry(for: item, result: result, plan: plan, runID: runID))
                }
            } catch is CancellationError {
                break
            } catch {
                Logger.process.error("Burst AI assessment stopped: \(error.localizedDescription, privacy: .public)")
                phase = .failed(String(localized: "The assessment stopped: the Qwen model changed or became unavailable. Continue to assess the rest."))
                return
            }
            finishedGroupIDs.insert(item.groupID)
            completedBursts += 1
        }
        phase = Task.isCancelled || phase == .cancelling ? .cancelled : .finished
    }

    /// The same bursts in the same order, with their present ranking.
    private func rankedAgain(_ plan: Plan) -> Plan {
        guard let currentItems else { return plan }
        let items = Dictionary(currentItems().map { ($0.groupID, $0) }, uniquingKeysWith: { first, _ in first })
        return Plan(
            catalog: plan.catalog, catalogName: plan.catalogName, generation: plan.generation,
            items: plan.items.map { items[$0.groupID] ?? $0 }, scope: plan.scope,
        )
    }

    /// Runs the soft-frame check on the bursts waiting for it. Returns false when the run
    /// should stop: it was cancelled or the bursts changed. A missing or failing SAM 3 model
    /// doesn't stop the assessment; the completion message says the check was skipped.
    private func checkSoftFrames(_ plan: Plan, runID: UUID, isStillCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        // With nothing to check, the Qwen loop handles a cancel as before.
        guard let softFrameCheck, !softCheckBursts.isEmpty else { return true }
        guard !Task.isCancelled else {
            phase = .cancelled
            return false
        }
        phase = .checkingSoftFrames
        let batch = SoftFrameCheck.Batch(
            scope: plan.scope == .closestCalls ? .closestCalls : .all,
            catalog: plan.catalog, generation: plan.generation,
        )
        let outcome = await softFrameCheck.checkForAssessment(
            softCheckBursts, batch: batch, owner: runID, isStillCurrent: isStillCurrent,
        )
        switch outcome {
        case .finished:
            softCheckBursts = []
            phase = .preparing
            return true

        case let .failed(message) where isStillCurrent():
            Logger.process.warning("Burst AI assessment: soft-frame check skipped: \(message, privacy: .public)")
            softCheckBursts = []
            softCheckNote = String(localized: "Soft frames were not checked.") + " " + message
            phase = .preparing
            return true

        case .failed:
            resumablePlan = nil
            finishedGroupIDs = []
            softCheckBursts = []
            phase = .failed(String(localized: "The bursts changed during the run. Results so far are kept."))
            return false

        default:
            phase = .cancelled
            return false
        }
    }

    /// Mirrors `MCPAnalysisController.assessFollowUp` for one burst.
    private func assess(
        _ item: Item, runID: UUID, model identity: QwenInferenceRuntime.Identity, qwen: any MCPPhotoAssessing,
    ) async throws -> MCPPhotoAssessmentResult {
        let byID = Dictionary(item.frames.map { ($0.photoID, $0) }, uniquingKeysWith: { first, _ in first })
        var outcomes: [MCPPhotoAssessmentResult.Photo] = []
        for id in item.targets {
            try Task.checkCancellation()
            let rank = byID[id]?.rank
            let started = ContinuousClock.now
            guard let frame = byID[id],
                  let image = await RawParserKitImageLoader.shared.thumbnailCGImage(for: frame.url, maxPixelSize: 2048)
            else {
                outcomes.append(.init(photoId: id, errorCode: "unreadablePhoto", sourceRank: rank))
                continue
            }
            do {
                let assessment = try await qwen.assessForMCP(rubric: Self.rubric, image: image, identity: identity)
                outcomes.append(.init(
                    photoId: id, assessedImage: .init(width: image.width, height: image.height),
                    findings: assessment.mcpFindings(for: Self.rubric), sourceRank: rank,
                ))
                recordTime(since: started)
            } catch QwenModelError.invalidStructuredResponse {
                outcomes.append(.init(photoId: id, errorCode: "invalidAssessment", sourceRank: rank))
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as QwenInferenceRuntime.MCPAssessmentError {
                throw error
            } catch {
                outcomes.append(.init(photoId: id, errorCode: "inferenceFailed", sourceRank: rank))
            }
        }
        let assessed = outcomes.count { $0.findings != nil }
        return .init(
            requestId: UUID(), sourceJobId: runID, model: identity.name,
            assessedCount: assessed, failedCount: outcomes.count - assessed, photos: outcomes,
            burstId: Self.burstID(runID: runID, groupID: item.groupID), burstFrameCount: item.frames.count,
        )
    }

    nonisolated static func burstID(runID: UUID, groupID: Int) -> String {
        "\(runID.uuidString):\(groupID)"
    }

    static func entry(
        for item: Item, result: MCPPhotoAssessmentResult, plan: Plan, runID: UUID,
    ) -> AIAssessmentEntry {
        let outcomes = Dictionary(result.photos.map { ($0.photoId, $0) }, uniquingKeysWith: { first, _ in first })
        let request = AnalysisJobStore.FollowUpRequest(
            id: result.requestId, catalogID: runID, sourceJobID: runID,
            target: .burst(burstID(runID: runID, groupID: item.groupID)), rubric: rubric,
        )
        return AIAssessmentEntry(
            request: request, requestedAt: .now, catalogName: plan.catalogName, burstNumber: item.groupID,
            burstConfidence: item.confidence, result: result,
            frames: item.frames.map { .init(id: $0.photoID, source: $0.photo, rank: $0.rank, outcome: outcomes[$0.photoID]) },
            recommendation: item.recommended,
            alternate: item.alternate == item.recommended ? nil : item.alternate,
            sessionCatalog: plan.catalog,
        )
    }
}
