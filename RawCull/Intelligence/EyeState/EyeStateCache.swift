import CryptoKit
import Foundation

/// Disposable on-disk cache of eye states, alongside RawCull's `FaceEvidenceCache`.
/// Records hold measurements only and can always be recreated from the source file.
nonisolated struct EyeStateCache: Sendable {
    let directory: URL

    init(directory: URL = URL.cachesDirectory.appendingPathComponent("RawCull/EyeState", isDirectory: true)) {
        self.directory = directory
    }

    nonisolated struct Signature: Codable, Equatable, Sendable {
        /// RawCull's file identity for the source (`BurstCloseUpIdentity.revision`).
        let sourceRevision: String
        let algorithmVersion: Int
        let thresholds: EyeStateThresholds
        let landmarksRevision: Int
        let operatingSystem: String
        /// `EyeStateModel.identity`, or nil for aperture only.
        let model: String?
    }

    static func signature(sourceRevision: String, thresholds: EyeStateThresholds = .initial, model: String? = nil) -> Signature {
        Signature(
            sourceRevision: sourceRevision,
            algorithmVersion: EyeStateResult.algorithmVersion,
            thresholds: thresholds,
            landmarksRevision: EyeStateAnalyzer.landmarksRevision,
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            model: model,
        )
    }

    private struct Record: Codable {
        let signature: Signature
        let result: EyeStateResult
    }

    /// Returns a compatible record, or nil. Pass the face evidence's detector revision and
    /// preview size when known, so eye states never outlive the faces they were measured on.
    func load(for url: URL, signature: Signature, faceDetectorRevision: Int? = nil,
              previewWidth: Int? = nil, previewHeight: Int? = nil) -> EyeStateResult? {
        guard let data = try? Data(contentsOf: recordURL(for: url)),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.signature == signature,
              record.result.algorithmVersion == signature.algorithmVersion,
              record.result.thresholds == signature.thresholds,
              record.result.model == signature.model,
              faceDetectorRevision.map({ record.result.faceDetectorRevision == $0 }) ?? true,
              previewWidth.map({ record.result.previewWidth == $0 }) ?? true,
              previewHeight.map({ record.result.previewHeight == $0 }) ?? true
        else { return nil }
        return record.result
    }

    func save(_ result: EyeStateResult, for url: URL, signature: Signature) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Record(signature: signature, result: result))
        try data.write(to: recordURL(for: url), options: .atomic)
    }

    /// Removes records not written for 30 days, like `FaceEvidenceCache`.
    func pruneExpiredRecords(now: Date = .now) {
        let cutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let records = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles,
        ) else { return }
        for record in records where record.pathExtension == "json" {
            guard let values = try? record.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified < cutoff
            else { continue }
            try? FileManager.default.removeItem(at: record)
        }
    }

    private func recordURL(for url: URL) -> URL {
        let key = SHA256.hash(data: Data(url.standardizedFileURL.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key).appendingPathExtension("json")
    }
}
