import CryptoKit
import Foundation
@testable import RawCull
import Testing

@Suite("AI model downloads", .tags(.smoke))
struct RawCullAIModelDownloadsTests {
    @Test
    func `Production catalog includes only configured models`() throws {
        let catalog = RawCullAIModelDownloadCatalog.production
        let preparedCatalog = RawCullAIModelDownloadCatalog.prepared

        #expect(catalog.models.map(\.id) == [.clipDataComp, .sam3, .qwen3VL2B])
        #expect(preparedCatalog.models.map(\.id) == [
            .clipDataComp,
            .sam3,
            .qwen3VL2B
        ])
        #expect(RawCullAIModelInclusion.segmentationModels == [.sam3])
        #expect(
            catalog.descriptor(for: .clipDataComp)?.releaseReadiness.isReady
                == true,
        )
        #expect(
            catalog.descriptor(for: .clipDataComp)?.expectedArchiveSHA256
                == "994939e74dbbe9844214d509267642939f5ddc535ae3bce4be36c8855bdfa600",
        )
        #expect(
            catalog.descriptor(for: .clipDataComp)?.downloadByteCount
                == 282_967_354,
        )
        #expect(
            catalog.descriptor(for: .clipDataComp)?.installedByteCount
                == 307_800_172,
        )
        #expect(
            RawCullAIModelDownloadSource.selfHosted(
                manifestURL: RawCullAIModelDownloadSource
                    .productionManifestURL,
            ).isConfigured,
        )
        #expect(RawCullAIModelDownloadSource.appleHosted.isConfigured)

        let sam3 = try #require(preparedCatalog.descriptor(for: .sam3))
        #expect(sam3.upstreamRevision == "3c879f39826c281e95690f02c7821c4de09afae7")
        #expect(sam3.assetPackModelPath == "Models/SAM3")
        #expect(
            sam3.expectedArchiveSHA256
                == "08c9a4f58242d6eecaa322d65521fd788589ea682aa92a5cea03fa1e2f2681d4",
        )
        #expect(sam3.downloadByteCount == 1_542_689_931)
        #expect(sam3.installedByteCount == 1_667_570_378)
        #expect(sam3.releaseReadiness.isReady)

        let qwen = try #require(preparedCatalog.descriptor(for: .qwen3VL2B))
        #expect(qwen.upstreamRevision == "78448d793a7eb2f7a987a1da76d464384aa1becd")
        #expect(qwen.assetPackModelPath == "Models/Qwen/qwen3_vl_2b")
        #expect(
            qwen.expectedArchiveSHA256
                == "115eebbfdff7cb688b26dd6e2dd6c110b3fce5d27f6d5e8f40f69192d1ca2364",
        )
        #expect(qwen.downloadByteCount == 3_754_599_603)
        #expect(qwen.installedByteCount == 5_395_195_663)
        #expect(qwen.releaseReadiness.isReady)

        for descriptor in preparedCatalog.models {
            guard let resourceName =
                descriptor.licence.bundledTextResourceName
            else {
                #expect(
                    descriptor.id == .sam3,
                )
                continue
            }
            let url = try #require(licenceResourceURL(
                named: resourceName,
            ))
            let data = try Data(contentsOf: url)
            #expect(sha256(data) == descriptor.licence.textSHA256)
        }
    }

    @Test
    func `Coordinator blocks download before invoking its service`() async throws {
        let descriptor = testDescriptor(
            readiness: .blocked(reason: "Audit blocker"),
        )
        let service = ModelDownloadServiceSpy(
            state: .ready,
            downloadURL: temporaryRoot()
                .appendingPathComponent("DownloadedModel"),
        )
        let store = RawCullAIModelLicenceAcceptanceFileStore(
            fileURL: temporaryRoot()
                .appendingPathComponent("acceptances.json"),
            licenceBundle: licenceBundle(),
        )
        let coordinator = RawCullAIModelDownloadCoordinator(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            service: service,
            acceptanceStore: store,
        )

        let snapshot = await coordinator.snapshot()
        #expect(
            snapshot.states[descriptor.id]
                == .unavailable(reason: "Audit blocker"),
        )

        do {
            _ = try await coordinator.download(descriptor.id) { _ in }
            Issue.record("A distribution-blocked model was downloaded.")
        } catch let error as RawCullAIModelDownloadError {
            guard case .releaseBlocked = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }

        #expect(await service.downloadCount() == 0)
    }

    @Test
    func `Unconfigured managed service avoids Background Assets access`() async {
        let service = RawCullManagedBackgroundAssetsModelDownloadService(
            source: .selfHosted(
                manifestURL: RawCullAIModelDownloadSource.testManifestURL,
            ),
        )

        let state = await service.state(
            for: testDescriptor(readiness: .ready),
        )

        #expect(state == .notConfigured)
    }

    @Test
    func `affected macOS 27 Background Assets regressions are detected`() {
        #expect(
            !RawCullBackgroundAssetsRuntime.isUsable(
                operatingSystemVersionString: "Version 27.0 (Build 26A5406e)",
            ),
        )
        #expect(
            !RawCullBackgroundAssetsRuntime.isUsable(
                operatingSystemVersionString: "Version 27.0 (Build 26A5421a)",
            ),
        )
        #expect(
            RawCullBackgroundAssetsRuntime.isUsable(
                operatingSystemVersionString: "Version 27.0 (Build 26A5421b)",
            ),
        )
        #expect(
            RawCullBackgroundAssetsRuntime.isUsable(
                operatingSystemVersionString: "Version 27.0 (Build 26A5421a)",
                isDevelopmentSigned: false,
            ),
        )
    }

    @Test
    func `Affected runtime avoids Background Assets access`() async {
        let service = RawCullManagedBackgroundAssetsModelDownloadService(
            source: .selfHosted(
                manifestURL: RawCullAIModelDownloadSource.productionManifestURL,
            ),
            backgroundAssetsRuntimeIsUsable: false,
        )

        let state = await service.state(
            for: testDescriptor(readiness: .ready),
        )

        #expect(
            state == .failed(
                message: RawCullBackgroundAssetsRuntime.unavailableMessage,
            ),
        )
    }

    @Test
    func `Production models expose the Background Assets runtime failure`() async throws {
        let failure = RawCullAIModelDownloadState.failed(
            message: RawCullBackgroundAssetsRuntime.unavailableMessage,
        )
        let service = ModelDownloadServiceSpy(
            state: failure,
            downloadURL: temporaryRoot()
                .appendingPathComponent("DownloadedModel"),
        )
        let store = RawCullAIModelLicenceAcceptanceFileStore(
            fileURL: temporaryRoot()
                .appendingPathComponent("acceptances.json"),
            licenceBundle: licenceBundle(),
        )
        let coordinator = RawCullAIModelDownloadCoordinator(
            catalog: .production,
            service: service,
            acceptanceStore: store,
        )

        let snapshot = await coordinator.snapshot()

        #expect(snapshot.states[.clipDataComp] == failure)
        #expect(snapshot.states[.clipOpenAI] == nil)
        #expect(snapshot.states[.sam3] == .licenceRequired)
        try await coordinator.acceptLicence(for: .sam3, rawCullVersion: "3.2.0")
        let accepted = await coordinator.snapshot()
        #expect(accepted.states[.sam3] == failure)
    }

    @MainActor
    @Test
    func `Model management presents localized download failures`() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let descriptor = testDescriptor(readiness: .ready)
        let service = ModelDownloadServiceSpy(
            state: .ready,
            downloadURL: root.appendingPathComponent("Models/Test"),
            downloadFailureMessage: "Readable failure.",
        )
        let coordinator = RawCullAIModelDownloadCoordinator(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            service: service,
            acceptanceStore: RawCullAIModelLicenceAcceptanceFileStore(
                fileURL: root.appendingPathComponent("acceptances.json"),
                licenceBundle: licenceBundle(),
            ),
        )
        try await coordinator.acceptLicence(
            for: descriptor.id,
            rawCullVersion: "test",
        )
        let model = RawCullAIModelDownloadsModel(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            coordinator: coordinator,
            rawCullVersion: "test",
        )

        await model.refresh()
        model.startModelDownload(descriptor.id)
        await waitUntilPresentation(
            model,
            hasState: .failed(message: "Readable failure."),
        )
    }

    @MainActor
    @Test
    func `Verified acceptance gates and unlocks a ready download`() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let descriptor = testDescriptor(readiness: .ready)
        let downloadedURL = root.appendingPathComponent(
            "Models/Test",
            isDirectory: true,
        )
        let service = ModelDownloadServiceSpy(
            state: .ready,
            downloadURL: downloadedURL,
        )
        let store = RawCullAIModelLicenceAcceptanceFileStore(
            fileURL: root.appendingPathComponent("acceptances.json"),
            licenceBundle: licenceBundle(),
        )
        let coordinator = RawCullAIModelDownloadCoordinator(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            service: service,
            acceptanceStore: store,
        )

        let initial = await coordinator.snapshot()
        #expect(initial.states[descriptor.id] == .licenceRequired)

        do {
            _ = try await coordinator.download(descriptor.id) { _ in }
            Issue.record("Download started without licence acceptance.")
        } catch let error as RawCullAIModelDownloadError {
            guard case .licenceAcceptanceRequired = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }

        try await coordinator.acceptLicence(
            for: descriptor.id,
            rawCullVersion: "test",
        )
        let accepted = await coordinator.snapshot()
        #expect(accepted.states[descriptor.id] == .ready)
        #expect(
            accepted.acceptedLicenceModelIDs.contains(descriptor.id),
        )

        let progress = ModelDownloadProgressProbe()
        let location = try await coordinator.download(
            descriptor.id,
            progress: { value in
                progress.record(value)
            },
        )
        #expect(location == downloadedURL)
        #expect(progress.values == [0.25, 1])

        try await coordinator.remove(descriptor.id)
        #expect(await service.removalCount() == 1)
    }

    @Test
    func `Downloaded model with unexpected contents is removed`() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = root.appendingPathComponent("Models/Test", isDirectory: true)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        let file = model.appendingPathComponent("main.bin")
        try Data("abc".utf8).write(to: file)
        var descriptor = testDescriptor(readiness: .ready)
        descriptor.expectedFileSHA256 = ["main.bin": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"]
        let service = ModelDownloadServiceSpy(state: .ready, downloadURL: model)
        let store = RawCullAIModelLicenceAcceptanceFileStore(
            fileURL: root.appendingPathComponent("acceptances.json"), licenceBundle: licenceBundle(),
        )
        let coordinator = RawCullAIModelDownloadCoordinator(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]), service: service, acceptanceStore: store,
        )
        try await coordinator.acceptLicence(for: descriptor.id, rawCullVersion: "test")

        #expect(try await coordinator.download(descriptor.id) { _ in } == model)
        #expect(await service.removalCount() == 0)

        try Data("changed".utf8).write(to: file)
        await #expect(throws: RawCullAIModelDownloadError.self) {
            try await coordinator.download(descriptor.id) { _ in }
        }
        #expect(await service.removalCount() == 1)
    }

    @Test
    func `Every released model pins the hashes of its files`() {
        for descriptor in RawCullAIModelDownloadCatalog.prepared.models {
            #expect(descriptor.expectedFileSHA256.keys.contains("metadata.json"))
            #expect(descriptor.expectedFileSHA256.keys.contains { $0.hasSuffix("main.mlirb") })
            #expect(descriptor.expectedFileSHA256.values.allSatisfy { $0.count == 64 })
        }
    }

    @Test
    func `Damaged licence record asks for acceptance again and is set aside`() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fileURL = root.appendingPathComponent("acceptances.json")
        let damaged = Data("{damaged".utf8)
        try damaged.write(to: fileURL)
        let descriptor = testDescriptor(readiness: .ready)
        let store = RawCullAIModelLicenceAcceptanceFileStore(fileURL: fileURL, licenceBundle: licenceBundle())

        #expect(try await store.acceptance(for: descriptor) == nil)
        #expect(try Data(contentsOf: fileURL.appendingPathExtension("damaged")) == damaged)

        try await store.recordAcceptance(for: descriptor, rawCullVersion: "test")
        let reopened = RawCullAIModelLicenceAcceptanceFileStore(fileURL: fileURL, licenceBundle: licenceBundle())
        #expect(try await reopened.acceptance(for: descriptor) != nil)
    }

    @MainActor
    @Test
    func `Model management presents progress installation and removal`() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let descriptor = testDescriptor(readiness: .ready)
        let downloadedURL = root.appendingPathComponent(
            "Models/Test",
            isDirectory: true,
        )
        let service = ModelManagementDownloadService(
            downloadURL: downloadedURL,
        )
        let coordinator = RawCullAIModelDownloadCoordinator(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            service: service,
            acceptanceStore: RawCullAIModelLicenceAcceptanceFileStore(
                fileURL: root.appendingPathComponent("acceptances.json"),
                licenceBundle: licenceBundle(),
            ),
        )
        let model = RawCullAIModelDownloadsModel(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            coordinator: coordinator,
            rawCullVersion: "test",
        )
        let locationsConsumer = ManagedModelLocationsConsumerSpy()
        model.bindLocationsConsumer(locationsConsumer)

        #expect(model.presentations.map(\.state) == [.checking])
        await model.refresh()
        #expect(model.presentations.map(\.state) == [.licenceRequired])

        await model.acceptModelLicence(for: descriptor.id)
        #expect(model.presentations.map(\.state) == [.ready])
        #expect(model.presentations.first?.licenceAccepted == true)

        await service.suspendNextStateQuery()
        let staleRefresh = Task { await model.refresh() }
        await service.waitUntilStateQueryIsSuspended()
        model.startModelDownload(descriptor.id)
        await service.waitUntilProgressIsSuspended()
        await service.resumeStateQuery()
        await staleRefresh.value
        #expect(model.presentations.map(\.state) == [.downloading(progress: 0.4)])

        // Reopening the sheet refreshes a service that still reports Ready.
        await model.refresh()
        #expect(model.presentations.map(\.state) == [.downloading(progress: 0.4)])

        await service.resumeDownload()
        await waitUntilPresentation(
            model,
            hasState: .installed(location: downloadedURL),
        )
        #expect(locationsConsumer.snapshots.contains([
            descriptor.id: downloadedURL
        ]))

        await model.removeManagedModel(descriptor.id)
        #expect(model.presentations.map(\.state) == [.ready])
        #expect(locationsConsumer.snapshots.last == [:])
        #expect(await service.removalCount() == 1)
    }

    @MainActor
    @Test
    func `Cancelling model management download restores coordinator state`() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let descriptor = testDescriptor(readiness: .ready)
        let service = CancellableModelManagementDownloadService(
            downloadURL: root.appendingPathComponent("Models/Test"),
        )
        let coordinator = RawCullAIModelDownloadCoordinator(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            service: service,
            acceptanceStore: RawCullAIModelLicenceAcceptanceFileStore(
                fileURL: root.appendingPathComponent("acceptances.json"),
                licenceBundle: licenceBundle(),
            ),
        )
        let model = RawCullAIModelDownloadsModel(
            catalog: RawCullAIModelDownloadCatalog(models: [descriptor]),
            coordinator: coordinator,
            rawCullVersion: "test",
        )
        let locationsConsumer = ManagedModelLocationsConsumerSpy()
        model.bindLocationsConsumer(locationsConsumer)

        await model.refresh()
        await model.acceptModelLicence(for: descriptor.id)
        model.startModelDownload(descriptor.id)
        await service.waitUntilStarted()

        await model.refresh()
        #expect(model.presentations.map(\.state) == [.downloading(progress: 0.25)])

        model.cancelModelDownload(descriptor.id)
        await waitUntilPresentation(model, hasState: .ready)

        let publishedOnlyEmptyLocations = locationsConsumer.snapshots.allSatisfy {
            $0.isEmpty
        }
        #expect(publishedOnlyEmptyLocations)
        #expect(await service.didObserveCancellation())
    }

    @Test
    func `A changed licence checksum invalidates prior acceptance`() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("acceptances.json")
        let original = testDescriptor(
            readiness: .ready,
        )
        let changed = testDescriptor(
            readiness: .ready,
            licenceChecksum: String(repeating: "b", count: 64),
        )

        let store = RawCullAIModelLicenceAcceptanceFileStore(
            fileURL: fileURL,
            licenceBundle: licenceBundle(),
        )
        try await store.recordAcceptance(
            for: original,
            rawCullVersion: "2.3.3",
        )
        #expect(try await store.acceptance(for: original) != nil)

        let relaunchedStore =
            RawCullAIModelLicenceAcceptanceFileStore(
                fileURL: fileURL,
                licenceBundle: licenceBundle(),
            )
        #expect(
            try await relaunchedStore.acceptance(for: original) != nil,
        )
        #expect(
            try await relaunchedStore.acceptance(for: changed) == nil,
        )
    }

    private func testDescriptor(
        readiness: RawCullAIModelReleaseReadiness,
        licenceChecksum: String =
            "6e355cc8399a572ed3db329d178a1188400fbbaed4397c28bd5b5fbac2696986",
    ) -> RawCullAIModelDownloadDescriptor {
        RawCullAIModelDownloadDescriptor(
            id: .sam3,
            displayName: "Test Model",
            purpose: "Test the model download flow.",
            publisher: "RawCull Tests",
            modelVersion: "1",
            upstreamRevision: "test-revision",
            resourceName: "Test",
            assetPackID: "no.blogspot.RawCull.models.test",
            assetPackModelPath: "Models/Test",
            upstreamSourceURL: URL(string: "https://example.com/source")!,
            modelCardURL: URL(string: "https://example.com/model-card")!,
            conversionInformationURL: URL(
                string: "https://example.com/conversion",
            ),
            expectedArchiveSHA256: String(repeating: "c", count: 64),
            downloadByteCount: 100,
            installedByteCount: 200,
            licence: RawCullAIModelLicenceDescriptor(
                name: "Test Licence",
                version: "1",
                summary: "A synthetic test licence.",
                completeTextURL: URL(
                    string: "https://example.com/licence",
                )!,
                bundledTextResourceName: "OpenCLIP-DataComp-MIT",
                textSHA256: licenceChecksum,
                requiresExplicitAcceptance: true,
            ),
            releaseReadiness: readiness,
        )
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "RawCullAIModelDownloadsTests",
                isDirectory: true,
            )
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func licenceResourceURL(named resourceName: String) -> URL? {
        if let url = Bundle.main.url(
            forResource: resourceName,
            withExtension: "txt",
        ) {
            return url
        }

        let hostedAppResources = Bundle(
            for: ModelDownloadTestBundleToken.self,
        ).bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
        let url = hostedAppResources
            .appendingPathComponent(resourceName)
            .appendingPathExtension("txt")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func licenceBundle() -> Bundle {
        if Bundle.main.url(
            forResource: "OpenCLIP-DataComp-MIT",
            withExtension: "txt",
        ) != nil {
            return .main
        }

        let hostedAppURL = Bundle(
            for: ModelDownloadTestBundleToken.self,
        ).bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return Bundle(url: hostedAppURL) ?? .main
    }

    @MainActor
    private func waitUntilPresentation(
        _ model: RawCullAIModelDownloadsModel,
        hasState expectedState: RawCullAIModelDownloadState,
    ) async {
        for _ in 0 ..< 1000 {
            if model.presentations.first?.state == expectedState {
                return
            }
            await Task.yield()
        }
        let actualState = String(describing: model.presentations.first?.state)
        Issue.record(
            "Expected model-management state \(expectedState), got \(actualState).",
        )
    }
}

private final class ModelDownloadTestBundleToken {}

private actor ModelDownloadServiceSpy:
    RawCullAIModelDownloadServicing {
    private let currentState: RawCullAIModelDownloadState
    private let downloadURL: URL
    private let downloadFailureMessage: String?
    private var downloads = 0
    private var removals = 0

    init(
        state: RawCullAIModelDownloadState,
        downloadURL: URL,
        downloadFailureMessage: String? = nil,
    ) {
        currentState = state
        self.downloadURL = downloadURL
        self.downloadFailureMessage = downloadFailureMessage
    }

    func state(
        for _: RawCullAIModelDownloadDescriptor,
    ) -> RawCullAIModelDownloadState {
        currentState
    }

    func download(
        _: RawCullAIModelDownloadDescriptor,
        progress: @escaping @MainActor @Sendable (Double) -> Void,
    ) async throws -> URL {
        downloads += 1
        if let downloadFailureMessage {
            throw RawCullAIModelDownloadError.backgroundAssetsUnavailable(
                downloadFailureMessage,
            )
        }
        await progress(0.25)
        try Task.checkCancellation()
        await progress(1)
        return downloadURL
    }

    func remove(
        _: RawCullAIModelDownloadDescriptor,
    ) {
        removals += 1
    }

    func downloadCount() -> Int {
        downloads
    }

    func removalCount() -> Int {
        removals
    }
}

private actor ModelManagementDownloadService:
    RawCullAIModelDownloadServicing {
    private let downloadURL: URL
    private var currentState: RawCullAIModelDownloadState = .ready
    private var progressIsSuspended = false
    private var downloadMayResume = false
    private var removals = 0
    private var shouldSuspendStateQuery = false
    private var stateQueryIsSuspended = false
    private var stateQueryMayResume = false

    init(downloadURL: URL) {
        self.downloadURL = downloadURL
    }

    func state(
        for _: RawCullAIModelDownloadDescriptor,
    ) async -> RawCullAIModelDownloadState {
        let snapshot = currentState
        if shouldSuspendStateQuery {
            shouldSuspendStateQuery = false
            stateQueryIsSuspended = true
            while !stateQueryMayResume {
                await Task.yield()
            }
        }
        return snapshot
    }

    func suspendNextStateQuery() {
        shouldSuspendStateQuery = true
    }

    func waitUntilStateQueryIsSuspended() async {
        while !stateQueryIsSuspended {
            await Task.yield()
        }
    }

    func resumeStateQuery() {
        stateQueryMayResume = true
    }

    func download(
        _: RawCullAIModelDownloadDescriptor,
        progress: @escaping @MainActor @Sendable (Double) -> Void,
    ) async throws -> URL {
        await progress(-0.5)
        await progress(0.4)
        progressIsSuspended = true
        while !downloadMayResume {
            try Task.checkCancellation()
            await Task.yield()
        }
        await progress(1.5)
        currentState = .installed(location: downloadURL)
        return downloadURL
    }

    func remove(
        _: RawCullAIModelDownloadDescriptor,
    ) {
        removals += 1
        currentState = .ready
    }

    func waitUntilProgressIsSuspended() async {
        while !progressIsSuspended {
            await Task.yield()
        }
    }

    func resumeDownload() {
        downloadMayResume = true
    }

    func removalCount() -> Int {
        removals
    }
}

private actor CancellableModelManagementDownloadService:
    RawCullAIModelDownloadServicing {
    private let downloadURL: URL
    private var started = false
    private var observedCancellation = false

    init(downloadURL: URL) {
        self.downloadURL = downloadURL
    }

    func state(
        for _: RawCullAIModelDownloadDescriptor,
    ) -> RawCullAIModelDownloadState {
        .ready
    }

    func download(
        _: RawCullAIModelDownloadDescriptor,
        progress: @escaping @MainActor @Sendable (Double) -> Void,
    ) async throws -> URL {
        await progress(0.25)
        started = true
        do {
            try await Task.sleep(for: .seconds(30))
            return downloadURL
        } catch is CancellationError {
            observedCancellation = true
            throw CancellationError()
        }
    }

    func remove(
        _: RawCullAIModelDownloadDescriptor,
    ) {}

    func waitUntilStarted() async {
        while !started {
            await Task.yield()
        }
    }

    func didObserveCancellation() -> Bool {
        observedCancellation
    }
}

@MainActor
private final class ManagedModelLocationsConsumerSpy:
    RawCullAIManagedModelLocationsApplying {
    private(set) var snapshots: [[RawCullAIModelDownloadID: URL]] = []

    func applyManagedModelLocations(
        _ locations: [RawCullAIModelDownloadID: URL],
    ) {
        snapshots.append(locations)
    }
}

@MainActor
private final class ModelDownloadProgressProbe {
    private(set) var values: [Double] = []

    func record(_ value: Double) {
        values.append(value)
    }
}
