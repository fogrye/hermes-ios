import HermesCore
import SwiftUI

/// The chat a branched chat came from, as the chat screen shows it.
struct ForkParent: Equatable {
    /// The row to open (the chat list's own row when it is loaded, else a bare one: the chat loads its title itself).
    var summary: SessionSummary
    /// The parent's title when the chat list knows it.
    var title: String?

    /// "Forked from <title>" (the title is unknown for a parent the chat list has not loaded).
    var text: String { title.map { "Forked from \($0)" } ?? "Forked from another chat" }
}

extension ChatViewModel {
    /// The chat this one was branched from, `nil` for an ordinary chat. A chat opened without a list row (a deep link)
    /// learns it from the loaded list. Reads the chat list's rows, so only a view that shows it should call it.
    var forkParent: ForkParent? {
        let known = storedSessionID.flatMap { context.knownSession(SessionKey(id: $0, profile: target.profile)) }
        guard let id = forkParentID ?? known?.forkParentID else { return nil }
        let row = context.knownSession(SessionKey(id: id, profile: target.profile))
        return ForkParent(summary: row ?? SessionSummary(id: id, profile: target.profile), title: row?.title)
    }
}

/// "Forked from <parent>" under the navigation bar of a branched chat: a branch glyph, the parent's title and a tap that
/// opens the parent. A view of its own: it reads the chat list's rows, which the rest of the screen must not.
struct ForkBanner: View {
    let model: ChatViewModel
    @Environment(\.openChat) private var openChat

    var body: some View {
        if let parent = model.forkParent {
            Button { openChat.revealOrReplace(.session(parent.summary)) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink2)
                    label(of: parent).font(.subheadline).fadeTruncation().lineLimit(1)
                    Spacer(minLength: Theme.Spacing.xs)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 40)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.xs)
            .accessibilityLabel(parent.text)
            .accessibilityHint("Opens the original chat")
            .accessibilityIdentifier("chat.fork")
        }
    }

    /// "Forked from" quietly, the parent's title in the primary colour so a long title still reads as a name.
    private func label(of parent: ForkParent) -> Text {
        guard let title = parent.title else { return Text("Forked from another chat").foregroundStyle(Theme.ink2) }
        return Text("\(Text("Forked from ").foregroundStyle(Theme.ink2))\(Text(title).fontWeight(.medium).foregroundStyle(Theme.ink))")
    }
}
