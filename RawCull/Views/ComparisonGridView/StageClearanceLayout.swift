import SwiftUI

/// Centres one view across the stage, as if nothing floated over it, then keeps it
/// clear of a panel at the trailing edge. The view gets narrower before it moves.
struct StageClearanceLayout: Layout {
    var margin: CGFloat
    /// Space taken by the floating panel, measured from the trailing edge.
    var trailingClearance: CGFloat = 0

    /// Where the view goes. `fittedWidth` gives the width the view takes when offered a width.
    static func placement(
        in width: CGFloat, margin: CGFloat, trailingClearance: CGFloat, fittedWidth: (CGFloat) -> CGFloat,
    ) -> (minX: CGFloat, offeredWidth: CGFloat) {
        let offered = max(0, width - 2 * margin)
        let ideal = fittedWidth(offered)
        let centredX = (width - ideal) / 2
        let limit = width - trailingClearance
        guard trailingClearance > 0, centredX + ideal > limit else { return (centredX, offered) }

        let leading = max(centredX, margin)
        let available = max(0, limit - leading)
        return (max(margin, min(leading, limit - fittedWidth(available))), available)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        guard let width = proposal.width, width.isFinite else {
            let size = subview.sizeThatFits(proposal)
            return CGSize(width: size.width + 2 * margin, height: size.height)
        }
        let offered = placement(of: subview, in: width).offeredWidth
        return CGSize(width: width, height: subview.sizeThatFits(.init(width: offered, height: proposal.height)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let subview = subviews.first else { return }
        let placement = placement(of: subview, in: bounds.width)
        subview.place(
            at: CGPoint(x: bounds.minX + placement.minX, y: bounds.minY),
            proposal: .init(width: placement.offeredWidth, height: bounds.height),
        )
    }

    private func placement(of subview: LayoutSubview, in width: CGFloat) -> (minX: CGFloat, offeredWidth: CGFloat) {
        Self.placement(in: width, margin: margin, trailingClearance: trailingClearance) {
            subview.sizeThatFits(.init(width: $0, height: nil)).width
        }
    }
}
