import SwiftUI

/// Empty conversation placeholder.
struct EmptyChat: View {
    let isBot: Bool

    var body: some View {
        Image(systemName: isBot ? "person.crop.circle.badge.questionmark" : "sparkles")
            .font(.system(size: 44, weight: .light))
            .foregroundStyle(.tertiary)
            .symbolEffect(.pulse, options: .repeat(2))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// Redacted placeholder rows while the stored transcript loads.
struct TranscriptSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack {
                Spacer(minLength: 80)
                RoundedRectangle(cornerRadius: Theme.Radius.bubble).fill(.quaternary).frame(height: 44)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                ForEach([1.0, 0.92, 0.6], id: \.self) { fraction in
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                        .frame(height: 14)
                        .containerRelativeFrame(.horizontal) { width, _ in Self.lineWidth(container: width, fraction: fraction) }
                }
            }
            Spacer()
        }
        .padding(Theme.Spacing.l)
        .shimmering()
        .accessibilityLabel("Opening chat")
        .accessibilityIdentifier("chat.loading")
    }

    /// Width of a skeleton line inside the screen padding; never negative, even before the first layout pass
    /// (a container narrower than the padding made SwiftUI log "Invalid frame dimension").
    nonisolated static func lineWidth(container: CGFloat, fraction: CGFloat) -> CGFloat {
        max(0, container - 2 * Theme.Spacing.l) * fraction
    }
}
