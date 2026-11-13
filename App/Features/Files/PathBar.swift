import HermesCore
import SwiftUI

/// The folders from the top of what the server shares down to the one on screen, one tappable crumb each. A fixed-height strip
/// that scrolls sideways and rests on its last crumb, so it is complete in the first frame (the path is known when the screen
/// opens) and never grows. `isInline` is the same crumbs without the bar behind them, for the navigation bar's title slot (a
/// phone on its side has no height for a strip of its own).
struct PathBar: View {
    let path: String
    let top: String
    var isInline = false
    let go: (String) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var stripHeight = 36
    @ScaledMetric(relativeTo: .subheadline) private var inlineHeight = 30

    private var height: CGFloat { isInline ? inlineHeight : stripHeight }

    var body: some View {
        let crumbs = FilePaths.crumbs(for: path, from: top)
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.xs) {
                    ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        let isLast = index == crumbs.count - 1
                        Button { go(crumb.path) } label: {
                            Text(crumb.name)
                                .font(.subheadline.weight(isLast ? .semibold : .regular))
                                .foregroundStyle(isLast ? Color.primary : Color.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, Theme.Spacing.xs)
                                .padding(.vertical, Theme.Spacing.xs)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLast)
                        .id(crumb.id)
                        .accessibilityIdentifier("files.crumb")
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
            }
            .frame(height: height)
            .onAppear { proxy.scrollTo(crumbs.last?.id, anchor: .trailing) }
            .onChange(of: path) { proxy.scrollTo(crumbs.last?.id, anchor: .trailing) }
        }
        .background(isInline ? AnyShapeStyle(Color.clear) : AnyShapeStyle(.bar))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files.pathBar")
    }
}
