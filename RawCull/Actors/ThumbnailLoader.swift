//
//  ThumbnailLoader.swift
//  RawCull
//
//  Created by Thomas Evensen on 07/03/2026.
//

import AppKit
import Foundation
import OSLog

/// ThumbnailLoader.swift - A shared, rate-limited thumbnail loader
actor ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private enum SlotAcquisition {
        case granted
        case cancelled
    }

    private let maxConcurrent = 6
    private var activeTasks = 0
    private var maxObservedActiveTasks = 0
    private var pendingContinuations: [(id: UUID, continuation: CheckedContinuation<SlotAcquisition, Never>)] = []

    /// The pixel size to request. A caller-supplied size wins; otherwise the
    /// current preview setting is read each time, so a Settings change applies
    /// without a relaunch. Loads are rate-limited, so this hop is cheap.
    func resolvedTargetSize(_ targetSize: Int) async -> Int {
        guard targetSize <= 0 else { return targetSize }
        return await MainActor.run { SettingsViewModel.shared.thumbnailSizePreview }
    }

    private func acquireSlot() async -> SlotAcquisition {
        Logger.process.debugMessageOnly("ThumbnailLoader.acquireSlot()")
        guard !Task.isCancelled else { return .cancelled }

        if activeTasks < maxConcurrent {
            activeTasks += 1
            maxObservedActiveTasks = max(maxObservedActiveTasks, activeTasks)
            return .granted
        }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                    return
                }
                pendingContinuations.append((id: id, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.removeAndResumePendingContinuation(id: id)
            }
        }
    }

    private func removeAndResumePendingContinuation(id: UUID) {
        if let index = pendingContinuations.firstIndex(where: { $0.id == id }) {
            let entry = pendingContinuations.remove(at: index)
            entry.continuation.resume(returning: .cancelled)
        }
    }

    private func releaseSlot() {
        Logger.process.debugMessageOnly("ThumbnailLoader.releaseSlot()")
        if let next = pendingContinuations.first {
            pendingContinuations.removeFirst()
            // Transfer this real slot directly to the next waiter. Keeping activeTasks
            // unchanged prevents a new caller from over-admitting before the waiter resumes.
            next.continuation.resume(returning: .granted)
            return
        }

        activeTasks = max(activeTasks - 1, 0)
    }

    func thumbnailLoader(file: FileItem, targetSize: Int) async -> NSImage? {
        // Logger.process.debugMessageOnly("ThumbnailLoader.thumbnailLoader()")
        // Resolve first: 0 asks for the preview size, not for the grid image.
        let requestedSize = await resolvedTargetSize(targetSize)

        // Fast path: return from dedicated 200px grid cache without acquiring a slot
        if requestedSize <= 200 {
            if let image = cachedGridImage(for: file.url) {
                return image
            }

            // Only grid misses for the catalog currently being preloaded wait.
            // AI indexing, semantic search, Deep Review, model downloads, and
            // requests for other catalogs never pass through this gate.
            guard await ThumbnailPreloadGate.shared.waitUntilGridDecodeIsAvailable(
                for: file.url,
            ), !Task.isCancelled else { return nil }

            if let image = cachedGridImage(for: file.url) {
                return image
            }
        }

        let acquisition = await acquireSlot()
        guard acquisition == .granted else { return nil }
        defer { releaseSlot() }

        guard !Task.isCancelled else { return nil }

        let cgThumb = await RequestThumbnail.shared.requestThumbnail(
            for: file.url,
            targetSize: requestedSize,
            purpose: .preview,
        )

        guard !Task.isCancelled else { return nil }

        if let cgThumb {
            return NSImage(cgImage: cgThumb, size: .zero)
        }
        return nil
    }

    private func cachedGridImage(for url: URL) -> NSImage? {
        let gridKey = ThumbnailCacheKey.resolve(
            for: url,
            purpose: .grid,
            requestedPixelSize: 200,
        )
        guard let gridKey else { return nil }
        return SharedMemoryCache.shared.gridObject(forKey: gridKey)?.image
    }

    /// Unblocks all continuations that are waiting for a concurrency slot as cancelled.
    func cancelAll() {
        Logger.process.debugMessageOnly("ThumbnailLoader.cancelAll()")
        for entry in pendingContinuations {
            entry.continuation.resume(returning: .cancelled)
        }
        pendingContinuations.removeAll()
    }

    #if DEBUG
        func slotSnapshotForTesting() -> (
            activeTasks: Int,
            pendingContinuations: Int,
            maxConcurrent: Int,
            maxObservedActiveTasks: Int,
        ) {
            (
                activeTasks: activeTasks,
                pendingContinuations: pendingContinuations.count,
                maxConcurrent: maxConcurrent,
                maxObservedActiveTasks: maxObservedActiveTasks,
            )
        }

        func acquireSlotForTesting() async -> Bool {
            await acquireSlot() == .granted
        }

        func releaseSlotForTesting() {
            releaseSlot()
        }
    #endif
}
