import AppKit
import RawCullCore
import SwiftUI

struct BurstGroupHeaderView: View {
    let groupNumber: Int
    let groupID: Int
    let files: [FileItem]
    let burst: [FileItem]
    let analysis: BurstAnalysisResult?
    let onReviewed: (Int) -> Void
    let onDeferred: (Int) -> Void
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(BurstWorkflowController.self) private var burstWorkflow
    @Environment(SoftFrameCheck.self) private var softFrameCheck: SoftFrameCheck?

    private var isReviewed: Bool {
        burstWorkflow.burstGroupReviewState(groupID: groupID) == .reviewed
    }

    private var isDeferred: Bool {
        burstWorkflow.burstGroupReviewState(groupID: groupID) == .deferred
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(groupID == -1 ? "Single Images" : "Burst \(groupNumber.formatted(.number.precision(.integerLength(2))))")
                    .font(.headline)
                Text(groupID == -1 ? "\(files.count) images" : "\(files.count) frames")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                softFrameSummary
            }

            Spacer(minLength: 12)

            Button {
                burstWorkflow.compareBurstGroup(files)
            } label: {
                Label("Open burst", systemImage: "arrow.right")
            }
            .controlSize(.regular)
            .buttonStyle(.borderedProminent)
            .help("Open this burst for review")

            BurstAssessmentButton(catalog: catalog, files: files)

            if groupID == -1 || analysis != nil {
                Button {
                    onReviewed(groupID)
                } label: {
                    if isReviewed {
                        Label("Undo Reviewed", systemImage: "checkmark.circle.fill")
                    } else {
                        Label("Mark Reviewed", systemImage: "checkmark.circle")
                    }
                }
                .controlSize(.regular)
                .buttonStyle(.bordered)
                .tint(isReviewed ? .green : nil)
                .help(isReviewed ? "Unmark this burst as reviewed" : "Mark this burst as reviewed")
                .accessibilityValue(isReviewed ? "Selected" : "Not selected")

                Button {
                    onDeferred(groupID)
                } label: {
                    Label("Save for Later", systemImage: isDeferred ? "clock.badge.checkmark.fill" : "clock.arrow.circlepath")
                }
                .controlSize(.regular)
                .buttonStyle(.bordered)
                .tint(isDeferred ? .orange : nil)
                .help(isDeferred ? "Return this burst to the open bursts" : "Set this burst aside and decide it later")
                .accessibilityValue(isDeferred ? "Selected" : "Not selected")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        // Saved results are otherwise read only by Burst Groups and the open burst.
        .task(id: SoftFrameRestoreID(files: burst.map(\.id), model: softFrameCheck?.modelIdentity)) {
            await softFrameCheck?.restore(burst)
        }
    }

    private struct SoftFrameRestoreID: Equatable {
        let files: [FileItem.ID]
        let model: String?
    }

    @ViewBuilder
    private var softFrameSummary: some View {
        if let summary = BurstSoftFrames(burst: burst, check: softFrameCheck).listSummary {
            Label {
                Text(verbatim: summary.text)
            } icon: {
                Image(systemName: summary.hasMarks ? "circle.dotted" : "checkmark.circle")
            }
            .font(summary.hasMarks ? .callout.weight(.semibold) : .callout)
            .foregroundStyle(summary.hasMarks ? .primary : .secondary)
            .lineLimit(1)
            .help("From the soft-frame check. Open the burst to see which frames are marked.")
        }
    }
}
