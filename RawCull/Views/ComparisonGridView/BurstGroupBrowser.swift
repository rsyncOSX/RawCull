import SwiftUI

/// Previous and next burst buttons for the Burst review toolbar. Browsing
/// skips reviewed and deferred bursts, so it only visits bursts still open
/// for review.
struct BurstGroupBrowser: View {
    let burstWorkflow: BurstWorkflowController
    let groupID: Int

    var body: some View {
        HStack(spacing: 6) {
            Button("Previous Burst", systemImage: "chevron.left") {
                burstWorkflow.openAdjacentOpenBurstGroup(from: groupID, by: -1)
            }
            .disabled(burstWorkflow.adjacentOpenBurstGroupID(from: groupID, by: -1) == nil)
            .help("Open the previous burst that is not reviewed or saved for later")

            Button("Next Burst", systemImage: "chevron.right") {
                burstWorkflow.openAdjacentOpenBurstGroup(from: groupID, by: 1)
            }
            .disabled(burstWorkflow.adjacentOpenBurstGroupID(from: groupID, by: 1) == nil)
            .help("Open the next burst that is not reviewed or saved for later")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
