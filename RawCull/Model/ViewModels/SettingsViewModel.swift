//
//  SettingsViewModel.swift
//  RawCull
//
//  Created by Thomas Evensen on 05/02/2026.
//

import Foundation
import OSLog

private actor SettingsFileWriter {
    static let shared = SettingsFileWriter()

    /// Copies a file that could not be loaded beside itself before it is overwritten.
    func archiveUnreadable(_ fileURL: URL) {
        let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let archive = fileURL.deletingLastPathComponent().appendingPathComponent("settings-corrupt-\(timestamp).json")
        do {
            try FileManager.default.copyItem(at: fileURL, to: archive)
        } catch {
            Logger.process.warning("SettingsFileWriter: could not archive unreadable settings: \(error.localizedDescription)")
        }
    }

    func write(_ data: Data, to fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil,
        )
        try data.write(to: fileURL, options: .atomic)
    }
}

struct SettingsPersistenceFailure {
    enum Operation { case load, save }
    let operation: Operation
    let message: String
}

// Observable settings manager for app configuration
// Persists settings to JSON in Application Support directory

nonisolated enum CacheSettingsLimits {
    static let memoryMinMB = 1000
    static let memoryMaxMB = 8000
    static let gridMinMB = 400
    static let gridMaxMB = 2000

    static var defaultMemoryCacheSizeMB: Int {
        CacheRecommendationPolicy.defaultUserMaxLimits(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
        ).previewMB
    }

    static var defaultGridCacheSizeMB: Int {
        CacheRecommendationPolicy.defaultUserMaxLimits(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
        ).gridMB
    }
}

@Observable @MainActor
final class SettingsViewModel {
    @MainActor static let shared = SettingsViewModel()

    var persistenceFailure: SettingsPersistenceFailure?

    // MARK: - Initialization

    /// Retained so callers can `await ensureLoaded()` before reading settings.
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// The stored file could not be loaded, so the next save archives it first.
    @ObservationIgnored private var storedFileIsUnreadable = false

    init(settingsFileURL: URL? = nil, loadOnInit: Bool = true) {
        // Phase 1: all stored properties must be set before self can be captured.
        self.settingsFileURL = settingsFileURL
        loadTask = nil
        // Phase 2: self is now fully initialized — safe to capture in the Task closure.
        if loadOnInit {
            loadTask = Task {
                await self.loadSettings()
            }
        }
    }

    /// Awaits the initial settings load. Safe to call multiple times.
    func ensureLoaded() async {
        await loadTask?.value
    }

    // MARK: - Memory Cache Settings

    /// Maximum memory cache size in MB.
    var memoryCacheSizeMB: Int = CacheSettingsLimits.defaultMemoryCacheSizeMB

    /// Maximum grid (200px) memory cache size in MB.
    var gridCacheSizeMB: Int = CacheSettingsLimits.defaultGridCacheSizeMB

    // MARK: - Thumbnail Size Settings

    /// Grid thumbnail size in pixels (default: 100)
    var thumbnailSizeGrid: Int = 200
    /// Preview thumbnail size in pixels (default: 1024)
    var thumbnailSizePreview: Int = 1616
    /// Full size thumbnail in pixels (default: 8700)
    var thumbnailSizeFullSize: Int = 8700

    /// When enabled, bypasses the cached embedded-JPEG thumbnail and runs the zoom preview
    /// through a CIRAWFilter pipeline (demosaiced raw → noise reduction → small-radius
    /// unsharp + sharpenLuminance). See `ThumbnailSharpener.sharpenedPreview`. Default: false.
    var enableThumbnailSharpening: Bool = false
    /// Sharpening amount for the CIRAWFilter preview pipeline, 0.0–2.0 (default: 1.0).
    /// Drives `unsharpMask.intensity = amount * 0.4` and `sharpenLuminance.sharpness = amount * 0.3`.
    var thumbnailSharpenAmount: Float = 1.0

    // MARK: - Scoring Parameters

    /// Border inset fraction for sharpness scoring (default: 0.04)
    var scoringBorderInsetFraction: Float = 0.04
    /// Run subject classification pass during scoring (default: true)
    var scoringEnableSubjectClassification: Bool = true
    /// Weight for salient-region score vs full-frame score (default: 0.75)
    var scoringSalientWeight: Float = 0.75
    /// Subject size bonus multiplier (default: 0.1)
    var scoringSubjectSizeFactor: Float = 0.1
    /// Thumbnail pixel size used when decoding images for sharpness scoring (default: 1024)
    var scoringThumbnailMaxPixelSize: Int = SharpnessScoringSizeOption.minimumPixelSize
    /// Optional user intent preset used to tune sharpness scoring (default: Auto)
    var scoringPhotoType: SharpnessPhotoType = .auto
    /// Scoring quality/compute trade-off (default: Fast, preserves current speed)
    var scoringQuality: SharpnessScoringQuality = .fast
    /// Image source used for sharpness scoring (default: embedded camera preview)
    var scoringSource: SharpnessScoringSource = .embeddedPreview
    /// Score sharpness inside the subject's outline, found with SAM 3 (default: off)
    var scoringUsesOutline: Bool = false

    // MARK: - Focus Mask Parameters

    /// Pre-blur radius applied before Laplacian (default: 1.92)
    var focusMaskPreBlurRadius: Float = 1.92
    /// Laplacian threshold for focus detection (default: 0.46)
    var focusMaskThreshold: Float = 0.46
    /// Energy amplification multiplier (default: 7.62)
    var focusMaskEnergyMultiplier: Float = 7.62
    /// Erosion radius for noise removal (default: 0.0)
    var focusMaskErosionRadius: Float = 0.0
    /// Dilation radius for connecting regions (default: 0.0)
    var focusMaskDilationRadius: Float = 0.0
    /// Feather radius for mask edges (default: 0.5)
    var focusMaskFeatherRadius: Float = 0.5

    // MARK: - Private Properties

    private let settingsFileName = "settings.json"
    private let settingsFileURL: URL?

    private var settingsURL: URL {
        if let settingsFileURL {
            return settingsFileURL
        }
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let appFolder = appSupport.appendingPathComponent("RawCull", isDirectory: true)
        return appFolder.appendingPathComponent(settingsFileName)
    }

    // MARK: - Public Methods

    /// Load settings from JSON file
    func loadSettings() async {
        do {
            let fileURL = settingsURL

            // Create directory if it doesn't exist
            let dirURL = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: nil,
            )

            // If file doesn't exist, just use defaults
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                Logger.process.debugMessageOnly("Settings file not found, using defaults")
                persistenceFailure = nil
                storedFileIsUnreadable = false
                return
            }

            let data = try await Task.detached(priority: .utility) {
                try Data(contentsOf: fileURL)
            }.value
            let decoder = JSONDecoder()
            let savedSettings = try decoder.decode(SavedSettings.self, from: data)

            await MainActor.run {
                self.memoryCacheSizeMB = savedSettings.memoryCacheSizeMB
                self.gridCacheSizeMB = savedSettings.gridCacheSizeMB
                self.thumbnailSizeGrid = savedSettings.thumbnailSizeGrid
                self.thumbnailSizePreview = savedSettings.thumbnailSizePreview
                self.thumbnailSizeFullSize = savedSettings.thumbnailSizeFullSize
                self.enableThumbnailSharpening = savedSettings.enableThumbnailSharpening
                self.thumbnailSharpenAmount = savedSettings.thumbnailSharpenAmount
                self.scoringBorderInsetFraction = savedSettings.scoringBorderInsetFraction
                self.scoringEnableSubjectClassification = savedSettings.scoringEnableSubjectClassification
                self.scoringSalientWeight = savedSettings.scoringSalientWeight
                self.scoringSubjectSizeFactor = savedSettings.scoringSubjectSizeFactor
                self.scoringThumbnailMaxPixelSize = SharpnessScoringSizeOption.normalizedPixelSize(
                    savedSettings.scoringThumbnailMaxPixelSize,
                )
                self.scoringPhotoType = savedSettings.scoringPhotoType
                self.scoringQuality = savedSettings.scoringQuality
                self.scoringSource = savedSettings.scoringSource
                self.scoringUsesOutline = savedSettings.scoringUsesOutline
                self.focusMaskPreBlurRadius = savedSettings.focusMaskPreBlurRadius
                self.focusMaskThreshold = savedSettings.focusMaskThreshold
                self.focusMaskEnergyMultiplier = savedSettings.focusMaskEnergyMultiplier
                self.focusMaskErosionRadius = savedSettings.focusMaskErosionRadius
                self.focusMaskDilationRadius = savedSettings.focusMaskDilationRadius
                self.focusMaskFeatherRadius = savedSettings.focusMaskFeatherRadius
            }

            persistenceFailure = nil
            storedFileIsUnreadable = false
            Logger.process.debugMessageOnly("SettingsManager: Settings loaded successfully")
        } catch {
            storedFileIsUnreadable = true
            persistenceFailure = SettingsPersistenceFailure(operation: .load, message: error.localizedDescription)
            Logger.process.errorMessageOnly("Failed to load settings: \(error.localizedDescription)")
        }
    }

    /// Save settings to JSON file. Encodes on the MainActor then writes on a background thread.
    @discardableResult
    func saveSettings() async -> Bool {
        await ensureLoaded()

        do {
            validateSettings()

            let fileURL = settingsURL
            let settingsToSave = SavedSettings(
                memoryCacheSizeMB: memoryCacheSizeMB,
                gridCacheSizeMB: gridCacheSizeMB,
                thumbnailSizeGrid: thumbnailSizeGrid,
                thumbnailSizePreview: thumbnailSizePreview,
                thumbnailSizeFullSize: thumbnailSizeFullSize,
                enableThumbnailSharpening: enableThumbnailSharpening,
                thumbnailSharpenAmount: thumbnailSharpenAmount,
                scoringBorderInsetFraction: scoringBorderInsetFraction,
                scoringEnableSubjectClassification: scoringEnableSubjectClassification,
                scoringSalientWeight: scoringSalientWeight,
                scoringSubjectSizeFactor: scoringSubjectSizeFactor,
                scoringThumbnailMaxPixelSize: SharpnessScoringSizeOption.normalizedPixelSize(
                    scoringThumbnailMaxPixelSize,
                ),
                scoringPhotoType: scoringPhotoType,
                scoringQuality: scoringQuality,
                scoringSource: scoringSource,
                scoringUsesOutline: scoringUsesOutline,
                focusMaskPreBlurRadius: focusMaskPreBlurRadius,
                focusMaskThreshold: focusMaskThreshold,
                focusMaskEnergyMultiplier: focusMaskEnergyMultiplier,
                focusMaskErosionRadius: focusMaskErosionRadius,
                focusMaskDilationRadius: focusMaskDilationRadius,
                focusMaskFeatherRadius: focusMaskFeatherRadius,
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settingsToSave)

            // Offload blocking directory creation and file write to a background thread
            // to avoid stalling the MainActor. data and URLs are Sendable value types.
            if storedFileIsUnreadable {
                storedFileIsUnreadable = false
                await SettingsFileWriter.shared.archiveUnreadable(fileURL)
            }
            try await SettingsFileWriter.shared.write(data, to: fileURL)

            persistenceFailure = nil
            Logger.process.debugMessageOnly("Settings saved successfully")
            return true
        } catch {
            persistenceFailure = SettingsPersistenceFailure(operation: .save, message: error.localizedDescription)
            Logger.process.errorMessageOnly("Failed to save settings: \(error.localizedDescription)")
            return false
        }
    }

    func retryPersistence(_ operation: SettingsPersistenceFailure.Operation? = nil) async {
        switch operation ?? persistenceFailure?.operation {
        case .load: await loadSettings()
        case .save: await saveSettings()
        case nil: break
        }
    }

    /// Validate settings and warn about potentially aggressive values
    private func validateSettings() {
        // Check minimum safety threshold
        let minimumCacheMB = 500
        if memoryCacheSizeMB < minimumCacheMB {
            let message = "Cache size: \(self.memoryCacheSizeMB)MB is below " +
                "recommended minimum of \(minimumCacheMB)MB. Performance may suffer."
            Logger.process.errorMessageOnly("\(message)")
        }

        // Check if cache size exceeds 80% of available system memory (increased from 50%)
        // This allows 10GB caches on 16GB+ systems
        let availableMemory = ProcessInfo.processInfo.physicalMemory
        let availableMemoryMB = Int(availableMemory / (1024 * 1024))
        let memoryThresholdPercent = 80

        if memoryCacheSizeMB > availableMemoryMB * memoryThresholdPercent / 100 {
            let message = "Cache size: \(self.memoryCacheSizeMB)MB exceeds " +
                "\(memoryThresholdPercent)% of available system memory " +
                "(\(availableMemoryMB)MB). This may cause system memory pressure."
            Logger.process.errorMessageOnly("\(message)")
        }
    }

    func resetToDefaultsThumbnails() async {
        await MainActor.run {
            self.thumbnailSizeGrid = 200
            self.thumbnailSizePreview = 1616
            self.thumbnailSizeFullSize = 8700
        }
        await saveSettings()
    }

    /// Get a snapshot of current settings (safe to call from any context).
    /// Waits for the initial load, so callers never see the defaults instead of saved values.
    nonisolated func asyncgetsettings() async -> SavedSettings {
        await ensureLoaded()
        return await MainActor.run {
            SavedSettings(
                memoryCacheSizeMB: self.memoryCacheSizeMB,
                gridCacheSizeMB: self.gridCacheSizeMB,
                thumbnailSizeGrid: self.thumbnailSizeGrid,
                thumbnailSizePreview: self.thumbnailSizePreview,
                thumbnailSizeFullSize: self.thumbnailSizeFullSize,
                enableThumbnailSharpening: self.enableThumbnailSharpening,
                thumbnailSharpenAmount: self.thumbnailSharpenAmount,
                scoringBorderInsetFraction: self.scoringBorderInsetFraction,
                scoringEnableSubjectClassification: self.scoringEnableSubjectClassification,
                scoringSalientWeight: self.scoringSalientWeight,
                scoringSubjectSizeFactor: self.scoringSubjectSizeFactor,
                scoringThumbnailMaxPixelSize: SharpnessScoringSizeOption.normalizedPixelSize(
                    self.scoringThumbnailMaxPixelSize,
                ),
                scoringPhotoType: self.scoringPhotoType,
                scoringQuality: self.scoringQuality,
                scoringSource: self.scoringSource,
                scoringUsesOutline: self.scoringUsesOutline,
                focusMaskPreBlurRadius: self.focusMaskPreBlurRadius,
                focusMaskThreshold: self.focusMaskThreshold,
                focusMaskEnergyMultiplier: self.focusMaskEnergyMultiplier,
                focusMaskErosionRadius: self.focusMaskErosionRadius,
                focusMaskDilationRadius: self.focusMaskDilationRadius,
                focusMaskFeatherRadius: self.focusMaskFeatherRadius,
            )
        }
    }
}

// MARK: - Codable Model

struct SavedSettings: Codable {
    let memoryCacheSizeMB: Int
    let gridCacheSizeMB: Int

    let thumbnailSizeGrid: Int
    let thumbnailSizePreview: Int
    let thumbnailSizeFullSize: Int
    let enableThumbnailSharpening: Bool
    let thumbnailSharpenAmount: Float

    let scoringBorderInsetFraction: Float
    let scoringEnableSubjectClassification: Bool
    let scoringSalientWeight: Float
    let scoringSubjectSizeFactor: Float
    let scoringThumbnailMaxPixelSize: Int
    let scoringPhotoType: SharpnessPhotoType
    let scoringQuality: SharpnessScoringQuality
    let scoringSource: SharpnessScoringSource
    let scoringUsesOutline: Bool

    let focusMaskPreBlurRadius: Float
    let focusMaskThreshold: Float
    let focusMaskEnergyMultiplier: Float
    let focusMaskErosionRadius: Float
    let focusMaskDilationRadius: Float
    let focusMaskFeatherRadius: Float

    init(
        memoryCacheSizeMB: Int,
        gridCacheSizeMB: Int = CacheSettingsLimits.defaultGridCacheSizeMB,
        thumbnailSizeGrid: Int,
        thumbnailSizePreview: Int,
        thumbnailSizeFullSize: Int,
        enableThumbnailSharpening: Bool = false,
        thumbnailSharpenAmount: Float = 1.0,
        scoringBorderInsetFraction: Float = 0.04,
        scoringEnableSubjectClassification: Bool = true,
        scoringSalientWeight: Float = 0.75,
        scoringSubjectSizeFactor: Float = 0.1,
        scoringThumbnailMaxPixelSize: Int = SharpnessScoringSizeOption.minimumPixelSize,
        scoringPhotoType: SharpnessPhotoType = .auto,
        scoringQuality: SharpnessScoringQuality = .fast,
        scoringSource: SharpnessScoringSource = .embeddedPreview,
        scoringUsesOutline: Bool = false,
        focusMaskPreBlurRadius: Float = 1.92,
        focusMaskThreshold: Float = 0.46,
        focusMaskEnergyMultiplier: Float = 7.62,
        focusMaskErosionRadius: Float = 0.0,
        focusMaskDilationRadius: Float = 0.0,
        focusMaskFeatherRadius: Float = 0.5,
    ) {
        self.memoryCacheSizeMB = Self.clamp(memoryCacheSizeMB, CacheSettingsLimits.memoryMinMB ... CacheSettingsLimits.memoryMaxMB)
        self.gridCacheSizeMB = Self.clamp(gridCacheSizeMB, CacheSettingsLimits.gridMinMB ... CacheSettingsLimits.gridMaxMB)
        self.thumbnailSizeGrid = Self.clamp(thumbnailSizeGrid, 100 ... 300)
        self.thumbnailSizePreview = Self.clamp(thumbnailSizePreview, 1024 ... 1664)
        self.thumbnailSizeFullSize = thumbnailSizeFullSize > 0 ? min(thumbnailSizeFullSize, 20000) : 8700
        self.enableThumbnailSharpening = enableThumbnailSharpening
        self.thumbnailSharpenAmount = Self.clamp(thumbnailSharpenAmount, 0.0 ... 2.0)
        self.scoringBorderInsetFraction = Self.clamp(scoringBorderInsetFraction, 0.0 ... 0.10)
        self.scoringEnableSubjectClassification = scoringEnableSubjectClassification
        self.scoringSalientWeight = Self.clamp(scoringSalientWeight, 0.0 ... 1.0)
        self.scoringSubjectSizeFactor = Self.clamp(scoringSubjectSizeFactor, 0.0 ... 3.0)
        self.scoringPhotoType = scoringPhotoType
        self.scoringQuality = scoringQuality
        self.scoringSource = scoringSource
        self.scoringUsesOutline = scoringUsesOutline
        self.scoringThumbnailMaxPixelSize = SharpnessScoringSizeOption.normalizedPixelSize(
            scoringThumbnailMaxPixelSize,
        )
        self.focusMaskPreBlurRadius = Self.clamp(focusMaskPreBlurRadius, 0.3 ... 4.0)
        self.focusMaskThreshold = Self.clamp(focusMaskThreshold, 0.01 ... 0.70)
        self.focusMaskEnergyMultiplier = Self.clamp(focusMaskEnergyMultiplier, 1.0 ... 20.0)
        self.focusMaskErosionRadius = Self.clamp(focusMaskErosionRadius, 0.0 ... 2.0)
        self.focusMaskDilationRadius = Self.clamp(focusMaskDilationRadius, 0.0 ... 3.0)
        self.focusMaskFeatherRadius = max(focusMaskFeatherRadius, 0.0)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let scoringQuality = (try? c.decode(SharpnessScoringQuality.self, forKey: .scoringQuality)) ?? .fast
        try self.init(
            memoryCacheSizeMB: c.decode(Int.self, forKey: .memoryCacheSizeMB),
            gridCacheSizeMB: (try? c.decode(Int.self, forKey: .gridCacheSizeMB)) ?? CacheSettingsLimits.defaultGridCacheSizeMB,
            thumbnailSizeGrid: c.decode(Int.self, forKey: .thumbnailSizeGrid),
            thumbnailSizePreview: c.decode(Int.self, forKey: .thumbnailSizePreview),
            thumbnailSizeFullSize: c.decode(Int.self, forKey: .thumbnailSizeFullSize),
            enableThumbnailSharpening: (try? c.decode(Bool.self, forKey: .enableThumbnailSharpening)) ?? false,
            thumbnailSharpenAmount: (try? c.decode(Float.self, forKey: .thumbnailSharpenAmount)) ?? 1.0,
            scoringBorderInsetFraction: (try? c.decode(Float.self, forKey: .scoringBorderInsetFraction)) ?? 0.04,
            scoringEnableSubjectClassification: (try? c.decode(Bool.self, forKey: .scoringEnableSubjectClassification)) ?? true,
            scoringSalientWeight: (try? c.decode(Float.self, forKey: .scoringSalientWeight)) ?? 0.75,
            scoringSubjectSizeFactor: (try? c.decode(Float.self, forKey: .scoringSubjectSizeFactor)) ?? 0.1,
            scoringThumbnailMaxPixelSize: (try? c.decode(Int.self, forKey: .scoringThumbnailMaxPixelSize))
                ?? SharpnessScoringSizeOption.minimumPixelSize,
            scoringPhotoType: (try? c.decode(SharpnessPhotoType.self, forKey: .scoringPhotoType)) ?? .auto,
            scoringQuality: scoringQuality,
            scoringSource: (try? c.decode(SharpnessScoringSource.self, forKey: .scoringSource)) ?? .embeddedPreview,
            scoringUsesOutline: (try? c.decode(Bool.self, forKey: .scoringUsesOutline)) ?? false,
            focusMaskPreBlurRadius: (try? c.decode(Float.self, forKey: .focusMaskPreBlurRadius)) ?? 1.92,
            focusMaskThreshold: (try? c.decode(Float.self, forKey: .focusMaskThreshold)) ?? 0.46,
            focusMaskEnergyMultiplier: (try? c.decode(Float.self, forKey: .focusMaskEnergyMultiplier)) ?? 7.62,
            focusMaskErosionRadius: (try? c.decode(Float.self, forKey: .focusMaskErosionRadius)) ?? 0.0,
            focusMaskDilationRadius: (try? c.decode(Float.self, forKey: .focusMaskDilationRadius)) ?? 0.0,
            focusMaskFeatherRadius: (try? c.decode(Float.self, forKey: .focusMaskFeatherRadius)) ?? 0.5,
        )
    }

    private static func clamp<T: Comparable>(_ value: T, _ range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
