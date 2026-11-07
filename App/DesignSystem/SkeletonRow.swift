import SwiftUI

/// Placeholder row shown while the first page loads (never a "Loading…" label).
struct SkeletonRow: View {
    var titleWidth: CGFloat = 0.55

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            RowAvatar(badge: AgentBadge(name: " ", image: nil, color: Color(.systemGray5)))
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack(alignment: .center, spacing: Theme.Spacing.l) {
                    bar(height: 15, widthFraction: titleWidth)
                    bar(height: 12, widthFraction: 1).frame(width: 28)
                }
                bar(height: 12, widthFraction: 0.9)
                bar(height: 12, widthFraction: 0.6)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .shimmering()
        .accessibilityHidden(true)
    }

    private func bar(height: CGFloat, widthFraction: CGFloat) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: height / 2.5)
                .fill(Color.primary.opacity(0.1))
                .frame(width: proxy.size.width * widthFraction)
        }
        .frame(height: height)
    }
}

#Preview {
    List {
        SkeletonRow()
        SkeletonRow(titleWidth: 0.4)
        SkeletonRow(titleWidth: 0.7)
    }
}
