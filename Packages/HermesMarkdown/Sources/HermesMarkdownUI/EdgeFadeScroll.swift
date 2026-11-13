import SwiftUI

/// Which sides of a horizontal scroll view have more content than is showing.
struct ScrollEdges: Equatable, Sendable {
    var leading = false
    var trailing = false

    /// Edges are "left" and "right" on screen (scroll offsets are physical), whatever the layout direction.
    nonisolated static func edges(offset: CGFloat, content: CGFloat, container: CGFloat, tolerance: CGFloat = 1) -> Self {
        Self(leading: offset > tolerance, trailing: offset + container < content - tolerance)
    }
}

/// A horizontally scrolling area (a table, a code block) that fades out the side that has more content: the right edge at
/// rest, the left edge once scrolled to the end, both in the middle, none when everything fits. A fade says "there is
/// more" without the hard crop of the edge.
///
/// Driven by `onScrollGeometryChange` with a two-`Bool` value: the body is evaluated only when a side flips, not per
/// frame of scrolling. The mask changes painting only, never size or position.
struct FadingHorizontalScroll<Content: View>: View {
    private let content: Content
    private let fadeWidth: CGFloat
    private let fillsWidth: Bool

    @State private var edges = ScrollEdges()

    /// `fillsWidth`: the content is at least as wide as the scroll view (a flexible content then spreads over it, e.g. the
    /// row bands of a diff), and as wide as it needs to be when that is more.
    init(fadeWidth: CGFloat = 28, fillsWidth: Bool = false, @ViewBuilder content: () -> Content) {
        self.fadeWidth = fadeWidth
        self.fillsWidth = fillsWidth
        self.content = content()
    }

    var body: some View {
        ScrollView(.horizontal) {
            if fillsWidth {
                // The clear strip is as wide as the scroll view and sets the stack's least width; the content (flexible) then
                // takes the stack's width, which is the wider of the two.
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(height: 0).containerRelativeFrame(.horizontal)
                    content.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                content
            }
        }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
                .edges(offset: geometry.contentOffset.x, content: geometry.contentSize.width, container: geometry.containerSize.width)
            } action: { _, new in
                edges = new
            }
            .mask { EdgeFadeMask(edges: edges, width: fadeWidth) }
            .animation(.smooth(duration: 0.2), value: edges)
    }
}

/// Opaque in the middle, transparent at the sides that fade.
private struct EdgeFadeMask: View {
    let edges: ScrollEdges
    let width: CGFloat

    var body: some View {
        Rectangle()
            .fill(.black)
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
                    .opacity(edges.leading ? 1 : 0)
                    .blendMode(.destinationOut)
            }
            .overlay(alignment: .trailing) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
                    .opacity(edges.trailing ? 1 : 0)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
    }
}
