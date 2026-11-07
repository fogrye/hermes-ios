import HermesCore
import SwiftUI
import UIKit

/// The small avatar a chat of a non-default agent carries.
nonisolated struct AgentBadge: Equatable {
    var name: String
    var image: UIImage?
    var color: Color?
    var shape: AvatarShape = .circle
    var emoji: String?
    var seed = ""
    var hasPhoto = false
}

extension BotsViewModel {
    /// The badge of a chat or job that belongs to an agent other than the default one (`nil` for the default agent).
    func badge(forProfile profile: String?) -> AgentBadge? {
        guard let name = ProfileScope.normalized(profile) else { return nil }
        return badge(forAgent: name)
    }

    /// The avatar of the agent that owns a chat or job, the default agent (Hermes) included.
    func avatarBadge(forProfile profile: String?) -> AgentBadge {
        if let name = ProfileScope.normalized(profile) { return badge(forAgent: name) }
        guard let hermes = bots.first(where: \.isDefault) else {
            return AgentBadge(name: "Hermes", image: nil, color: nil, seed: "default")
        }
        return badge(forAgent: hermes.name, bot: hermes, title: hermes.title)
    }

    private func badge(forAgent name: String, bot: BotProfile? = nil, title: String? = nil) -> AgentBadge {
        guard let bot = bot ?? self.bot(named: name) else { return AgentBadge(name: name, image: avatarImage(named: name), color: nil) }
        let look = AvatarLook(bot)
        return AgentBadge(
            name: title ?? bot.title, image: avatarImage(named: bot.name), color: look.color, shape: look.shape, emoji: look.emoji,
            seed: look.seed, hasPhoto: look.hasPhoto
        )
    }
}

/// One row of the chat list: the agent's avatar with the chat's status on it, title, a two-line preview, the age and
/// the unread / pin marks on the trailing edge, and one quiet line for the fork marker or the model and size.
struct SessionRow: View, Equatable {
    var session: SessionSummary
    var now: Date
    /// The agent that owns the chat; `nil` draws Hermes.
    var agent: AgentBadge?
    /// The chat waits for the user's answer to an approval or clarify request.
    var awaitingInput = false
    /// The title of the chat this one was branched from, when it is known (`nil` for a fork whose parent is not loaded).
    var forkParentTitle: String?
    var formatter = RelativeTimeFormatter()

    /// Equal when what is drawn is equal: the session, its agent badge and its age text (`now` itself changes every tick).
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.agent == rhs.agent && lhs.age == rhs.age && lhs.awaitingInput == rhs.awaitingInput
            && lhs.forkParentTitle == rhs.forkParentTitle
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var markSize = 10

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    private var status: RowStatus? {
        if awaitingInput { return .needsInput }
        if session.isActive { return .working }
        return nil
    }

    var body: some View {
        Group {
            if isLargeText {
                // Large text: stack everything so titles wrap instead of truncating to a few letters.
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    HStack(alignment: .center) {
                        RowAvatar(badge: agent, status: status, identifier: session.profile == nil ? "" : "chat.row.agent")
                        Spacer(minLength: Theme.Spacing.s)
                        ageLine
                        marks
                    }
                    textColumn(titleLimit: 3, previewLimit: 3)
                }
            } else {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    RowAvatar(badge: agent, status: status, identifier: session.profile == nil ? "" : "chat.row.agent")
                    textColumn(titleLimit: 1, previewLimit: 2)
                    VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
                        ageLine
                        marks
                    }
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        // The separator starts at the text column, whatever the avatar holds (see `BotRow`).
        .alignmentGuide(.listRowSeparatorLeading) { [inset = separatorInset] _ in inset }
    }

    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    private var separatorInset: CGFloat { isLargeText ? 0 : RowAvatar.size(base: 48, scale: avatarScale) + Theme.Spacing.m }

    private func textColumn(titleLimit: Int, previewLimit: Int) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            Text(session.displayTitle)
                .font(.body.weight(session.unread ? .bold : .semibold))
                .foregroundStyle(session.title == nil ? .secondary : .primary)
                .lineLimit(titleLimit)
            Text(previewText)
                .font(.subheadline)
                .foregroundStyle(awaitingInput ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .fontWeight(awaitingInput ? .medium : .regular)
                // Two lines tall whatever the text, so every row has the same height.
                .lineLimit(previewLimit, reservesSpace: !isLargeText)
            captionLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The fork marker ("Forked from <parent>"), else the model and the size of the chat: one quiet line, always there.
    @ViewBuilder private var captionLine: some View {
        if session.forkParentID != nil {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: "arrow.triangle.branch").font(.caption2.weight(.semibold))
                Text(forkText).lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        } else {
            Text(metaText ?? " ")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
    }

    private var forkText: String {
        forkParentTitle.map { "Forked from \($0)" } ?? "Forked chat"
    }

    private var metaText: String? {
        var parts: [String] = []
        if let model = session.model, !model.isEmpty { parts.append(ModelDisplayName.displayName(model)) }
        if session.messageCount > 0 { parts.append(session.messageCount == 1 ? "1 message" : "\(session.messageCount) messages") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private var ageLine: some View {
        if let age {
            Text(age)
                .font(.footnote)
                .foregroundStyle(session.unread ? .primary : .secondary)
                .monospacedDigit()
        }
    }

    /// Unread: a neutral dot; pinned: a pin. Both may show.
    @ViewBuilder private var marks: some View {
        if session.unread || session.pinned {
            HStack(spacing: Theme.Spacing.xs) {
                if session.pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(35))
                }
                if session.unread {
                    Circle().fill(Theme.unread).frame(width: markSize, height: markSize)
                }
            }
        }
    }

    private var previewText: String {
        if awaitingInput { return "Waiting for your answer" }
        let text = (session.preview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? " " : text
    }

    nonisolated private var age: String? {
        DateGrouping.activityDate(session).map { formatter.string(for: $0, now: now) }
    }

    private var accessibilityText: String {
        var parts = [session.displayTitle]
        if awaitingInput { parts.append("Needs your input") }
        if session.isActive { parts.append("Running") }
        if session.unread { parts.append("Unread") }
        if session.pinned { parts.append("Pinned") }
        if awaitingInput {
            parts.append("Waiting for your answer")
        } else if let preview = session.preview, !preview.isEmpty {
            parts.append(preview)
        }
        if session.forkParentID != nil { parts.append(forkText) }
        parts.append("Agent \(agent?.name ?? "Hermes")")
        if let metaText, session.forkParentID == nil { parts.append(metaText) }
        if let age { parts.append(age) }
        return parts.joined(separator: ", ")
    }
}

#Preview {
    List {
        SessionRow(
            session: SessionSummary(id: "1", title: "List two fruits", preview: "Apple and banana.", unread: true, isActive: true,
                                    lastActive: Date().addingTimeInterval(-300)),
            now: .now
        )
        SessionRow(
            session: SessionSummary(id: "2", title: nil, preview: "", profile: "research", isDefaultProfile: false,
                                    lastActive: Date().addingTimeInterval(-90_000)),
            now: .now,
            agent: AgentBadge(name: "Research", image: nil, color: .teal)
        )
    }
}
