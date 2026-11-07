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

extension AgentBadge {
    /// Hermes' own avatar as the Bots list draws it unless the user customised it (violet squircle); what a row shows
    /// before the Bots list has loaded, so the avatar does not change look when it arrives.
    @MainActor static var hermes: AgentBadge {
        let look = AvatarLook(BotProfile(name: "default", isDefault: true))
        return AgentBadge(name: "Hermes", image: nil, color: look.color, shape: look.shape, emoji: look.emoji, seed: look.seed)
    }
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
        guard let hermes = bots.first(where: \.isDefault) else { return .hermes }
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

/// One row of the chat list, laid out like Messages: the agent's avatar with the chat's status on it, the title with the
/// age on its baseline, and under it up to two lines of what was last said, with the unread / pin marks on the trailing
/// edge. A row has only the lines it has something for: no preview, no second line.
struct SessionRow: View, Equatable {
    var session: SessionSummary
    var now: Date
    /// The agent that owns the chat; `nil` draws Hermes.
    var agent: AgentBadge?
    /// The chat waits for the user's answer to an approval or clarify request.
    var awaitingInput = false
    /// The title of the chat this one was branched from, when it is known (`nil` for a fork whose parent is not loaded).
    var forkParentTitle: String?
    /// The last message of the chat, when its transcript has been fetched (`ChatPreviewStore`).
    var last: ChatPreview?
    /// What the running turns do. Read in the body only for a row the server calls active, so only those rows follow its
    /// changes; not part of equality (a reference).
    var tools: RunningTools?
    var formatter = RelativeTimeFormatter()

    /// Equal when what is drawn is equal: the session, its agent badge, its last message and its age text (`now` itself
    /// changes every tick).
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.agent == rhs.agent && lhs.age == rhs.age && lhs.awaitingInput == rhs.awaitingInput
            && lhs.forkParentTitle == rhs.forkParentTitle && lhs.last == rhs.last
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var markSize = 10
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    /// One preview line: the trailing marks are centered on the first one.
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    private var status: RowStatus? {
        if awaitingInput { return .needsInput }
        if session.isActive { return .working }
        return nil
    }

    /// The step of the running turn, when this socket sees it (an inactive row never asks).
    private var live: RunningTools.Status? {
        guard session.isActive, !awaitingInput else { return nil }
        return tools?.status(forStored: session.id)
    }

    var body: some View {
        let preview = RowPreview.resolve(title: session.title, serverPreview: session.preview, last: last)
        let live = live
        Group {
            if isLargeText {
                // Large text: stack everything so titles wrap instead of truncating to a few letters.
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    HStack(alignment: .center) {
                        avatar
                        Spacer(minLength: Theme.Spacing.s)
                        ageLine
                        marks
                    }
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        title.lineLimit(3)
                        subtitle(preview, live: live, lineLimit: 3)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    avatar
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            title.lineLimit(1)
                            Spacer(minLength: 0)
                            ageLine
                        }
                        if hasSubtitle(preview, live: live) || hasMarks {
                            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                                subtitle(preview, live: live, lineLimit: 2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                marks.frame(height: lineHeight)
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(preview, live: live))
        // The separator starts at the text column, whatever the avatar holds (see `BotRow`).
        .alignmentGuide(.listRowSeparatorLeading) { [inset = separatorInset] _ in inset }
    }

    private var separatorInset: CGFloat { isLargeText ? 0 : RowAvatar.separatorInset(scale: avatarScale) }

    private var avatar: some View {
        RowAvatar(badge: agent, status: status, identifier: session.profile == nil ? "" : "chat.row.agent")
    }

    private var title: some View {
        Text(session.displayTitle)
            .font(.body.weight(session.unread ? .bold : .semibold))
            .foregroundStyle(session.title == nil ? .secondary : .primary)
    }

    @ViewBuilder private var ageLine: some View {
        if let age {
            Text(age)
                .font(.subheadline)
                .foregroundStyle(session.unread ? .primary : .secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    // MARK: Second line

    private var isFork: Bool { session.forkParentID != nil }

    private func hasSubtitle(_ preview: RowPreview?, live: RunningTools.Status?) -> Bool {
        awaitingInput || live != nil || preview != nil || isFork
    }

    /// What the chat last said (a fork: starting with its marker, or the marker alone), "Waiting for your answer" while
    /// it needs an answer, the running step while a turn runs. The step is drawn over the preview, which keeps its space,
    /// so a row does not change height every time a tool starts or ends.
    @ViewBuilder private func subtitle(_ preview: RowPreview?, live: RunningTools.Status?, lineLimit: Int) -> some View {
        if awaitingInput {
            Text("Waiting for your answer")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(lineLimit)
        } else if hasSubtitle(preview, live: live) {
            ZStack(alignment: .topLeading) {
                previewText(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(lineLimit)
                    .opacity(live == nil ? 1 : 0)
                if let live {
                    Text(live.line)
                        .font(.subheadline)
                        .foregroundStyle(Theme.working)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: live)
        }
    }

    private func previewText(_ preview: RowPreview?) -> Text {
        let mark = Text(Image(systemName: "arrow.triangle.branch")).font(.caption.weight(.semibold))
        let who = Text(verbatim: "You: ").foregroundStyle(.primary)
        let body = preview?.text ?? (isFork ? forkText : "")
        switch (isFork, preview?.fromUser == true) {
        case (true, true): return Text("\(mark) \(who)\(body)")
        case (true, false): return Text("\(mark) \(body)")
        case (false, true): return Text("\(who)\(body)")
        case (false, false): return Text(verbatim: body)
        }
    }

    private var forkText: String {
        forkParentTitle.map { "Forked from \($0)" } ?? "Forked chat"
    }

    // MARK: Trailing marks

    private var hasMarks: Bool { session.unread || session.pinned }

    /// Unread: a neutral dot; pinned: a pin. Both may show.
    @ViewBuilder private var marks: some View {
        if hasMarks {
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

    nonisolated private var age: String? {
        DateGrouping.activityDate(session).map { formatter.string(for: $0, now: now) }
    }

    private func accessibilityText(_ preview: RowPreview?, live: RunningTools.Status?) -> String {
        var parts = [session.displayTitle]
        if awaitingInput { parts.append("Needs your input") }
        if session.isActive { parts.append("Running") }
        if session.unread { parts.append("Unread") }
        if session.pinned { parts.append("Pinned") }
        if awaitingInput {
            parts.append("Waiting for your answer")
        } else if let live {
            parts.append(live.line)
        } else if let preview {
            parts.append((preview.fromUser ? "You: " : "") + preview.text)
        }
        if isFork { parts.append(forkText) }
        parts.append("Agent \(agent?.name ?? "Hermes")")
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
