//
//  ScanAndExtractJPGs.swift
//  RawCull
//

import CoreGraphics
import Foundation
import OSLog

actor ScanAndExtractJPGs {
    private var extractTask: Task<Int, Never>?
    /// Each run has its own actor, so a cancel stays in force even when it
    /// arrives before the task exists.
    private var isCancelled = false
    private var completedCount = 0
    private var fileHandlers: FileHandlers?

    private var processingTimes: [TimeInterval] = []
    private var totalFilesToProcess = 0
    private var lastItemTime: Date?

    private let urls: [URL]
    private let fullSizeCache: FullSizeJPGDiskCache
    private let rawLoader: any RawImageLoading

    private static let minimumSamplesBeforeEstimation = 10

    init(
        urls: [URL],
        fullSizeCache: FullSizeJPGDiskCache? = nil,
        rawLoader: any RawImageLoading = RawParserKitImageLoader.shared,
    ) {
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.init()")
        self.urls = urls
        self.fullSizeCache = fullSizeCache ?? SharedMemoryCache.shared.fullSizeJPGDiskCache
        self.rawLoader = rawLoader
    }

    func setFileHandlers(_ fileHandlers: FileHandlers) {
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.setFileHandlers()")
        self.fileHandlers = fileHandlers
    }

    func cancelExtraction() {
        isCancelled = true
        extractTask?.cancel()
        extractTask = nil
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.cancelExtraction()")
    }

    @discardableResult
    func extractCatalogJPGs() async -> Int {
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.extractCatalogJPGs()")
        extractTask?.cancel()

        let access = await RawCullCatalogAccess.shared.retainAccess(for: urls)
        guard !isCancelled else { return 0 }
        let task = Task<Int, Never> {
            defer { withExtendedLifetime(access) {} }
            completedCount = 0
            processingTimes = []
            lastItemTime = nil
            totalFilesToProcess = urls.count

            await fileHandlers?.maxfilesHandler(urls.count)

            return await withTaskGroup(of: Void.self) { group in
                let maxConcurrent = RawImageLoadingConcurrency.batchExtractionLimit

                for (index, url) in urls.enumerated() {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }

                    if index >= maxConcurrent {
                        await group.next()
                    }

                    group.addTask {
                        await self.processSingleFile(url)
                    }
                }

                await group.waitForAll()
                return completedCount
            }
        }

        extractTask = task
        return await task.value
    }

    private func processSingleFile(_ url: URL) async {
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.processSingleFile()")
        if Task.isCancelled {
            return
        }

        if await fullSizeCache.contains(for: url) {
            let newCount = incrementAndGetCount()
            notifyFileHandler(newCount)
            updateEstimatedTime(itemsProcessed: newCount)
            return
        }

        if Task.isCancelled {
            return
        }

        guard let extracted = await rawLoader.previewCGImage(for: url) else {
            let newCount = incrementAndGetCount()
            notifyFileHandler(newCount)
            updateEstimatedTime(itemsProcessed: newCount)
            return
        }

        if Task.isCancelled {
            return
        }

        guard let jpegData = FullSizeJPGDiskCache.jpegData(from: extracted) else {
            let newCount = incrementAndGetCount()
            notifyFileHandler(newCount)
            updateEstimatedTime(itemsProcessed: newCount)
            return
        }

        await fullSizeCache.save(jpegData, for: url)

        let newCount = incrementAndGetCount()
        notifyFileHandler(newCount)
        updateEstimatedTime(itemsProcessed: newCount)
    }

    private func notifyFileHandler(_ count: Int) {
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.notifyFileHandler()")
        let handler = fileHandlers?.fileHandler
        Task { @MainActor in handler?(count) }
    }

    private func updateEstimatedTime(itemsProcessed: Int) {
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.updateEstimatedTime()")
        let now = Date()

        if let lastTime = lastItemTime {
            processingTimes.append(now.timeIntervalSince(lastTime))
        }
        lastItemTime = now

        if itemsProcessed >= Self.minimumSamplesBeforeEstimation, !processingTimes.isEmpty {
            let recentTimes = processingTimes.suffix(min(10, processingTimes.count))
            let avgSecondsPerCompletion = recentTimes.reduce(0, +) / Double(recentTimes.count)
            let remainingItems = totalFilesToProcess - itemsProcessed
            let estimatedSeconds = Int(avgSecondsPerCompletion * Double(remainingItems))
            let handler = fileHandlers?.estimatedTimeHandler
            Task { @MainActor in handler?(estimatedSeconds) }
        }
    }

    private func incrementAndGetCount() -> Int {
        Logger.process.debugMessageOnly("ScanAndExtractJPGs.incrementAndGetCount()")
        completedCount += 1
        return completedCount
    }
}
