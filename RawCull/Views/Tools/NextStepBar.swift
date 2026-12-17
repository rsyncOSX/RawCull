import SwiftUI

/// A bar above every main view that names the next thing to do, with one main button.
struct NextStepBar: View {
    let viewModel: RawCullViewModel
    let semanticSearchFeature: RawCullSemanticSearchFeature
    /// Review, an AI assessment or the soft-frame check is running.
    let isBlockedByAI: Bool

    @AppStorage(NextStepSettings.hiddenKey) private var isHidden = false

    var body: some View {
        if isHidden {
            Button("Show Next Step", systemImage: "chevron.down") { isHidden = false }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
                .background(.bar)
        } else {
            content(step: NextStep.next(for: viewModel.nextStepState))
        }
    }

    /// The photo needs the height when comparing, so the text goes on one line there.
    private var isCompact: Bool {
        viewModel.navigation.mainViewMode == .comparisonGrid
    }

    private func content(step: NextStep) -> some View {
        let presentation = NextStepPresentation(step: step)
        return HStack(spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    NextStepStages(current: step.stage, isFinished: isFinished(step))
                    Divider().frame(height: 20)
                    message(step: step, presentation: presentation)
                }
                message(step: step, presentation: presentation)
            }
            Spacer(minLength: 0)
            actions(presentation)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, isCompact ? 5 : 9)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Next step")
    }

    @ViewBuilder
    private func message(step: NextStep, presentation: NextStepPresentation) -> some View {
        let isCancelling = viewModel.burstWorkflow.isCancellingBurstPreparation
        let preparation = isPreparing(step) && !isCancelling ? self.preparation : nil
        let title = isCancelling ? "Cancelling" : preparation.flatMap(Self.title) ?? presentation.title
        HStack(spacing: 12) {
            if isCompact {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.semibold)
                    Text(presentation.detail).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.semibold)
                    Text(presentation.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            if let preparation {
                ProgressView(value: preparation.overallCompletionFraction)
                    .frame(width: 120)
            } else if step == .loading || isCancelling {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func actions(_ presentation: NextStepPresentation) -> some View {
        HStack(spacing: 10) {
            Group {
                if let secondary = presentation.secondary {
                    Button(secondary.title) { viewModel.performNextStep(secondary.action) }
                        .buttonStyle(.bordered)
                        .help(secondary.action == .cancelPreparation
                            ? "Stop finding burst groups. Your ratings and reviewed bursts are kept." : secondary.title)
                }
                if let primary = presentation.primary {
                    Button(primary.title) { viewModel.performNextStep(primary.action) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help(isBlockedByAI ? "Available when the AI work finishes or is cancelled." : "\(primary.title) (⌘↩)")
                }
            }
            .disabled(isBlockedByAI)

            Button("Hide Next Step", systemImage: "xmark") { isHidden = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Hide the next step. Show it again from the View menu.")
        }
        .fixedSize()
    }

    private var preparation: BurstCatalogPreparationPresentation {
        .current(
            burstWorkflow: viewModel.burstWorkflow,
            catalogController: viewModel.catalogController,
            semanticSearchFeature: semanticSearchFeature,
        )
    }

    private static func title(_ preparation: BurstCatalogPreparationPresentation) -> String? {
        switch preparation.activeStage {
        case .semanticIndex: "Comparing photos"
        case .sharpness: "Scoring sharpness"
        case .burstGroups: "Finding burst groups"
        case nil: nil
        }
    }

    private func isPreparing(_ step: NextStep) -> Bool {
        if case .preparing = step { true } else { false }
    }

    private func isFinished(_ step: NextStep) -> Bool {
        if case .finished = step { true } else { false }
    }
}

private struct NextStepStages: View {
    let current: NextStepStage
    let isFinished: Bool

    var body: some View {
        HStack(spacing: 12) {
            ForEach(NextStepStage.allCases, id: \.self) { stage in
                let isDone = isFinished || stage.rawValue < current.rawValue
                HStack(spacing: 4) {
                    if isDone {
                        Image(systemName: "checkmark").imageScale(.small)
                    }
                    Text(title(stage))
                }
                .fontWeight(stage == current ? .semibold : .regular)
                .foregroundStyle(stage == current ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title(stage))
                .accessibilityValue(isDone ? "Done" : stage == current ? "Current" : "Not started")
            }
        }
        .font(.callout)
        .fixedSize()
    }

    private func title(_ stage: NextStepStage) -> LocalizedStringResource {
        switch stage {
        case .prepare: "Prepare"
        case .review: "Review"
        case .finish: "Finish"
        }
    }
}
