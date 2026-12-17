import OSLog
import RawCullCore
import SwiftUI

struct BurstWorkspaceHeader: View {
    let catalog: CatalogWorkspace
    let burstWorkflow: BurstWorkflowController
    let similarityFeature: RawCullSimilarityFeature
    let groupID: Int
    @Binding var sortBySharpness: Bool
    @AppStorage(NextStepSettings.hiddenKey) private var hidesNextStep = false

    private var burstNumber: Int {
        burstWorkflow.burstNumber(groupID: groupID)
    }

    private var titleDetails: [String] {
        guard groupID != -1 else {
            return [String(localized: "\(burstWorkflow.singleImageReviewFiles.count) images")]
        }
        var details = [String]()
        if let count = similarityFeature.burstGroups.first(where: { $0.id == groupID })?.fileIDs.count {
            details.append(String(localized: "\(count) frames"))
        }
        if let result = burstWorkflow.burstAnalysisResult(for: groupID) {
            details.append(BurstCloseUpEvidencePresenter.confidenceText(
                result.confidence, isSharpest: BurstGroupPresentation.topRankedIsSharpest(in: result),
            ))
        }
        details.append(openPosition)
        return details
    }

    /// Where this burst sits among the bursts still open for review.
    private var openPosition: String {
        let openIDs = burstWorkflow.openBurstGroupIDs
        if let index = openIDs.firstIndex(of: groupID) {
            return String(localized: "\(index + 1) of \(openIDs.count) open")
        }
        return openIDs.isEmpty ? String(localized: "None open") : String(localized: "\(openIDs.count) open")
    }

    private var isReviewed: Bool {
        burstWorkflow.burstGroupReviewState(groupID: groupID) == .reviewed
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                burstWorkflow.returnToActiveBurstGroupView()
            } label: {
                Label("Burst list", systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help("Return to Burst list (R)")

            ReviewTitleBlock(
                title: groupID == -1 ? String(localized: "Single Images") : ReviewTitleBlock.burstTitle(position: burstNumber),
                folder: catalog.selectedSource?.name,
                details: titleDetails,
            )
            .layoutPriority(-1)
            Spacer()

            if groupID != -1 {
                Picker(selection: $sortBySharpness) {
                    Text("Ranking").tag(false)
                    Text("Sharpness").tag(true)
                } label: {
                    Text("Sort burst")
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 290)
                .fixedSize(horizontal: false, vertical: true)
                .help("Change the display order. Ranking also weighs focus point, subject and exposure. Sharpness orders frames by sharpness score, sharpest first, or by the soft-frame check in a checked burst.")
            }

            BurstAssessmentButton(
                catalog: catalog,
                files: catalog.files.filter { file in
                    similarityFeature.burstGroups.first(where: { $0.id == groupID })?.fileIDs.contains(file.id) == true
                },
                fromBurstViewer: true,
            )
            // The next-step bar has Mark Reviewed; undoing it stays here.
            if isReviewed || hidesNextStep {
                reviewButton
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    @ViewBuilder
    private var reviewButton: some View {
        if isReviewed {
            reviewButtonContent
                .buttonStyle(.bordered)
        } else {
            reviewButtonContent
                .buttonStyle(.borderedProminent)
        }
    }

    private var reviewButtonContent: some View {
        Button {
            // Like AI Assessment, marking a burst reviewed moves on to the next open one.
            if burstWorkflow.toggleBurstGroupReviewed(groupID: groupID), groupID != -1 {
                burstWorkflow.openNextOpenBurstGroup()
            }
        } label: {
            if isReviewed {
                Label("Undo Reviewed", systemImage: "checkmark.circle.fill")
            } else {
                Label("Mark Reviewed", systemImage: "checkmark.circle")
            }
        }
        .controlSize(.small)
        .help(isReviewed ? "Unmark this burst as reviewed" : "Mark this burst as reviewed and open the next open burst")
        .accessibilityValue(isReviewed ? "Selected" : "Not selected")
    }
}
