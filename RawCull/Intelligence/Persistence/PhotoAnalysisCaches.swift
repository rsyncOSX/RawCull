import Foundation

/// The small per-photo caches that their own loaders read and write: soft frames, detected
/// faces and eye states. Settings measures and deletes them together.
nonisolated struct PhotoAnalysisCaches: Sendable {
    let directories: [URL]

    init(directories: [URL] = [SoftFrameCache().directory, FaceEvidenceCache().directory, EyeStateCache().directory]) {
        self.directories = directories
    }

    @concurrent
    func usage() async -> Int {
        directories.reduce(0) { $0 + Self.usage(of: $1) }
    }

    @concurrent
    func clear() async throws {
        for directory in directories {
            try Self.remove(directory)
        }
    }

    static func usage(of directory: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
        )) ?? []
        return files.reduce(0) { total, file in
            total + ((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
    }

    /// The caches create their directory again on the next save.
    static func remove(_ directory: URL) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
