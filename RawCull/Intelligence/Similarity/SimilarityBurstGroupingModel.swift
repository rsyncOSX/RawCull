//
//  SimilarityBurstGroupingModel.swift
//  RawCull
//

import Foundation
import Observation
import OSLog
import PhotoAIContracts
import RawCullCore

/// Burst groups computed from similarity artifacts, and the state of the run
/// that computes them.
///
/// `SimilarityScoringModel` owns one of these as `burstGrouping` and starts
/// runs through its `groupBursts(files:configuration:)`, which supplies the
/// current embeddings and similarity service.
@Observable @MainActor
final class SimilarityBurstGroupingModel {
    /// Bumped whenever the groups or the lookup change. Part of
    /// `SimilarityScoringModel.gridContentRevision`.
    private(set) var contentRevision: UInt64 = 0

    /// Burst groups computed by sequential distance clustering.
    var burstGroups: [BurstGroup] = [] {
        didSet { contentRevision &+= 1 }
    }

    /// Quick lookup: fileID → group id.
    var burstGroupLookup: [UUID: Int] = [:] {
        didSet { contentRevision &+= 1 }
    }

    /// Distance threshold for burst clustering. Lower = tighter groups.
    var burstSensitivity: Float = 0.25
    /// When true, the grid renders a selected burst-group category instead of
    /// the burst-groups home view.
    var burstModeActive = false
    /// True while a grouping run is in progress.
    var isGrouping = false
    /// Per-boundary evidence from the latest burst grouping run.
    var burstBoundaryEvidence: [BurstBoundaryEvidence] = []

    @ObservationIgnored private var groupingTask: Task<BurstGroupingOutput?, Never>?
    @ObservationIgnored private var groupingGeneration = 0
    @ObservationIgnored private var adjacentDistanceCache: [String: Float] = [:]
    @ObservationIgnored private var adjacentDistanceCacheSignature = 0

    // MARK: - Lifecycle

    /// Cancel any run and clear every group. Used both when the user clears
    /// burst grouping and when the catalog resets.
    func reset() {
        groupingTask?.cancel()
        groupingTask = nil
        // Bump rather than zero: a continuation pending from before the reset
        // must never match the generation of a grouping started after it.
        groupingGeneration &+= 1
        burstGroups = []
        burstGroupLookup = [:]
        burstBoundaryEvidence = []
        burstModeActive = false
        isGrouping = false
        adjacentDistanceCache = [:]
        adjacentDistanceCacheSignature = 0
    }

    // MARK: - Grouping

    /// Cluster `files` into burst groups using a sequential O(n) distance pass.
    /// `files` must be sorted by effective capture time before calling.
    func group(
        files: [FileItem],
        artifacts snapshot: [UUID: SimilarityArtifact],
        service: any RawCullSimilarityServicing,
        configuration: BurstGroupingConfig? = nil,
    ) async {
        Logger.process.debugMessageOnly(
            "SimilarityBurstGroupingModel.group(): grouping \(files.count) files",
        )
        guard !files.isEmpty else {
            groupingTask?.cancel()
            groupingTask = nil
            burstGroups = []
            burstGroupLookup = [:]
            burstBoundaryEvidence = []
            Logger.process.debugMessageOnly(
                "SimilarityBurstGroupingModel.group(): cleared groups because no files were supplied",
            )
            return
        }

        groupingTask?.cancel()
        groupingTask = nil

        isGrouping = true
        groupingGeneration &+= 1
        let generation = groupingGeneration

        let config = configuration ?? BurstGroupingConfig(
            visualDistanceThreshold: burstSensitivity,
        )
        let signature = Self.cacheSignature(files: files, artifacts: snapshot)
        let cachedAdjacentDistances = adjacentDistanceCacheSignature == signature
            ? adjacentDistanceCache
            : [:]

        let work = Task { @concurrent () -> BurstGroupingOutput? in
            let eligibleRuns = files.split { snapshot[$0.id] == nil }
            var groups: [BurstGroup] = []
            var boundaryEvidence: [BurstBoundaryEvidence] = []

            for runSlice in eligibleRuns {
                guard !Task.isCancelled else { return nil }
                let run = Array(runSlice)
                // Partial distances would make the engine split at every
                // missing pair, so a cancelled computation publishes nothing.
                guard let adjacentDistances = Self.computeAdjacentDistances(
                    files: run,
                    artifacts: snapshot,
                    service: service,
                    cached: cachedAdjacentDistances,
                ) else { return nil }
                let output = BurstGroupingEngine.group(
                    files: run,
                    adjacentDistances: adjacentDistances,
                    config: config,
                )
                for group in output.groups {
                    groups.append(
                        BurstGroup(id: groups.count, fileIDs: group.fileIDs),
                    )
                }
                boundaryEvidence.append(contentsOf: output.boundaryEvidence)
            }
            guard !Task.isCancelled else { return nil }
            return BurstGroupingOutput(
                groups: groups,
                boundaryEvidence: boundaryEvidence,
            )
        }
        groupingTask = work

        let output = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }

        if groupingTask == work {
            groupingTask = nil
        }

        guard groupingGeneration == generation else { return }
        isGrouping = false
        guard !work.isCancelled, let output else { return }

        publish(groups: output.groups, boundaryEvidence: output.boundaryEvidence)
        adjacentDistanceCacheSignature = signature
        let eligibleCount = files.lazy.filter { snapshot[$0.id] != nil }.count
        let excludedCount = files.count - eligibleCount
        Logger.process.debugMessageOnly(
            "SimilarityBurstGroupingModel.group(): \(burstGroups.count) burst groups from "
                + "\(eligibleCount) similarity-indexed files; excluded \(excludedCount) files "
                + "without artifacts (threshold \(config.visualDistanceThreshold))",
        )
    }

    func applyCachedBurstAnalysis(_ snapshot: BurstAnalysisCacheSnapshot) {
        Logger.process.debugMessageOnly(
            "SimilarityBurstGroupingModel.applyCachedBurstAnalysis(): applying \(snapshot.groups.count) cached groups",
        )
        publish(groups: snapshot.groups, boundaryEvidence: snapshot.boundaryEvidence)
        adjacentDistanceCacheSignature = 0
    }

    /// Publish groups and evidence, and refill the adjacent-distance cache from
    /// the evidence. The caller sets the cache signature.
    private func publish(
        groups: [BurstGroup],
        boundaryEvidence: [BurstBoundaryEvidence],
    ) {
        burstGroups = groups
        burstGroupLookup = Dictionary(
            uniqueKeysWithValues: groups.flatMap { group in
                group.fileIDs.map { ($0, group.id) }
            },
        )
        burstBoundaryEvidence = boundaryEvidence
        adjacentDistanceCache = Dictionary(
            uniqueKeysWithValues: boundaryEvidence.compactMap { evidence in
                guard let distance = evidence.visualDistance else { return nil }
                return (
                    BurstPairKey.cacheKey(
                        previousID: evidence.previousID,
                        currentID: evidence.currentID,
                    ),
                    distance,
                )
            },
        )
    }

    // MARK: - Static helpers

    nonisolated static func computeAdjacentDistances(
        files: [FileItem],
        artifacts: [UUID: SimilarityArtifact],
        service: any RawCullSimilarityServicing,
        cached: [String: Float] = [:],
    ) -> [String: Float]? {
        guard files.count > 1 else { return Task.isCancelled ? nil : [:] }

        var distances = cached
        for index in files.indices.dropFirst() {
            if index & 0x3F == 0, Task.isCancelled {
                return nil
            }
            let previousID = files[index - 1].id
            let currentID = files[index].id
            let key = BurstPairKey.cacheKey(
                previousID: previousID,
                currentID: currentID,
            )
            if distances[key] != nil {
                continue
            }

            guard let previous = artifacts[previousID],
                  let current = artifacts[currentID]
            else { continue }

            do {
                if let distance = try service.distance(from: previous, to: current) {
                    distances[key] = distance
                }
            } catch {
                continue
            }
        }
        return Task.isCancelled ? nil : distances
    }

    private nonisolated static func cacheSignature(
        files: [FileItem],
        artifacts: [UUID: SimilarityArtifact],
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(files.count)
        for file in files {
            hasher.combine(file.id)
            guard let artifact = artifacts[file.id] else {
                hasher.combine(0)
                continue
            }
            hasher.combine(artifact.descriptor)
            hasher.combine(artifact.payload)
        }
        return hasher.finalize()
    }
}
