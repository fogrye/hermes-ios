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

/// The transcript while the stored chat loads (a chat opened for the first time): the last exchange in the text styles and
/// paddings of the real rows (`UserMessageRow`, an assistant paragraph), redacted, bottom-aligned like the transcript it
/// stands in for (the real one is anchored to its end), so the history replaces it where it stands.
struct TranscriptSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Spacer()
            HStack(spacing: 0) {
                Spacer(minLength: 56)
                Text("Can you look at the failing login test and tell me what you would check first?")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
            }
            Text(
                "Start with the timing of the keyboard. The test taps the field before it has focus, which would explain a "
                    + "failure one run in five. Add a wait for the focus and run it twice to be sure."
            )
        }
        .redacted(reason: .placeholder)
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.l)
        .shimmering()
        .accessibilityLabel("Opening chat")
        .accessibilityIdentifier("chat.loading")
    }
}
