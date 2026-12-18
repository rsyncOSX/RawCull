import CryptoKit
import Foundation
import OSLog

/// The AI comments of in-app burst assessments, one file per catalog. They live in Application
/// Support and not in Caches, because the system may empty Caches and Qwen needs minutes to
/// write them again.
nonisolated struct AICommentStore: Sendable {
    private static let schemaVersion = 1

    private struct Record: Codable {
        let schemaVersion: Int
        let catalogPath: String
        let entries: [AIAssessmentEntry]
    }

    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("RawCull/AIComments", isDirectory: true)) {
        self.directory = directory
    }

    /// Empty when nothing is saved, or when the file can't be read.
    @concurrent
    func load(for catalog: URL) async -> [AIAssessmentEntry] {
        let url = recordURL(for: catalog)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
            guard record.schemaVersion == Self.schemaVersion, record.catalogPath == Self.path(of: catalog) else { return [] }
            return record.entries.map { entry in
                var entry = entry
                entry.sessionCatalog = catalog
                return entry
            }
        } catch {
            Logger.process.warning("AICommentStore: comments not read: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Replaces the catalog's comments. An empty list removes them.
    @concurrent
    func save(_ entries: [AIAssessmentEntry], for catalog: URL) async {
        let url = recordURL(for: catalog)
        do {
            guard !entries.isEmpty else {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                return
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let record = Record(schemaVersion: Self.schemaVersion, catalogPath: Self.path(of: catalog), entries: entries)
            try JSONEncoder().encode(record).write(to: url, options: .atomic)
        } catch {
            Logger.process.error("AICommentStore: comments not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    @concurrent
    func usage() async -> Int {
        PhotoAnalysisCaches.usage(of: directory)
    }

    /// Deletes the comments of every catalog.
    @concurrent
    func clear() async throws {
        try PhotoAnalysisCaches.remove(directory)
    }

    static func path(of catalog: URL) -> String {
        catalog.standardizedFileURL.path
    }

    private func recordURL(for catalog: URL) -> URL {
        let key = SHA256.hash(data: Data(Self.path(of: catalog).utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key).appendingPathExtension("json")
    }
}
