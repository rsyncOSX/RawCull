//
//  RawCullApp.swift
//  RawCull
//
//  Created by Thomas Evensen on 19/01/2026.
//

import OSLog
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var viewModel: RawCullViewModel?
    private weak var assessmentNavigation: AIAssessmentNavigation?
    private let mcpAnalysis = MCPAnalysisController()
    private var terminationTask: Task<Void, Never>?

    func configure(
        viewModel: RawCullViewModel, runtime: RawCullIntelligenceRuntime,
        burstBatch: BurstBatchAssessment, softFrameCheck: SoftFrameCheck,
        assessmentNavigation: AIAssessmentNavigation,
    ) {
        Logger.process.debugMessageOnly("AppDelegate.configure()")
        self.viewModel = viewModel
        self.assessmentNavigation = assessmentNavigation
        mcpAnalysis.start(
            viewModel: viewModel,
            qwen: runtime.modelRuntime.qwenInference as? QwenInferenceRuntime,
            prepare: { [weak viewModel] in
                await viewModel?.catalogController.applyStoredScoringSettings()
                await runtime.settingsModel.refresh()
            },
            preparePhotoAssessment: { await runtime.settingsModel.refresh() },
            softFrameCheck: softFrameCheck,
            canStart: { [weak burstBatch, weak softFrameCheck] in
                !runtime.combinedReviewFeature.isRunning && burstBatch?.isRunning != true
                    && softFrameCheck?.isRunning != true
            },
        )
    }

    func assessmentPhotoAccess(for request: AnalysisJobStore.FollowUpRequest) throws -> RawCullCatalogGrant {
        try mcpAnalysis.followUpCatalogAccess(for: request)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        Logger.process.debugMessageOnly("AppDelegate.applicationShouldTerminateAfterLastWindowClosed()")
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Logger.process.debugMessageOnly("AppDelegate.applicationShouldTerminate()")
        guard let viewModel else { return .terminateNow }
        return beginTermination(
            flush: { await viewModel.ratings.cullingModel.flushPersistence() },
            chooseRecovery: { Self.showQuitRecovery(error: viewModel.ratings.cullingModel.persistenceError) },
            setPending: { pending in
                self.mcpAnalysis.setTerminationPending(pending)
                viewModel.ratings.cullingModel.isTerminationPending = pending
            },
            releaseAccess: {
                await self.mcpAnalysis.stopForQuit()
                await self.assessmentNavigation?.finishSaving()
                viewModel.stopActiveSecurityScopedAccess()
            },
            reply: { sender.reply(toApplicationShouldTerminate: $0) },
        )
    }

    enum QuitRecoveryChoice {
        case retry, cancel, discard
    }

    /// Keep exactly one deferred termination request alive through retries.
    /// Closures let tests exercise the real lifecycle without terminating the test host.
    func beginTermination(
        flush: @escaping @MainActor () async -> Bool,
        chooseRecovery: @escaping @MainActor () -> QuitRecoveryChoice,
        setPending: @escaping @MainActor (Bool) -> Void,
        releaseAccess: @escaping @MainActor () async -> Void,
        reply: @escaping @MainActor (Bool) -> Void,
    ) -> NSApplication.TerminateReply {
        Logger.process.debugMessageOnly("AppDelegate.beginTermination()")
        guard terminationTask == nil else { return .terminateLater }
        setPending(true)
        terminationTask = Task {
            var shouldQuit = false
            saveAttempts: while true {
                if await flush() {
                    shouldQuit = true
                    break
                }
                switch chooseRecovery() {
                case .retry: continue

                case .cancel: break saveAttempts

                case .discard:
                    shouldQuit = true
                    break saveAttempts
                }
            }
            if shouldQuit {
                await releaseAccess()
            }
            terminationTask = nil
            // Keep the normal persistence alert suppressed while exiting.
            if !shouldQuit {
                setPending(false)
            }
            reply(shouldQuit)
        }
        return .terminateLater
    }

    private static func showQuitRecovery(error: String?) -> QuitRecoveryChoice {
        Logger.process.debugMessageOnly("AppDelegate.showQuitRecovery()")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Changes Could Not Be Saved")
        alert.informativeText = String(localized: "Retry after restoring access or freeing disk space, cancel quitting to keep your changes in memory, or quit without saving. Quitting without saving discards unsaved ratings and culling changes.") + "\n\n" + (error ?? "")
        alert.addButton(withTitle: String(localized: "Retry"))
        alert.addButton(withTitle: String(localized: "Cancel Quit")).keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: String(localized: "Quit Without Saving"))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = ""
        // An app-modal alert also works after the last window has closed.
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .retry
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }
}

@main
struct RawCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @State private var viewModel: RawCullViewModel
    @State private var intelligenceRuntime: RawCullIntelligenceRuntime
    @State private var assessmentNavigation = AIAssessmentNavigation(store: AICommentStore())
    @State private var helpNavigation = HelpNavigation()
    @State private var burstBatchAssessment: BurstBatchAssessment
    @State private var softFrameCheck: SoftFrameCheck

    init() {
        Logger.process.debugMessageOnly("RawCullApp.init()")
        let applicationState = RawCullApplicationState.live()
        let runtime = applicationState.intelligenceRuntime
        _viewModel = State(
            initialValue: applicationState.viewModel,
        )
        _intelligenceRuntime = State(
            initialValue: runtime,
        )
        _softFrameCheck = State(initialValue: applicationState.softFrameCheck)
        _burstBatchAssessment = State(initialValue: BurstBatchAssessment(
            qwen: runtime.modelRuntime.qwenInference as? QwenInferenceRuntime,
            prepareModel: { await runtime.settingsModel.refresh() },
            unavailableReason: runtime.settingsModel.canRunQwenReview
                ? nil : String(localized: "AI assessment needs at least 16 GB of unified memory."),
            softFrameCheck: applicationState.softFrameCheck,
            timeStore: .standard,
        ))
    }

    /// In-app burst results use the open catalog's access; MCP results use the job's saved grant.
    private func assessmentPhotoAccess(for request: AnalysisJobStore.FollowUpRequest) throws -> RawCullCatalogGrant {
        if let url = assessmentNavigation.sessionCatalog(for: request) {
            guard let grant = viewModel.retainSecurityScopedAccess(for: url) else { throw CocoaError(.fileReadNoPermission) }
            return grant
        }
        return try appDelegate.assessmentPhotoAccess(for: request)
    }

    var body: some Scene {
        Window("Photo Culling", id: "main-window") {
            RawCullMainView(
                viewModel: viewModel,
                similarityFeature: intelligenceRuntime.similarityFeature,
                semanticSearchFeature: intelligenceRuntime.semanticSearchFeature,
                combinedReviewFeature: intelligenceRuntime.combinedReviewFeature,
                aiSettingsModel: intelligenceRuntime.settingsModel,
                assessmentNavigation: assessmentNavigation,
                assessmentPhotoAccess: assessmentPhotoAccess,
            )
            .background(.windowBackground)
            .workspaceEnvironment(viewModel)
            .environment(assessmentNavigation)
            .environment(burstBatchAssessment)
            .environment(softFrameCheck)
            .environment(intelligenceRuntime.reviewRecordNavigation)
            .environment(helpNavigation)
            .task { await assessmentNavigation.observeResults() }
            .task(id: viewModel.catalog.selectedSource?.url) {
                await assessmentNavigation.openCatalog(viewModel.catalog.selectedSource?.url)
            }
            .task {
                await viewModel.ratings.cullingModel.ensureLoaded()
            }
            .task {
                await viewModel.catalogController.applyStoredScoringSettings()
            }
            .task {
                await intelligenceRuntime.settingsModel.refresh()
            }
            .onAppear {
                appDelegate.configure(
                    viewModel: viewModel, runtime: intelligenceRuntime,
                    burstBatch: burstBatchAssessment, softFrameCheck: softFrameCheck,
                    assessmentNavigation: assessmentNavigation,
                )
            }
        }
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()

            RawCullCommands(helpNavigation: helpNavigation)

            MenuCommands()
        }

        Settings {
            SettingsView(aiSettingsModel: intelligenceRuntime.settingsModel, combinedReviewFeature: intelligenceRuntime.combinedReviewFeature)
                .workspaceEnvironment(viewModel)
                .environment(assessmentNavigation)
                .environment(burstBatchAssessment)
                .environment(softFrameCheck)
                .environment(helpNavigation)
        }

        Window("Review Record", id: CombinedReviewRecordWindow.id) {
            CombinedReviewRecordWindow(feature: intelligenceRuntime.combinedReviewFeature)
                .background(.windowBackground)
                .workspaceEnvironment(viewModel)
                .environment(intelligenceRuntime.reviewRecordNavigation)
        }
        .defaultSize(width: 860, height: 720)
        .windowResizability(.contentMinSize)

        Window("About RawCull", id: "about-window") {
            AboutRawCullView()
                .background(.windowBackground)
                .workspaceEnvironment(viewModel)
        }
        .defaultSize(width: 840, height: 720)

        Window("RawCull Help", id: HelpNavigation.windowID) {
            HelpView(
                navigation: helpNavigation, settings: intelligenceRuntime.settingsModel,
                semanticSearch: intelligenceRuntime.semanticSearchFeature, assessments: assessmentNavigation,
            )
            .workspaceEnvironment(viewModel)
        }
        .defaultSize(width: 860, height: 720)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

private struct RawCullCommands: Commands {
    let helpNavigation: HelpNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About RawCull") {
                openWindow(id: "about-window")
            }
        }

        CommandGroup(replacing: .help) {
            // Opens at the topic for the current view.
            Button("RawCull Help") {
                helpNavigation.followCurrentView()
                openWindow(id: HelpNavigation.windowID)
            }
            .keyboardShortcut("?", modifiers: .command)

            Divider()

            ForEach(HelpTopic.allCases) { topic in
                Button(topic.title) {
                    helpNavigation.choose(topic)
                    openWindow(id: HelpNavigation.windowID)
                }
            }
        }
    }
}

extension View {
    /// Injects the workspace root and each of its slices, so a view can depend
    /// on only the slice it reads: `@Environment(CatalogWorkspace.self)` etc.
    /// The feature objects the root owns (sharpness, similarity, Review masks) are
    /// injected the same way. The low-level `SimilarityScoringModel` is not:
    /// views go through `RawCullSimilarityFeature`.
    func workspaceEnvironment(_ workspace: RawCullViewModel) -> some View {
        environment(workspace)
            .environment(workspace.catalog)
            .environment(workspace.selection)
            .environment(workspace.ratings)
            .environment(workspace.presentation)
            .environment(workspace.fileOperations)
            .environment(workspace.zoomOverlay)
            .environment(workspace.loupeViewport)
            .environment(workspace.burstWorkflow)
            .environment(workspace.navigation)
            .environment(workspace.catalogController)
            .environment(workspace.culling)
            .environment(workspace.sharpnessModel)
            .environment(workspace.similarityFeature)
            .environment(workspace.subjectMasks)
            .environment(workspace.xmpExchange)
    }
}
