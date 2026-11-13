import SwiftUI

/// Empty conversation placeholder.
struct EmptyChat: View {
    let isBot: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var keyboardUp = false

    /// A phone on its side with the keyboard up leaves the space between the title and the field too small for the glyph.
    private var fits: Bool { !(verticalSizeClass == .compact && keyboardUp) }

    var body: some View {
        Image(systemName: isBot ? "person.crop.circle.badge.questionmark" : "sparkles")
            .font(.system(size: 44, weight: .light))
            .foregroundStyle(.tertiary)
            .symbolEffect(.pulse, options: .repeat(2))
            .opacity(fits ? 1 : 0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                keyboardUp = end.minY < UIScreen.main.bounds.height - 1
            }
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
