import SwiftUI

/// One child, at its own ideal height, standing on the bottom edge of the space it is offered. A child taller than that space
/// (a phone on its side has little room above the keyboard for a composer with a queue, an attachment and a suggestion list)
/// grows upward over what is above, where a plain stack would let it spill downward and put the field behind the keyboard.
/// The layout itself is never taller than the space it is offered, so a safe-area bar made of it takes at most that.
struct BottomAnchoredLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let ideal = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY - ideal.height), anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: ideal.height)
        )
    }
}

/// A height one view measures (`onGeometryChange`) for another to read. A reference with an observed value, so the screen that
/// holds it and everything between the writer and the reader are not invalidated when it changes, only the views that read
/// `value` in their body. (A `@State` height on the chat screen re-evaluated the whole screen, its toolbar included, on every
/// frame the keyboard moved: the composer's room is measured from the screen's own size.)
@Observable
final class MeasuredHeight {
    var value: CGFloat?
}

extension EnvironmentValues {
    /// The height the chat has between the bottom of the navigation bar and the top of the keyboard (or the bottom edge), for
    /// what the composer stacks above its field; `nil` where the screen has not measured it. Only a suggestion list reads it.
    @Entry var composerRoom: MeasuredHeight?
}
