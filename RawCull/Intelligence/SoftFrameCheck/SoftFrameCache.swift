//
//  SoftFrameCache.swift
//  RawCull
//

import CryptoKit
import Foundation

/// Disposable on-disk cache of soft-frame measurements, one record per photo, like
/// `EyeStateCache`. A record can always be measured again from the photo.
nonisolated struct SoftFrameCache: Sendable {
    let directory: URL

    init(directory: URL = URL.cachesDirectory.appendingPathComponent("RawCull/SoftFrames", isDirectory: true)) {
        self.directory = directory
    }

    /// What a measurement depends on. A record with another signature is stale.
    struct Signature: Codable, Equatable, Sendable {
        let size: Int64
        let modified: TimeInterval
        let methodVersion: Int
        let model: String

        /// Changes with any of the measurements. Records from before the head was measured
        /// have 1, and from before the focus point was placed 101.
        static let currentMethodVersion = SubjectOutlineDetail.version * 10000
            + SubjectHeadDetail.version * 100 + FocusLanding.version

        /// Nil when the file can't be found.
        init?(url: URL, model: String, methodVersion: Int = currentMethodVersion) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date
            else { return nil }
            self.size = size.int64Value
            self.modified = modified.timeIntervalSince1970
            self.methodVersion = methodVersion
            self.model = model
        }
    }

    private struct Record: Codable {
        let signature: Signature
        let measurement: SubjectOutlineMeasurement
    }

    func load(for url: URL, signature: Signature) -> SubjectOutlineMeasurement? {
        guard let data = try? Data(contentsOf: recordURL(for: url)),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.signature == signature
        else { return nil }
        return record.measurement
    }

    func save(_ measurement: SubjectOutlineMeasurement, for url: URL, signature: Signature) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Record(signature: signature, measurement: measurement))
        try data.write(to: recordURL(for: url), options: .atomic)
    }

    /// Removes records not written for 30 days, like `EyeStateCache`.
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
