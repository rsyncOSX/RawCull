import SwiftUI

/// Says which checks the bursts have had and which ones one button will run.
struct BurstChecksPanel: View {
    let batch: BurstBatchAssessment
    let check: SoftFrameCheck
    /// What is left to check for soft frames in each scope.
    let bursts: SoftFrameBatchBursts
    /// The catalog's part of the state; the panel adds its toggles, the scope and the run.
    let input: BurstChecks.Input
    /// Bursts that are not reviewed.
    let openBursts: Int
    let openCloseCalls: Int
    let aiPhotos: Int
    let aiPhotosInCloseCalls: Int
    /// Why no check can start, or nil.
    let disabledReason: String?
    let hasResults: Bool
    /// Whether the last runs are about the present bursts; otherwise their status isn't shown.
    let ownsAssessment: Bool
    let ownsSoftCheck: Bool
    let startAssessment: (BurstBatchAssessment.Scope, _ includesSoftFrames: Bool) -> Void
    /// Continues the cancelled or interrupted assessment with the bursts it had not finished.
    let resumeAssessment: () -> Void
    let startSoftCheck: (SoftFrameBatchScope) -> Void
    let viewResults: () -> Void

    @AppStorage("burstChecksIncludeSoftFrames") private var wantsSoftFrames = true
    @AppStorage("burstChecksIncludeAIComments") private var wantsAIComments = true
    @State private var onlyCloseCalls = false
    /// Set by Run More Checks, which brings the toggles back after a finished run.
    @State private var choosesMoreChecks = false
    @State private var confirmsClearing = false

    var body: some View {
        let checks = checks
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Burst checks").font(.headline)
                Spacer()
                Text("Never changes your ratings")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HelpButton(topic: .burstGroups)
            }
            .padding(.bottom, 12)

            BurstCheckRow(
                title: "Sharpness ranking", detail: "Puts the sharpest frame first", effect: BurstChecks.sharpnessEffect, status: checks.sharpness,
                outline: checks.sharpnessOutline,
                help: checks.sharpnessOutline == .on
                    ? String(localized: "Sharpness is measured only inside the bird or animal.")
                    : String(localized: "Sharpness is measured without the subject’s outline. Turn on Subject Outline in Scoring Parameters and re-score to change it."),
            )
            BurstCheckRow(
                title: "Soft frames", detail: "Marks frames where the bird or animal looks soft",
                effect: BurstChecks.softFramesEffect, status: checks.softFrames,
                outline: .always,
                isOn: checks.offersSoftFrames ? $wantsSoftFrames : nil,
                help: checks.softFrames == .needsSAM3
                    ? String(localized: "Install the SAM 3 model on the AI tab in Settings.")
                    : String(localized: "Measures sharpness inside the subject’s outline with SAM 3."),
            )
            BurstCheckRow(
                title: "AI comments", detail: "Scores and describes the best two frames in each burst",
                effect: checks.aiCommentsEffect, status: checks.aiComments,
                outline: .notUsed,
                isOn: checks.offersAIComments ? $wantsAIComments : nil,
                help: batch.unavailableReason
                    ?? String(localized: "The local Qwen model looks at the whole photo. Comments may be inaccurate."),
            )

            Divider()
            footer(checks).padding(.top, 14)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator.opacity(0.65), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .confirmationDialog("Delete all AI comments for this catalog and run again?", isPresented: $confirmsClearing) {
            Button("Delete and Run Again", role: .destructive) { run(self.checks) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(usesCloseCalls
                ? "Only the \(openCloseCalls) close calls get new comments. The other bursts are left without."
                : "Every open burst gets new comments. Reviewed bursts are left without.")
        }
    }

    // MARK: State

    private var checks: BurstChecks {
        var input = input
        input.isSAM3Missing = check.isModelMissing
        input.isAIUnavailable = batch.unavailableReason != nil
        input.softBurstsLeft = bursts[softScope].count
        input.softBurstsLeftInAll = bursts.all.count
        input.aiPhotos = aiPhotosInScope
        input.wantsSoftFrames = wantsSoftFrames && !isFinished
        input.wantsAIComments = wantsAIComments && !isFinished
        input.run = currentRun
        return BurstChecks(input)
    }

    private var currentRun: BurstChecks.Run {
        let softBurst = check.phase == .preparing ? nil : min(check.completedBursts + 1, check.totalBursts)
        if batch.isRunning {
            if check.runsInsideAssessment {
                return .softFramesThenAI(burst: softBurst, of: check.totalBursts)
            }
            return .aiComments(
                burst: batch.phase == .preparing ? nil : min(batch.completedBursts + 1, batch.totalBursts), of: batch.totalBursts,
            )
        }
        return isSoftCheckRunning ? .softFrames(burst: softBurst, of: check.totalBursts) : .none
    }

    /// A check over many bursts. A check of the burst on screen shows its progress there.
    private var isSoftCheckRunning: Bool {
        check.isRunning && check.batch != nil && !check.runsInsideAssessment
    }

    /// A finished run shows its results until the user asks for more checks.
    private var isFinished: Bool {
        guard !choosesMoreChecks, !batch.isRunning, !isSoftCheckRunning else { return false }
        if lastRunWasSoftCheck { return check.phase == .finished }
        return showsSavedComments || (ownsAssessment && batch.phase == .finished)
    }

    /// True when the comments are from before this launch or this burst list, and no run followed.
    private var showsSavedComments: Bool {
        input.aiAssessedBursts > 0 && !lastRunWasSoftCheck && (!ownsAssessment || batch.phase == .idle)
    }

    /// True when the soft-frame check ran on its own after any assessment.
    private var lastRunWasSoftCheck: Bool {
        guard ownsSoftCheck, let softStart = check.lastOwnStart else { return false }
        guard ownsAssessment, let assessmentStart = batch.lastStart else { return true }
        return softStart > assessmentStart
    }

    private var usesCloseCalls: Bool {
        onlyCloseCalls && openCloseCalls > 0
    }

    private var softScope: SoftFrameBatchScope {
        usesCloseCalls ? .closestCalls : .all
    }

    private var aiPhotosInScope: Int {
        usesCloseCalls ? aiPhotosInCloseCalls : aiPhotos
    }

    /// The scope of a stopped soft-frame check with bursts left.
    private var softResumeScope: SoftFrameBatchScope? {
        guard lastRunWasSoftCheck, let scope = check.batch?.scope, !bursts[scope].isEmpty else { return nil }
        return switch check.phase {
        case .cancelled, .failed: scope
        default: nil
        }
    }

    private func run(_ checks: BurstChecks) {
        choosesMoreChecks = false
        if checks.runsAIComments {
            startAssessment(usesCloseCalls ? .closestCalls : .all, checks.runsSoftFrames)
        } else if checks.runsSoftFrames {
            startSoftCheck(softScope)
        }
    }

    // MARK: Footer

    @ViewBuilder
    private func footer(_ checks: BurstChecks) -> some View {
        if batch.isRunning || isSoftCheckRunning {
            progress
        } else if input.isScoring {
            note(String(localized: "You can run more checks when scoring finishes."))
        } else if let disabledReason {
            note(disabledReason)
        } else if isFinished {
            VStack(alignment: .leading, spacing: 12) {
                lastRunStatus
                HStack(spacing: 8) {
                    if hasResults {
                        Button("View Results", systemImage: "rectangle.on.rectangle", action: viewResults)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    }
                    if checks.offersSoftFrames || checks.offersAIComments {
                        Button("Run More Checks") { choosesMoreChecks = true }
                    }
                }
                .controlSize(.large)
            }
        } else {
            runControls(checks)
        }
    }

    private func runControls(_ checks: BurstChecks) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !choosesMoreChecks {
                lastRunStatus
            }
            if openBursts == 0 {
                note(String(localized: "Every burst is reviewed, so there is nothing left to check."))
            } else if checks.offersSoftFrames || checks.offersAIComments {
                Picker("Bursts to check", selection: $onlyCloseCalls) {
                    Text("All bursts (\(openBursts))").tag(false)
                    if openCloseCalls > 0 {
                        Text("Only close calls (\(openCloseCalls))").tag(true)
                    }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
                note(String(localized: "Close calls are bursts where the ranking is unsure between two frames. Reviewed bursts are skipped."))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { runButtons(checks) }
                VStack(alignment: .leading, spacing: 8) { runButtons(checks) }
            }
            .controlSize(.large)
            let cost = cost(checks)
            if !cost.isEmpty {
                note(cost)
            }
        }
    }

    @ViewBuilder
    private func runButtons(_ checks: BurstChecks) -> some View {
        resumeButton
        if checks.offersSoftFrames || checks.offersAIComments, openBursts > 0 {
            runButton(checks)
        }
        if hasResults {
            Button("View Results", systemImage: "rectangle.on.rectangle", action: viewResults)
                .fixedSize()
        }
    }

    @ViewBuilder
    private var resumeButton: some View {
        if ownsAssessment, batch.canResume {
            Button("Continue (\(batch.remainingBursts) left)", systemImage: "play.fill") {
                choosesMoreChecks = false
                resumeAssessment()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .help("Finish the stopped run, keeping the present results.")
        } else if let softResumeScope {
            Button("Continue (\(bursts[softResumeScope].count) left)", systemImage: "play.fill") {
                choosesMoreChecks = false
                startSoftCheck(softResumeScope)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .help("Finish the stopped soft-frame check.")
        }
    }

    @ViewBuilder
    private func runButton(_ checks: BurstChecks) -> some View {
        let button = Button(checks.runTitle) {
            if checks.runsAIComments, hasResults {
                confirmsClearing = true
            } else {
                run(checks)
            }
        }
        .disabled(!checks.runsSoftFrames && !checks.runsAIComments)
        .fixedSize()
        if (ownsAssessment && batch.canResume) || softResumeScope != nil {
            button.buttonStyle(.bordered)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    /// What the button would measure and assess.
    private func cost(_ checks: BurstChecks) -> String {
        var parts: [String] = []
        if checks.runsSoftFrames {
            let photos = check.photosToMeasure(in: bursts[softScope])
            let time = ScoringTime.text(seconds: Double(photos) * check.secondsPerPhoto)
            parts.append(String(localized: "Soft frames: \(photos) photos, \(time)"))
        }
        if checks.runsAIComments {
            if let seconds = batch.secondsPerPhoto {
                let time = ScoringTime.text(seconds: Double(aiPhotosInScope) * seconds)
                parts.append(String(localized: "AI comments: \(aiPhotosInScope) photos, \(time)"))
            } else {
                parts.append(String(localized: "AI comments: \(aiPhotosInScope) photos, time known after the first one"))
            }
        }
        if parts.isEmpty, openBursts > 0, checks.offersSoftFrames || checks.offersAIComments {
            let isAnyOn = (checks.offersSoftFrames && wantsSoftFrames) || (checks.offersAIComments && wantsAIComments)
            return isAnyOn
                ? String(localized: "These bursts are already checked.") : String(localized: "Turn on a check to run it.")
        }
        return parts.joined(separator: " · ")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var progress: some View {
        let soft = isSoftCheckRunning
        let isLoading = soft ? check.phase == .preparing
            : batch.phase == .preparing || (batch.phase == .checkingSoftFrames && batch.fractionCompleted == 0)
        let fraction = soft ? Double(check.completedPhotos) / Double(max(check.totalPhotos, 1)) : batch.fractionCompleted
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                if isLoading {
                    ProgressView().progressViewStyle(.linear)
                } else {
                    ProgressView(value: fraction).progressViewStyle(.linear)
                }
                HStack {
                    Text(soft ? check.statusText : batch.statusText)
                    Spacer()
                    if check.phase == .running {
                        let left = Double(check.totalPhotos - check.completedPhotos) * check.secondsPerPhoto
                        Text("\(check.completedPhotos) of \(check.totalPhotos) photos · \(ScoringTime.text(seconds: left)) left")
                    } else if !soft, batch.assessedPhotos + batch.failedPhotos > 0 {
                        let counts = String(localized: "\(batch.assessedPhotos) assessed · \(batch.failedPhotos) failed")
                        if let seconds = batch.secondsPerPhoto {
                            Text("\(counts) · \(ScoringTime.text(seconds: Double(batch.photosLeft) * seconds)) left")
                        } else {
                            Text(counts)
                        }
                    }
                }
                .monospacedDigit()
                .font(.callout)
                .foregroundStyle(.secondary)
                Text(soft
                    ? "If you cancel, finished bursts are kept and you can continue later."
                    : "If you cancel, finished bursts are kept. You can continue until you quit RawCull.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(role: .cancel) {
                if soft {
                    check.cancel()
                } else {
                    batch.cancel()
                }
            } label: {
                Label("Cancel", systemImage: "xmark.circle")
            }
            .controlSize(.large)
            .disabled(soft ? check.phase == .cancelling : batch.phase == .cancelling)
            .help("Stop after the current photo.")
        }
    }

    @ViewBuilder
    private var lastRunStatus: some View {
        if lastRunWasSoftCheck {
            switch check.phase {
            case .finished: status(check.statusText, "checkmark.circle.fill", .green)
            case .failed: status(check.statusText, "exclamationmark.triangle.fill", .orange)
            default: status(check.statusText, "stop.circle", .secondary)
            }
        } else if showsSavedComments {
            status(
                String(localized: "Saved AI comments for \(input.aiAssessedBursts) of \(input.burstCount) bursts."),
                "checkmark.circle.fill", .green,
            )
        } else if ownsAssessment, batch.phase != .idle {
            switch batch.phase {
            case .finished: status(batch.statusText, "checkmark.circle.fill", .green)
            case .failed: status(batch.statusText, "exclamationmark.triangle.fill", .orange)
            default: status(batch.statusText, "stop.circle", .secondary)
            }
        }
    }

    private func status(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .font(.callout)
    }
}

/// One check with its state: a toggle when it can be run, otherwise an icon.
private struct BurstCheckRow: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    /// What the check changes, or what it deletes.
    let effect: String
    let status: BurstChecks.Status
    let outline: BurstChecks.Outline
    var isOn: Binding<Bool>?
    var help = ""

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if let isOn {
                    Toggle(isOn: isOn) { label.padding(.leading, 8) }
                        .toggleStyle(.checkbox)
                } else {
                    Image(systemName: status.isDone ? "checkmark.circle.fill" : "circle.dotted")
                        .foregroundStyle(status.isDone ? Color.green : .secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    label
                }
                Spacer(minLength: 8)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        outlineLabel
                        statusTag
                    }
                    VStack(alignment: .trailing, spacing: 6) {
                        statusTag
                        outlineLabel
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .help(help)
        .accessibilityElement(children: .contain)
    }

    private var outlineLabel: some View {
        Label(outline.text, systemImage: outline.usesOutline ? "person.crop.rectangle" : "rectangle")
            .font(.callout)
            .foregroundStyle(outline.usesOutline ? .primary : .secondary)
            .fixedSize()
    }

    private var statusTag: some View {
        Text(status.text)
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(tagColor)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(tagColor.opacity(0.14), in: .capsule)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(effect, systemImage: deletesComments ? "exclamationmark.triangle" : "info.circle")
                .font(.caption)
                .foregroundStyle(deletesComments ? Color.orange : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var deletesComments: Bool {
        if case .willReplace = status { true } else { false }
    }

    private var tagColor: Color {
        if deletesComments { return .orange }
        if status.isDone { return .green }
        if status.isRunning || status == .includedInScoring { return .accentColor }
        return status == .needsSAM3 || status == .unavailable ? .orange : .secondary
    }
}
