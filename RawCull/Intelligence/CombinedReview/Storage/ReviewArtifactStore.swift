import CryptoKit
import Foundation
import OSLog

nonisolated struct ReviewStorageEnvelopeV1<Value: Codable & Sendable>: Codable, Sendable {
    let schemaVersion: Int
    let kind: String
    let producerPipelineVersion: String
    let compatibility: ReviewCompatibility
    let value: Value
}

nonisolated struct ReviewEnvelopeHeader: Decodable {
    let schemaVersion: Int
    let kind: String
    let producerPipelineVersion: String
}

actor ReviewArtifactStore {
    nonisolated let root: URL
    let maximumInputBytes: Int
    /// Inputs written or read since the active run began are never evicted, even
    /// when they alone exceed the limit; the next run can evict them.
    private var protectedSince: Date?

    init(root: URL? = nil, maximumInputBytes: Int = 256_000_000) {
        self.root = root ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("RawCull/AnalysisArtifacts/CombinedReview")
        self.maximumInputBytes = max(0, maximumInputBytes)
    }

    func protectInputsOfNewRun() {
        protectedSince = Date()
    }

    func saveManifest(_ manifest: CombinedReviewRunV1) throws {
        try manifest.validate()
        let envelope = ReviewStorageEnvelopeV1(schemaVersion: 1, kind: "run", producerPipelineVersion: manifest.snapshot.pipelineVersion,
                                               compatibility: ReviewCompatibility(fields: ["run": manifest.snapshot.id.uuidString]), value: manifest)
        try write(envelope, to: manifestURL(manifest.snapshot.id))
    }

    func latestManifest() throws -> CombinedReviewRunV1? {
        let directory = root.appendingPathComponent("runs")
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        // Creation order survives copies, restores and later writes to older runs.
        return try historyManifests().first
    }

    func historyManifests() throws -> [CombinedReviewRunV1] {
        let directory = root.appendingPathComponent("runs")
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .compactMap { url in
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
                do {
                    return try loadManifest(id)
                } catch {
                    // Skipped, not deleted: an older run may now appear as the latest.
                    Logger.process.warning("ReviewArtifactStore: skipping unreadable run \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }
            .sorted {
                if $0.snapshot.created != $1.snapshot.created {
                    return $0.snapshot.created > $1.snapshot.created
                }
                return $0.snapshot.id.uuidString > $1.snapshot.id.uuidString
            }
    }

    func loadManifest(_ id: UUID) throws -> CombinedReviewRunV1 {
        let data = try readHeader(at: manifestURL(id), kind: "run")
        let envelope = try JSONDecoder().decode(ReviewStorageEnvelopeV1<CombinedReviewRunV1>.self, from: data)
        guard envelope.value.snapshot.id == id, envelope.producerPipelineVersion == envelope.value.snapshot.pipelineVersion else { throw ReviewRunError.corrupt }
        try envelope.value.validate()
        return envelope.value
    }

    /// Synchronous actor transaction: cancellation checked before the completed
    /// artifact is committed, then manifest written without a suspension point.
    func commit(_ artifact: ReviewStageArtifact, manifest: CombinedReviewRunV1) throws {
        try Task.checkCancellation()
        guard let item = manifest.work.first(where: { $0.id == artifact.workID }), item.state == .completed,
              item.compatibility == artifact.compatibility, item.artifactKey == artifactKey(artifact.workID, compatibility: artifact.compatibility)
        else {
            throw ReviewRunError.incompatible
        }
        let envelope = ReviewStorageEnvelopeV1(schemaVersion: 1, kind: "stage", producerPipelineVersion: manifest.snapshot.pipelineVersion,
                                               compatibility: artifact.compatibility, value: artifact)
        try write(envelope, to: artifactURL(item.artifactKey ?? ""))
        try saveManifest(manifest)
    }

    nonisolated func artifactKey(_ id: ReviewWorkID, compatibility: ReviewCompatibility) -> String {
        ReviewCompatibility.digest("\(id.rawValue)|\(compatibility.key)")
    }

    func loadArtifact(key: String, expected: ReviewCompatibility) throws -> ReviewStageArtifact {
        let data = try readHeader(at: artifactURL(key), kind: "stage")
        let envelope = try JSONDecoder().decode(ReviewStorageEnvelopeV1<ReviewStageArtifact>.self, from: data)
        guard envelope.compatibility == expected, envelope.value.compatibility == expected,
              expected.fields["pipeline"] == nil || expected.fields["pipeline"] == envelope.producerPipelineVersion else { throw ReviewRunError.incompatible }
        return envelope.value
    }

    func validArtifactKeys(for manifest: CombinedReviewRunV1) -> Set<String> {
        Set(manifest.work.compactMap { item in
            guard let key = item.artifactKey, let artifact = try? loadArtifact(key: key, expected: item.compatibility),
                  artifact.workID == item.id, hasRequiredInputs(artifact, stage: item.stage) else { return nil }
            return key
        })
    }

    /// Masks retained with a segmentation stage are required evidence, not an
    /// optional cache: measurement reads them back on resume. A stage whose
    /// referenced masks were evicted or cleared is invalid so it is re-run.
    private func hasRequiredInputs(_ artifact: ReviewStageArtifact, stage: ReviewStage) -> Bool {
        guard stage == .segmentation else { return true }
        // Concept stages store subject records; the head query wraps them.
        let decoder = JSONDecoder()
        let records: [ReviewSubjectRecord]
        if let subjects = try? decoder.decode([ReviewSubjectRecord].self, from: artifact.payload) {
            records = subjects
        } else if let heads = try? decoder.decode(CombinedReviewHeadCandidates.self, from: artifact.payload) {
            records = heads.records
        } else {
            return false
        }
        // An available subject is measured from its stored mask, so it needs one.
        return records.allSatisfy { record in
            guard record.availability == .available else { return true }
            guard let key = record.maskInputReference else { return false }
            guard hasInput(key) else { return false }
            // The run reads this later, so count it as used now.
            touchInput(key)
            return true
        }
    }

    private func hasInput(_ key: String) -> Bool {
        isKey(key) && FileManager.default.fileExists(atPath: root.appendingPathComponent("inputs/\(key).png").path)
    }

    private func touchInput(_ key: String) {
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: root.appendingPathComponent("inputs/\(key).png").path,
        )
    }

    func retainInput(_ data: Data) throws -> String {
        guard data.count <= maximumInputBytes else { throw ReviewRunError.storageLimit }
        let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let directory = root.appendingPathComponent("inputs")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(key + ".png")
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        try evictInputs()
        return key
    }

    func input(_ key: String) throws -> Data {
        guard isKey(key) else { throw ReviewRunError.corrupt }
        let url = root.appendingPathComponent("inputs/\(key).png")
        let data = try Data(contentsOf: url)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == key else { throw ReviewRunError.corrupt }
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    /// Stored apart from accepted stage evidence. Compact metadata in the manifest is authoritative.
    func retainRejectedResponse(_ response: ReviewRejectedResponse) throws -> String {
        guard response.text.utf8.count <= ReviewDiagnosticLimits.perResponseBytes else { throw ReviewRunError.storageLimit }
        let key = ReviewCompatibility.digest(response.runID.uuidString + "|" + response.workID.rawValue)
        let envelope = ReviewStorageEnvelopeV1(schemaVersion: 1, kind: "rejectedResponse", producerPipelineVersion: ReviewPipelineContract.version,
                                               compatibility: .init(fields: ["run": response.runID.uuidString]), value: response)
        try write(envelope, to: root.appendingPathComponent("rejected/\(key).json"))
        return key
    }

    /// Bytes of the response already kept for this work item, which a new one replaces.
    func retainedResponseBytes(runID: UUID, workID: ReviewWorkID) -> Int {
        let key = ReviewCompatibility.digest(runID.uuidString + "|" + workID.rawValue)
        return (try? rejectedResponse(key).text.utf8.count) ?? 0
    }

    func rejectedResponse(_ key: String) throws -> ReviewRejectedResponse {
        guard isKey(key) else { throw ReviewRunError.corrupt }
        let data = try readHeader(at: root.appendingPathComponent("rejected/\(key).json"), kind: "rejectedResponse")
        let value = try JSONDecoder().decode(ReviewStorageEnvelopeV1<ReviewRejectedResponse>.self, from: data).value
        guard value.text.utf8.count <= ReviewDiagnosticLimits.perResponseBytes,
              key == ReviewCompatibility.digest(value.runID.uuidString + "|" + value.workID.rawValue) else { throw ReviewRunError.corrupt }
        return value
    }

    func clearRejectedResponses() throws {
        let directory = root.appendingPathComponent("rejected")
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func usage() throws -> Int {
        guard FileManager.default.fileExists(atPath: root.path), let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                                                                            options: [.skipsHiddenFiles]) else { return 0 }
        var bytes = 0
        for case let url as URL in files {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values.isRegularFile == true {
                bytes += values.fileSize ?? 0
            }
        }
        return bytes
    }

    func clearAll() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    func clearInputs() throws {
        let directory = root.appendingPathComponent("inputs")
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func evictInputs() throws {
        let urls = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("inputs"), includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        let entries = try urls.map { url in try (url, url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])) }
            .sorted { ($0.1.contentModificationDate ?? .distantPast) < ($1.1.contentModificationDate ?? .distantPast) }
        var total = entries.reduce(0) { $0 + ($1.1.fileSize ?? 0) }
        for entry in entries where total > maximumInputBytes {
            if let protectedSince, (entry.1.contentModificationDate ?? .distantPast) >= protectedSince { break }
            try FileManager.default.removeItem(at: entry.0)
            total -= entry.1.fileSize ?? 0
        }
    }

    private func write(_ envelope: ReviewStorageEnvelopeV1<some Any>, to url: URL) throws {
        guard envelope.schemaVersion == 1, ["run", "stage", "rejectedResponse"].contains(envelope.kind),
              !envelope.producerPipelineVersion.isEmpty else { throw ReviewRunError.corrupt }
        if FileManager.default.fileExists(atPath: url.path) {
            // Never overwrite a newer schema or another kind of record. A file that cannot
            // be decoded at all is corrupt and is replaced, or every retry would fail.
            do {
                _ = try readHeader(at: url, kind: envelope.kind)
            } catch is DecodingError {
                Logger.process.warning("ReviewArtifactStore: replacing undecodable \(url.lastPathComponent, privacy: .public)")
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(envelope).write(to: url, options: .atomic)
    }

    private func readHeader(at url: URL, kind: String) throws -> Data {
        let data = try Data(contentsOf: url)
        let header = try JSONDecoder().decode(ReviewEnvelopeHeader.self, from: data)
        guard header.schemaVersion == 1 else { throw ReviewRunError.unsupportedVersion(header.schemaVersion) }
        guard header.kind == kind else { throw ReviewRunError.corrupt }
        return data
    }

    private func manifestURL(_ id: UUID) -> URL {
        root.appendingPathComponent("runs/\(id.uuidString).json")
    }

    private func artifactURL(_ key: String) -> URL {
        root.appendingPathComponent("stages/\(ReviewCompatibility.digest(key)).json")
    }

    private func isKey(_ key: String) -> Bool {
        key.count == 64 && key.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}
