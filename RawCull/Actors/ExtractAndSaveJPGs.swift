//
//  ExtractAndSaveJPGs.swift
//  RawCull
//
//  Created by Thomas Evensen on 26/01/2026.
//

import CoreGraphics
import Foundation
import OSLog
import RawParserKit

nonisolated enum ExtractJPGExportMode: String, CaseIterable, Identifiable, Sendable {
    case embeddedJPG
    case demosaicedRAW

    var id: String {
        rawValue
    }

    var label: String {
        switch self {
        case .embeddedJPG: "Embedded JPG"
        case .demosaicedRAW: "Demosaiced RAW"
        }
    }
}

actor ExtractAndSaveJPGs {
    // Track the current preload task so we can cancel it

    private var extractJPEGSTask: Task<JPGExportResult, Never>?
    /// Each export has its own actor, so a cancel stays in force even when it
    /// arrives before the task exists.
    private var isCancelled = false
    private var successCount = 0
    private var completedCount = 0

    private var fileHandlers: FileHandlers?

    // Timing tracking for estimated completion
    private var processingTimes: [TimeInterval] = []
    private var totalFilesToProcess = 0
    private var estimationStartIndex = 10 // After 10 items, we can estimate

    private var filteredFilesURLs: [URL]?
    private let destinationCatalogURL: URL?
    private let exportMode: ExtractJPGExportMode
    private let embeddedExportLoader: any EmbeddedJPGExportLoading
    private let saveHandler: @Sendable (Data, URL, URL, ExtractJPGExportMode) async throws -> Void
    private var failures: [JPGExportFailure] = []

    /// Used in time remaining
    private var lastItemTime: Date?

    init(
        files: [FileItem],
        destinationCatalogURL: URL,
        exportMode: ExtractJPGExportMode,
        embeddedExportLoader: any EmbeddedJPGExportLoading = EmbeddedJPGExportLoader(),
        saveHandler: @escaping @Sendable (Data, URL, URL, ExtractJPGExportMode) async throws -> Void = {
            data, source, destination, mode in
            try await SaveJPGImage().save(
                data,
                originalURL: source,
                destinationCatalogURL: destination,
                exportMode: mode,
            )
        },
    ) {
        Logger.process.debugMessageOnly("ExtractAndSaveJPGs.init()")
        self.destinationCatalogURL = destinationCatalogURL
        self.exportMode = exportMode
        self.embeddedExportLoader = embeddedExportLoader
        self.saveHandler = saveHandler
        if !files.isEmpty {
            filteredFilesURLs = files.map(\.url)
        }
    }

    func setFileHandlers(_ fileHandlers: FileHandlers) {
        Logger.process.debugMessageOnly("ExtractAndSaveJPGs.setFileHandlers()")
        self.fileHandlers = fileHandlers
    }

    @discardableResult
    func extractAndSavejpgs() async -> JPGExportResult {
        Logger.process.debugMessageOnly("ExtractAndSaveJPGs.extractAndSavejpgs()")
        extractJPEGSTask?.cancel()

        if let filteredFilesURLs {
            let access = await RawCullCatalogAccess.shared.retainAccess(for: filteredFilesURLs)
            guard !isCancelled else { return JPGExportResult(succeeded: 0, failures: []) }
            let task = Task {
                defer { withExtendedLifetime(access) {} }
                successCount = 0
                completedCount = 0
                failures = []
                processingTimes = []
                // let urls = await DiscoverFiles().discoverFiles(at: catalogURL, recursive: false)
                totalFilesToProcess = filteredFilesURLs.count

                await fileHandlers?.maxfilesHandler(filteredFilesURLs.count)

                return await withTaskGroup(of: Void.self) { group in
                    let maxConcurrent = RawImageLoadingConcurrency.batchExtractionLimit

                    for (index, url) in filteredFilesURLs.enumerated() {
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }

                        if index >= maxConcurrent {
                            await group.next()
                        }

                        group.addTask {
                            await self.processSingleExtraction(url)
                        }
                    }

                    await group.waitForAll()
                    return JPGExportResult(succeeded: successCount, failures: failures)
                }
            }

            extractJPEGSTask = task
            return await task.value
        }

        return JPGExportResult(succeeded: 0, failures: [])
    }

    private func processSingleExtraction(_ url: URL) async {
        guard !Task.isCancelled else { return }
        let failureMessage = await exportFailureMessage(for: url)
        guard !Task.isCancelled else { return }

        if let failureMessage {
            failures.append(JPGExportFailure(
                fileName: url.lastPathComponent,
                message: failureMessage,
            ))
        } else {
            successCount += 1
        }

        completedCount += 1
        await fileHandlers?.fileHandler(completedCount)
        await updateEstimatedTime(itemsProcessed: completedCount)
    }

    private func exportFailureMessage(for url: URL) async -> String? {
        Logger.process.debugMessageOnly("ExtractAndSaveJPGs.exportFailureMessage()")
        let jpegData: Data
        switch exportMode {
        case .embeddedJPG:
            guard let data = await embeddedExportLoader.jpegData(for: url) else {
                return "Could not extract the embedded JPG preview."
            }
            jpegData = data

        case .demosaicedRAW:
            guard let data = try? await SonyRawFormat.createFullSizeJPEG(from: url, quality: 1.0) else {
                return "Could not decode and render the RAW image."
            }
            jpegData = data
        }

        guard !Task.isCancelled else { return nil }
        return await saveFailureMessage(jpegData, originalURL: url)
    }

    private func saveFailureMessage(_ jpegData: Data, originalURL: URL) async -> String? {
        Logger.process.debugMessageOnly("ExtractAndSaveJPGs.saveFailureMessage()")
        guard let destinationCatalogURL else {
            return "The destination folder is unavailable."
        }
        do {
            try await saveHandler(jpegData, originalURL, destinationCatalogURL, exportMode)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func updateEstimatedTime(itemsProcessed: Int) async {
        Logger.process.debugMessageOnly("ExtractAndSaveJPGs.updateEstimatedTime()")
        let now = Date()

        if let lastTime = lastItemTime {
            let delta = now.timeIntervalSince(lastTime)
            processingTimes.append(delta)
        }
        lastItemTime = now

        if itemsProcessed >= estimationStartIndex, !processingTimes.isEmpty {
            let recentTimes = processingTimes.suffix(min(10, processingTimes.count))
            let avgSecondsPerCompletion = recentTimes.reduce(0, +) / Double(recentTimes.count)
            let remainingItems = totalFilesToProcess - itemsProcessed
            let estimatedSeconds = Int(avgSecondsPerCompletion * Double(remainingItems))
            await fileHandlers?.estimatedTimeHandler(estimatedSeconds)
        }
    }

    func cancelExtractJPGSTask() {
        isCancelled = true
        extractJPEGSTask?.cancel()
        extractJPEGSTask = nil
        Logger.process.debugMessageOnly("ExtractAndSaveJPGs.cancelExtractJPGSTask()")
    }
}

nonisolated struct JPGExportFailure: Sendable, Equatable {
    let fileName: String
    let message: String
}

nonisolated struct JPGExportResult: Sendable, Equatable {
    let succeeded: Int
    let failures: [JPGExportFailure]
}
