import SwiftUI

/// RawCull Help. It follows the main window until the user chooses a topic.
struct HelpView: View {
    @Environment(WorkspaceNavigationModel.self) private var workspace
    @Environment(BurstWorkflowController.self) private var burstWorkflow
    @Environment(SharpnessScoringModel.self) private var sharpnessModel
    @Environment(RawCullSimilarityFeature.self) private var similarityFeature
    let navigation: HelpNavigation
    let settings: RawCullAISettingsModel
    let semanticSearch: RawCullSemanticSearchFeature
    let assessments: AIAssessmentNavigation
    @AppStorage(EyeStateQwenSource.enabledKey) private var checksEyesWithQwen = true

    var body: some View {
        let topic = navigation.topic(for: context)
        NavigationSplitView {
            List(selection: selection) {
                ForEach(HelpTopic.allCases) { topic in
                    Label(topic.title, systemImage: topic.systemImage).tag(topic)
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            HelpPageView(topic: topic, page: topic.page(state), state: state)
                .id(topic)
        }
        .navigationTitle("RawCull Help")
        .navigationSubtitle(topic.title)
        .toolbar {
            ToolbarItem {
                Toggle("Follow Current View", systemImage: "scope", isOn: followsCurrentView)
                    .labelStyle(.titleAndIcon)
                    .help("Show the topic for what the main window shows. Choosing a topic turns this off.")
            }
        }
        .frame(minWidth: 700, minHeight: 460)
    }

    private var context: HelpContext {
        HelpContext(
            mode: workspace.mainViewMode,
            isBurstOpen: burstWorkflow.activeBurstComparisonGroupID != nil,
            isSearching: semanticSearch.state != .idle,
            showsAIAssessment: assessments.presentedID != nil,
        )
    }

    private var state: HelpModelState {
        HelpModelState(
            clip: .init(settings.selectedCLIPModelStatus),
            sam3: .init(settings.selectedSegmentationModelStatus),
            qwen: .init(settings.qwenModelStatus),
            similarityUsesCLIP: similarityFeature.backend.kind == .clip,
            scoresInsideOutline: sharpnessModel.scoresInsideOutline,
            hasMemoryForQwen: settings.canRunQwenReview,
            checksEyesWithQwen: checksEyesWithQwen,
        )
    }

    private var selection: Binding<HelpTopic?> {
        Binding(
            get: { navigation.topic(for: context) },
            set: { topic in
                if let topic, topic != navigation.topic(for: context) {
                    navigation.choose(topic)
                }
            },
        )
    }

    private var followsCurrentView: Binding<Bool> {
        Binding(
            get: { navigation.followsCurrentView },
            set: { follows in
                if follows {
                    navigation.followCurrentView()
                } else {
                    navigation.choose(navigation.topic(for: context))
                }
            },
        )
    }
}

extension HelpModelState.Availability {
    init(_ status: RawCullAICapabilityStatus) {
        self = switch status {
        case .available: .available
        case .checking: .checking
        case .missing, .invalid, .unavailable: .missing
        }
    }
}

struct HelpPageView: View {
    let topic: HelpTopic
    let page: HelpPage
    let state: HelpModelState

    var body: some View {
        ScrollView {
            content
                .padding(24)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// Without the scroll view, so it can be rendered whole.
    var content: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(topic.title)
                    .font(.title.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(page.summary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !page.now.isEmpty {
                nowCard
            }
            ForEach(page.sections) { section in
                VStack(alignment: .leading, spacing: 12) {
                    Text(section.title)
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.entries) { entry in
                        Divider()
                        HelpEntryView(entry: entry, state: state)
                    }
                }
            }
            Divider()
            HStack {
                SettingsLink {
                    Label("Open Settings", systemImage: "gear")
                }
                Spacer()
                if let url = topic.guideURL {
                    Link("Read more in the online guide", destination: url)
                }
            }
        }
        .textSelection(.enabled)
    }

    private var nowCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("In use now").font(.headline)
            ForEach(page.now, id: \.self) { text in
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.1), in: .rect(cornerRadius: 10))
    }
}

private struct HelpEntryView: View {
    let entry: HelpEntry
    let state: HelpModelState

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    title
                    Spacer(minLength: 12)
                    models
                }
                VStack(alignment: .leading, spacing: 5) {
                    title
                    HStack(spacing: 8) { models }
                }
            }
            Text(entry.text)
                .fixedSize(horizontal: false, vertical: true)
            if let fallback = entry.fallback {
                Text("If missing: \(fallback)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(entry.title).fontWeight(.medium).fixedSize()
    }

    private var models: some View {
        ForEach(entry.models, id: \.self) { model in
            HelpModelTag(model: model, availability: state.availability(of: model))
        }
    }
}

private struct HelpModelTag: View {
    let model: HelpModel
    let availability: HelpModelState.Availability

    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .foregroundStyle(color)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: .capsule)
    }

    private var text: String {
        switch availability {
        case .available: model.name
        case .checking: String(localized: "\(model.name) · checking")
        case .missing: String(localized: "\(model.name) · not available")
        }
    }

    private var color: Color {
        switch availability {
        case .available: model == .rawCull ? .secondary : .accentColor
        case .checking: .secondary
        case .missing: .orange
        }
    }
}
