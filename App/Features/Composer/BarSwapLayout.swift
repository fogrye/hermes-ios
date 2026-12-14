import SwiftUI

/// The composer's input row and a bar (the voice bar, the dictation bar) in one container, both always laid out. The
/// container's height is the composer row's while `progress` is 0 and the bar's at 1, and it follows `progress` frame by
/// frame when that animates, so the glass around it, the transcript's bottom inset and the cross-fade of the two contents
/// are one motion. (An if/else swap changes the container's height in one step: the glass would follow at once while the
/// contents fade.)
///
/// Two subviews, in this order: the composer row, then the bar. Each is laid out at its own natural height, centred in the
/// container, so whichever is fading out or in stays centred in the glass while the glass grows or shrinks.
struct BarSwapLayout: Layout {
    /// 0 = the composer row, 1 = the bar.
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let row = subviews.first else { return .zero }
        let rowSize = row.sizeThatFits(proposal)
        guard subviews.count > 1 else { return rowSize }
        let barSize = subviews[1].sizeThatFits(proposal)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? max(rowSize.width, barSize.width)
        return CGSize(width: width, height: rowSize.height + (barSize.height - rowSize.height) * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subview.place(
                at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: bounds.width, height: size.height)
            )
        }
    }
}

/// Fades one of the two contents of `BarSwapLayout` from the same animated `progress` as the container's height, so the
/// old content is gone before the new one shows (they never stand on each other half transparent): the outgoing content
/// fades over the first part of the swap, the incoming one over the rest.
struct BarSwapFade: ViewModifier, Animatable {
    /// 0 = the composer row, 1 = the bar (the container's progress).
    var progress: CGFloat
    /// The content shown at progress 1 (the bar) rather than at 0 (the composer row).
    let showsAtEnd: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// Where the outgoing content is gone and the incoming one starts, as a share of the swap.
    private static let outEnd: CGFloat = 0.45
    private static let inStart: CGFloat = 0.45

    func body(content: Content) -> some View {
        let value = showsAtEnd
            ? (progress - Self.inStart) / (1 - Self.inStart)
            : 1 - progress / Self.outEnd
        content.opacity(min(1, max(0, value)))
    }
}

/// The composer's input row with a bar swapping in and out of it. Owns the one animated `progress` that the container's
/// height and both fades follow. The bar is in the view tree only from the moment it is wanted until its closing motion has
/// finished (so nothing of it is left on screen or in the accessibility tree in between); it is mounted at progress 0 first
/// and animated from there on the next update, so it never pops in at its end value. Whichever bar it is, a change between
/// two bars that are wanted one after the other (a voice session ending as a recording starts) is one motion too: the bar
/// stays mounted and `progress` stays at 1.
struct BarSwapRow<Row: View, Bar: View>: View {
    /// A bar is wanted (a voice session or a recording is running in this chat).
    let isActive: Bool
    @ViewBuilder let row: Row
    @ViewBuilder let bar: Bar

    @State private var progress: CGFloat = 0
    @State private var barMounted = false
    /// The target of the last motion (a bar wanted again before the closing motion ends keeps the bar).
    @State private var isOpen = false

    private static var motion: Animation { .smooth(duration: 0.25) }

    var body: some View {
        BarSwapLayout(progress: progress) {
            row
                .modifier(BarSwapFade(progress: progress, showsAtEnd: false))
                .allowsHitTesting(!isActive)
                .accessibilityHidden(isActive)
            if isActive || barMounted {
                bar
                    .modifier(BarSwapFade(progress: progress, showsAtEnd: true))
                    .allowsHitTesting(isActive)
                    .transition(.identity)
            }
        }
        .onChange(of: isActive) { _, active in
            isOpen = active
            if active {
                barMounted = true
                withAnimation(Self.motion) { progress = 1 }
            } else {
                withAnimation(Self.motion, completionCriteria: .removed) {
                    progress = 0
                } completion: {
                    if !isOpen { barMounted = false }
                }
            }
        }
        .onAppear {
            // Shown while a bar is already wanted: straight to the bar.
            guard isActive, !isOpen else { return }
            isOpen = true
            barMounted = true
            progress = 1
        }
    }
}
