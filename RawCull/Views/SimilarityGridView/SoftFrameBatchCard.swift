import SwiftUI

/// Burst list card that checks the close calls, or every open burst, for soft frames.
struct SoftFrameBatchCard: View {
    let check: SoftFrameCheck
    /// What is left to check in each scope.
    let bursts: SoftFrameBatchBursts
    /// Why a check can't start, or nil.
    let disabledReason: String?
    /// Whether the check's last run covered many bursts of this burst analysis.
    let ownsLastRun: Bool
    let start: (SoftFrameBatchScope) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "circle.dotted")
                    .font(.title2)
                    .foregroundStyle(.blue)
                    .frame(width: 52, height: 52)
                    .background(Color.blue.opacity(0.13), in: .rect(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Soft-frame check").font(.headline)
                    Text(
                        "Find possibly soft frames by measuring inside the subject’s outline, without the AI assessment. "
                            + "The AI assessment runs this check too, and scoring with Subject Outline on already counts as checked. "
                            + "Reviewed bursts are skipped. Nothing is rated or moved.",
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if check.runsInsideAssessment {
                    EmptyView()
                } else if isRunning {
                    Button(role: .cancel, action: check.cancel) {
                        Label("Cancel", systemImage: "xmark.circle")
                    }
                    .controlSize(.large)
                    .disabled(check.phase == .cancelling)
                    .help("Stop after the current frame. Measured frames are kept.")
                } else if isComplete {
                    Label("Completed", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                } else {
                    HStack(spacing: 8) {
                        if let resumeScope {
                            Button { start(resumeScope) } label: {
                                Label("Continue (\(bursts[resumeScope].count) left)", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(disabledReason != nil)
                            .help(disabledReason ?? detail(for: resumeScope))
                        }
                        startButton(.closestCalls)
                        startButton(.all)
                    }
                }
            }

            if isRunning {
                progress
            } else if check.runsInsideAssessment {
                Text("Checking as part of the AI assessment.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if ownsLastRun, check.phase != .idle {
                Label {
                    Text(statusText)
                } icon: {
                    Image(systemName: statusSymbol)
                        .foregroundStyle(statusColor)
                }
                .font(.callout)
            } else {
                Text(disabledReason ?? summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator.opacity(0.65), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    /// A run of this card's own. A check inside the AI assessment shows its progress there.
    private var isRunning: Bool {
        check.isRunning && check.batch != nil && !check.runsInsideAssessment
    }

    /// True when nothing is left to check, so the buttons give way to a message.
    private var isComplete: Bool {
        disabledReason == nil && bursts.all.isEmpty
    }

    /// The scope of a stopped run with bursts left.
    private var resumeScope: SoftFrameBatchScope? {
        guard ownsLastRun, let scope = check.batch?.scope, !bursts[scope].isEmpty else { return nil }
        return switch check.phase {
        case .cancelled, .failed: scope
        default: nil
        }
    }

    private func startButton(_ scope: SoftFrameBatchScope) -> some View {
        let count = bursts[scope].count
        let reason = disabledReason ?? (count == 0 ? emptyReason(scope) : nil)
        return Button { start(scope) } label: {
            switch scope {
            case .closestCalls: Label("Check Closest Calls (\(count))", systemImage: "circle.dotted")
            case .all: Label("Check All Bursts (\(count))", systemImage: "square.stack.3d.up")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(reason != nil)
        .help(reason ?? detail(for: scope))
    }

    private func emptyReason(_ scope: SoftFrameBatchScope) -> String {
        switch scope {
        case .closestCalls: String(localized: "No open close calls are left to check.")
        case .all: String(localized: "Every open burst is checked.")
        }
    }

    // MARK: Text

    private var summary: String {
        if bursts.all.isEmpty {
            return emptyReason(.all)
        }
        let all = String(localized: "All bursts: \(detail(for: .all))")
        return bursts.closestCalls.isEmpty ? all
            : String(localized: "Closest calls: \(detail(for: .closestCalls)). ") + all
    }

    private func detail(for scope: SoftFrameBatchScope) -> String {
        let photos = check.photosToMeasure(in: bursts[scope])
        return String(localized: "\(photos) photos, \(Self.duration(seconds: Double(photos) * check.secondsPerPhoto))")
    }

    static func duration(seconds: Double) -> String {
        ScoringTime.text(seconds: seconds)
    }

    /// Says what was checked, what was found and where to see it.
    static func completionMessage(bursts: Int, softFrames: Int, softBursts: Int) -> String {
        let checked = bursts == 1
            ? String(localized: "Check completed for 1 burst.")
            : String(localized: "Check completed for \(bursts) bursts.")
        guard softFrames > 0 else {
            return checked + " " + String(localized: "No possibly soft frames were found.")
        }
        let frames = softFrames == 1 ? String(localized: "1 frame") : String(localized: "\(softFrames) frames")
        let found = softBursts == 1
            ? String(localized: "\(frames) in 1 burst may be soft.")
            : String(localized: "\(frames) in \(softBursts) bursts may be soft.")
        return [checked, found, String(localized: "Open a burst to see the marked frames.")].joined(separator: " ")
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            if check.phase == .preparing {
                ProgressView().progressViewStyle(.linear)
            } else {
                ProgressView(value: Double(check.completedPhotos), total: Double(max(check.totalPhotos, 1)))
                    .progressViewStyle(.linear)
            }
            HStack {
                Text(statusText)
                Spacer()
                if check.phase == .running {
                    let left = check.totalPhotos - check.completedPhotos
                    Text("\(check.completedPhotos) of \(check.totalPhotos) photos · \(Self.duration(seconds: Double(left) * check.secondsPerPhoto)) left")
                        .monospacedDigit()
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch check.phase {
        case .idle:
            return ""

        case .preparing:
            return String(localized: "Loading SAM 3…")

        case .running:
            return String(localized: "Checking burst \(min(check.completedBursts + 1, check.totalBursts)) of \(check.totalBursts)")

        case .cancelling:
            return String(localized: "Cancelling after the current frame…")

        case .finished:
            let soft = check.possiblySoftCounts
            return Self.completionMessage(bursts: check.totalBursts, softFrames: soft.frames, softBursts: soft.bursts)

        case .cancelled:
            return String(localized: "Cancelled after \(check.completedBursts) of \(check.totalBursts) bursts. Measured frames are kept.")

        case let .failed(message):
            return message
        }
    }

    private var statusSymbol: String {
        switch check.phase {
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        default: "stop.circle"
        }
    }

    private var statusColor: Color {
        switch check.phase {
        case .finished: .green
        case .failed: .orange
        default: .secondary
        }
    }
}
