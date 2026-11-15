import HermesCore
import SwiftUI

/// Empty conversation placeholder: a new chat shows its agent (avatar, name, what it is), a Bot Chat keeps its glyph.
struct EmptyChat: View {
    let isBot: Bool
    var profile: String?
    /// The chat has no project of its own yet: it starts in the default one.
    var startsInDefaultProject = false
    @Environment(\.botsDirectory) private var directory
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var keyboardUp = false

    /// A phone on its side with the keyboard up leaves the space between the title and the field too small for the glyph.
    private var fits: Bool { !(verticalSizeClass == .compact && keyboardUp) }

    private var agent: BotProfile? {
        profile.flatMap { directory?.bot(named: $0) } ?? (profile == nil ? directory?.bots.first(where: \.isDefault) : nil)
    }

    var body: some View {
        content
            .opacity(fits ? 1 : 0)
            .allowsHitTesting(false)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }

    @ViewBuilder private var content: some View {
        if isBot {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
                .symbolEffect(.pulse, options: .repeat(2))
                .accessibilityHidden(true)
        } else {
            let badge = directory?.avatarBadge(forProfile: profile) ?? .hermes
            VStack(spacing: Theme.Spacing.s) {
                AvatarView(badge: badge, size: 64)
                Text(badge.name).font(.system(.title2, weight: .bold)).foregroundStyle(Theme.ink)
                if let about = agent?.meta?.description?.nonEmpty ?? agent?.description?.nonEmpty {
                    Text(about).font(.subheadline).foregroundStyle(Theme.ink2).lineLimit(3)
                }
                if startsInDefaultProject {
                    Text("New chats start in the default project.").font(.footnote).foregroundStyle(Theme.ink3)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Spacing.xl)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chat.empty")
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
