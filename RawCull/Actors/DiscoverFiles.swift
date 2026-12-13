//
//  DiscoverFiles.swift
//  RawCull
//
//  Created by Thomas Evensen on 26/01/2026.
//

import AppKit
import Foundation
import OSLog
import RawParserKit

struct DiscoverFiles {
    nonisolated func discoverFiles(at catalogURL: URL, recursive: Bool) async -> [URL] {
        await Task(priority: .utility) { @concurrent in
            let supported: Set<String> = RawFormatRegistry.allExtensions
            let fileManager = FileManager.default
            var urls: [URL] = []

            guard let enumerator = fileManager.enumerator(
                at: catalogURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                // Like ScanFiles: hidden files (AppleDouble ._X.ARW) are never queued.
                options: recursive ? [.skipsHiddenFiles] : [.skipsHiddenFiles, .skipsSubdirectoryDescendants],
            ) else { return urls }

            while let fileURL = enumerator.nextObject() as? URL {
                guard !Task.isCancelled else { return urls }
                if supported.contains(fileURL.pathExtension.lowercased()) {
                    urls.append(fileURL)
                }
            }
            return urls
        }.value
    }
}
