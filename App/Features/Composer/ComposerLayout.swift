import SwiftUI

/// The composer's idle block: the text field on top at the full width, and under it one row of controls (attach, the context
/// pills, then the queue and the primary button at the trailing edge). Four subviews, in this order: attach, field, pills,
/// trailing.
///
/// One layout instead of two view trees, so the field (a `UITextView`) keeps its identity, and its focus, when the phone
/// turns: on its side the same four views sit in one row (field between attach and trailing, the pills beside the field
/// while there is room, none with the keyboard up or a card waiting).
struct ComposerLayout: Layout {
    /// Single row (a phone on its side): attach, field, then the pills while `showsPills` (capped at `maxPillsWidth`, they
    /// scroll past it), then the trailing controls. A phone upright has the field-first two rows instead.
    let isTight: Bool
    let showsPills: Bool
    /// The height of the controls row (its buttons draw taller, up to their hit area, and overflow it evenly).
    let controlsHeight: CGFloat
    let spacing: CGFloat
    private let maxPillsWidth: CGFloat = 200

    /// The pills' share of the single row, with the gap that goes with it.
    private func rowPills(_ subviews: Subviews) -> CGFloat {
        guard showsPills else { return 0 }
        return min(subviews[2].sizeThatFits(.unspecified).width, maxPillsWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        let attach = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[3].sizeThatFits(.unspecified)
        if isTight {
            let pills = rowPills(subviews)
            let fieldWidth = max(0, width - attach.width - trailing.width - pills - (pills > 0 ? 3 : 2) * spacing)
            let field = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
            return CGSize(width: width, height: max(field.height, attach.height, trailing.height))
        }
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: field.height + spacing + controlsHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard subviews.count == 4 else { return }
        let attach = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[3].sizeThatFits(.unspecified)
        if isTight {
            let pills = rowPills(subviews)
            let fieldWidth = max(0, bounds.width - attach.width - trailing.width - pills - (pills > 0 ? 3 : 2) * spacing)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: .unspecified)
            subviews[1].place(
                at: CGPoint(x: bounds.minX + attach.width + spacing, y: bounds.maxY), anchor: .bottomLeading,
                proposal: ProposedViewSize(width: fieldWidth, height: nil)
            )
            subviews[2].place(
                at: CGPoint(x: bounds.maxX - trailing.width - spacing, y: bounds.midY), anchor: .trailing,
                proposal: ProposedViewSize(width: pills, height: pills > 0 ? controlsHeight : 0)
            )
            subviews[3].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing, proposal: .unspecified)
            return
        }
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subviews[1].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: field.height))
        let midY = bounds.minY + field.height + spacing + controlsHeight / 2
        subviews[0].place(at: CGPoint(x: bounds.minX, y: midY), anchor: .leading, proposal: .unspecified)
        subviews[3].place(at: CGPoint(x: bounds.maxX, y: midY), anchor: .trailing, proposal: .unspecified)
        let pillsWidth = max(0, bounds.width - attach.width - trailing.width - 2 * spacing)
        subviews[2].place(
            at: CGPoint(x: bounds.minX + attach.width + spacing, y: midY), anchor: .leading,
            proposal: ProposedViewSize(width: pillsWidth, height: controlsHeight)
        )
    }
}
