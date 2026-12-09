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
    /// The agent was never seen: a neutral shape of the class its name gives it, with no initials, stands in.
    var placeholder = false
    /// Hermes itself, uncustomised: drawn as the Hermes mark.
    var isHermes = false
}

extension AgentBadge {
    /// Hermes' own avatar as the Bots list draws it unless the user customised it (violet squircle); what a row shows
    /// when the default agent was never seen, so the avatar does not change look when the list arrives.
    @MainActor static var hermes: AgentBadge {
        let look = AvatarLook(BotProfile(name: "default", isDefault: true))
        return AgentBadge(
            name: "Hermes", image: nil, color: look.color, shape: look.shape, emoji: look.emoji, seed: look.seed, isHermes: look.isHermes
        )
    }

    /// An agent that was never seen: no color, no initials, the shape Desktop would draw for its name.
    @MainActor static func unknown(_ name: String) -> AgentBadge {
        AgentBadge(name: name, image: nil, color: nil, shape: AvatarShape.defaultShape(for: name), seed: name, placeholder: true)
    }

    @MainActor init(_ snapshot: AgentLookSnapshot, image: UIImage?) {
        let look = AvatarLook(snapshot)
        self.init(
            name: snapshot.title, image: image, color: look.color, shape: look.shape, emoji: look.emoji, seed: look.seed,
            hasPhoto: look.hasPhoto, isHermes: look.isHermes
        )
    }
}

extension BotsViewModel {
    /// The avatar of the agent that owns a chat or job, the default agent (Hermes) included. It comes from the Bots list, or
    /// from what the last launch saw until that list has loaded, so it is the final one on the first frame.
    func avatarBadge(forProfile profile: String?) -> AgentBadge {
        let scope = ProfileScope.normalized(profile)
        guard let snapshot = lookSnapshot(forProfile: scope) else { return scope.map(AgentBadge.unknown) ?? .hermes }
        return AgentBadge(snapshot, image: avatarImage(named: snapshot.name))
    }
}

/// The line counts that decide a chat row's height. Worked out once from what is known when the row is drawn and then
/// kept while it is on screen (`RowShapes`): a preview that arrives later changes the text, not the number of lines.
struct SessionRowShape: Equatable {
    /// Lines of the title (more than one only at accessibility text sizes).
    var title = 1
    /// Lines under the title; 0 for a row with nothing to say there (its marks then sit on the title's line).
    var subtitle = 0
    /// 1 for a row that names the project and branch it runs in (a line of its own under the preview), else 0.
    var meta = 0
}

/// One row of the chat list, laid out like Messages: the agent's avatar with the chat's status on it, the title with the
/// age on its baseline, and under it up to two lines of what was last said, with the unread / pin marks on the trailing
/// edge. A row has only the lines it has something for: no preview, no second line.
struct SessionRow: View, Equatable {
    var session: SessionSummary
    /// Read so that a rotation draws the row again and it decides its lines at the new width.
    @Environment(\.listWidth) private var listWidth
    var now: Date
    /// The agent that owns the chat; `nil` draws Hermes.
    var agent: AgentBadge?
    /// The chat waits for the user's answer to an approval or clarify request.
    var awaitingInput = false
    /// A turn of the chat runs now: the gateway's live status (`AwaitingInput.isWorking`), or the list's `is_active`
    /// while the gateway cannot say (the server keeps `is_active` set for minutes after a turn ended).
    var isWorking = false
    /// The title of the chat this one was branched from, when it is known (`nil` for a fork whose parent is not loaded).
    var forkParentTitle: String?
    /// The last message of the chat, when its transcript has been fetched (`ChatPreviewStore`).
    var last: ChatPreview?
    /// The project and branch the chat runs in, drawn as a small line under the preview; `nil` for a chat with none (Home, a
    /// folder no project owns) and in the project-grouped list, whose headers say it.
    var workspace: ChatWorkspaceInfo?
    /// What the running turns do. Read in the body only for a row the server calls active, so only those rows follow its
    /// changes; not part of equality (a reference).
    var tools: RunningTools?
    /// Keeps the row's line counts while it is on screen, so a preview that arrives late changes text, not height. Without
    /// one (previews) the row is laid out for what it holds. Not part of equality (a reference).
    var shapes: RowShapes<SessionKey, SessionRowShape>?
    /// The text of an active search: its matches in the title and the preview are marked.
    var query: String?
    /// The agent's name, shown with the project line while a search matched it (its avatar does not say the name).
    var agentNote: String?
    /// The avatar's diameter at the default text size: 46 in the lists, 28 under a project header (the board's grouped rows).
    var avatarBase: CGFloat = RowAvatar.defaultSize
    var formatter = RelativeTimeFormatter()

    /// Equal when what is drawn is equal: the session, its agent badge, its last message and its age text (`now` itself
    /// changes every tick).
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.agent == rhs.agent && lhs.age == rhs.age && lhs.query == rhs.query
            && lhs.agentNote == rhs.agentNote && lhs.avatarBase == rhs.avatarBase && lhs.awaitingInput == rhs.awaitingInput
            && lhs.isWorking == rhs.isWorking
            && lhs.forkParentTitle == rhs.forkParentTitle && lhs.last == rhs.last && lhs.workspace == rhs.workspace
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var markSize = 10
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    /// One preview line: the trailing marks are centered on the first one.
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    /// One title line: the trailing marks are centered on the first one.
    @ScaledMetric(relativeTo: .callout) private var titleLineHeight: CGFloat = 20

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    private var status: RowStatus? {
        if awaitingInput { return .needsInput }
        if isWorking { return .working }
        return nil
    }

    /// The step of the running turn, when this socket sees it (an inactive row never asks).
    private var live: RunningTools.Status? {
        guard isWorking, !awaitingInput else { return nil }
        return tools?.status(forStored: session.id)
    }

    var body: some View {
        let preview = RowPreview.resolve(title: session.title, serverPreview: session.preview, last: last)
        let live = live
        let shape = shape(preview, live: live)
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
                        title.lineLimit(shape.title, reservesSpace: true)
                        if shape.subtitle > 0 { subtitle(preview, live: live, lines: shape.subtitle) }
                        if shape.meta > 0 { metaLine }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    avatar
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        // Time and marks sit on the title's first line, top-aligned, whatever the lines below.
                        HStack(alignment: .top, spacing: Theme.Spacing.s) {
                            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                                title.lineLimit(shape.title, reservesSpace: true)
                                Spacer(minLength: 0)
                                ageLine
                            }
                            if hasMarks { marks.frame(height: titleLineHeight) }
                        }
                        if shape.subtitle > 0 {
                            subtitle(preview, live: live, lines: shape.subtitle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if shape.meta > 0 { metaLine }
                    }
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(preview, live: live))
        .onAppear { shapes?.appeared(session.key, size: dynamicTypeSize) }
        .onDisappear { shapes?.disappeared(session.key, size: dynamicTypeSize) }
    }

    // MARK: Shape

    /// The row's line counts: the ones it is pinned to while on screen, else those of what it holds now.
    private func shape(_ preview: RowPreview?, live: RunningTools.Status?) -> SessionRowShape {
        _ = listWidth
        guard let shapes else { return idealShape(preview, live: live) }
        // Until the chat's last message is known (its transcript is still being fetched) the row is laid out from the
        // server's short preview; that shape is not kept, or a row drawn too early would stay too short.
        let settled = last != nil || session.messageCount == 0
        return shapes.shape(for: session.key, size: dynamicTypeSize, settled: settled) { idealShape(preview, live: live) }
    }

    /// The lines the row needs for what is known now. A step (waiting for an answer, a running tool) shares the line of
    /// the preview; it only gives a row without any other second line one.
    private func idealShape(_ preview: RowPreview?, live: RunningTools.Status?) -> SessionRowShape {
        // A row never has more than 3 text lines: the title takes up to 2 and the preview what is left.
        let title = isLargeText
            ? RowText.lines(session.displayTitle, font: RowText.body(weight: .semibold), width: RowText.rowWidth, limit: 3)
            : RowText.lines(
                ChatPreview.friendly(session.displayTitle), font: .systemFont(ofSize: 16, weight: session.unread ? .bold : .semibold),
                width: titleWidth, limit: 2
            )
        let limit = isLargeText ? 3 : 3 - max(title, 1)
        var subtitle = 0
        if preview != nil || isFork {
            let text = (preview?.fromUser == true ? "You: " : "") + (isFork ? "• " : "") + (preview?.text ?? forkText)
            subtitle = RowText.lines(text, font: RowText.subheadline(), width: subtitleWidth, limit: limit)
        }
        if awaitingInput || live != nil { subtitle = max(subtitle, 1) }
        return SessionRowShape(title: max(title, 1), subtitle: subtitle, meta: workspace == nil && agentNote == nil ? 0 : 1)
    }

    /// The width the preview has: the row beside the avatar (the marks sit on the title's line).
    private var subtitleWidth: CGFloat {
        if isLargeText { return RowText.rowWidth }
        return RowText.rowWidth - RowAvatar.size(base: avatarBase, scale: avatarScale) - Theme.Spacing.m
    }

    /// The width the title has: the row beside the avatar, less the age and the marks on its line.
    private var titleWidth: CGFloat {
        var width = subtitleWidth
        if let age {
            let meta = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
            width -= Theme.Spacing.s + ceil((age as NSString).size(withAttributes: [.font: meta]).width)
        }
        if hasMarks {
            width -= Theme.Spacing.s + (session.pinned ? 12 : 0) + (session.unread ? markSize : 0)
                + (session.pinned && session.unread ? Theme.Spacing.xs : 0)
        }
        return width
    }

    private var avatar: some View {
        RowAvatar(badge: agent, status: status, baseSize: avatarBase, identifier: session.profile == nil ? "" : "chat.row.agent")
    }

    private var title: some View {
        Text(Self.highlighted(ChatPreview.friendly(session.displayTitle), query: query))
            .font(.callout.weight(session.unread ? .bold : .semibold))
            .tracking(-0.2)
            .foregroundStyle(session.title == nil ? Theme.ink2 : Theme.ink)
            .fadeTruncation()
    }

    @ViewBuilder private var ageLine: some View {
        if let age {
            Text(age)
                .font(Font.meta(.caption))
                .foregroundStyle(session.unread ? Theme.ink : Theme.ink3)
                .lineLimit(1)
        }
    }

    // MARK: Second line

    private var isFork: Bool { session.forkParentID != nil }

    /// What the chat last said (a fork: starting with its marker, or the marker alone), "Waiting for your answer" while
    /// it needs an answer, the running step while a turn runs. All of them have the row's `lines` of height: the step is
    /// drawn over the preview, which keeps its space, so a row does not change height every time a tool starts or ends.
    @ViewBuilder private func subtitle(_ preview: RowPreview?, live: RunningTools.Status?, lines: Int) -> some View {
        if awaitingInput {
            Text("Waiting for your answer")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.ink)
                .fadeTruncation()
                .lineLimit(lines, reservesSpace: true)
        } else {
            ZStack(alignment: .topLeading) {
                previewText(preview)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .fadeTruncation()
                    .lineLimit(lines, reservesSpace: true)
                    .opacity(live == nil ? 1 : 0)
                if let live {
                    Text(live.line)
                        .font(.subheadline)
                        .foregroundStyle(Theme.working)
                        .fadeTruncation()
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: live)
        }
    }

    private func previewText(_ preview: RowPreview?) -> Text {
        let mark = Text(Image(systemName: "arrow.triangle.branch")).font(.caption.weight(.semibold))
        let who = Text(verbatim: "You: ").foregroundStyle(Theme.ink)
        let body = Text(Self.highlighted(preview?.text ?? (isFork ? forkText : ""), query: query))
        switch (isFork, preview?.fromUser == true) {
        case (true, true): return Text("\(mark) \(who)\(body)")
        case (true, false): return Text("\(mark) \(body)")
        case (false, true): return Text("\(who)\(body)")
        case (false, false): return body
        }
    }

    /// `text` with the matches of `query` marked: a soft amber tint behind them, in dark ink (light) or pale amber (dark).
    static func highlighted(_ text: String, query: String?) -> AttributedString {
        var result = AttributedString(text)
        guard let query else { return result }
        for range in ChatListViewModel.highlightRanges(in: text, query: query) {
            guard let marked = Range(range, in: result) else { continue }
            result[marked].backgroundColor = Self.markFill
            result[marked].foregroundColor = Self.markText
        }
        return result
    }

    private static var markFill: Color {
        Theme.dynamic(
            light: UIColor(red: 1, green: 0.945, blue: 0.78, alpha: 1), dark: UIColor(red: 1, green: 0.75, blue: 0.12, alpha: 0.25)
        )
    }

    private static var markText: Color {
        Theme.dynamic(
            light: UIColor(red: 0.361, green: 0.235, blue: 0, alpha: 1), dark: UIColor(red: 1, green: 0.878, blue: 0.604, alpha: 1)
        )
    }

    private var forkText: String {
        forkParentTitle.map { "Forked from \($0)" } ?? "Forked chat"
    }

    /// The line under the preview that says where the chat lives: the agent (only while a search matched its name), then the
    /// project and branch. The row reserves it from its first frame (`SessionRowShape.meta`).
    @ViewBuilder private var metaLine: some View {
        if workspace != nil || agentNote != nil {
            HStack(spacing: Theme.Spacing.xs) {
                if let agentNote {
                    Image(systemName: "person.crop.circle").foregroundStyle(Theme.ink2)
                    Text(Self.highlighted(agentNote, query: query))
                        .foregroundStyle(Theme.ink2)
                        .fadeTruncation()
                        .lineLimit(1)
                        .layoutPriority(1)
                        .accessibilityIdentifier("chat.row.agent.note")
                }
                if let workspace { workspaceLine(workspace) }
            }
            .font(.caption)
        }
    }

    /// "Beacon · feature/retry": the project's glyph in its colour, then its name and the branch, in the smallest text the row
    /// has.
    private func workspaceLine(_ info: ChatWorkspaceInfo) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: ProjectAppearance.symbol(glyph: info.icon, isAuto: info.isAuto, isNoProject: false, isGit: info.isGit))
                .foregroundStyle(ProjectAppearance.color(info.color))
            Text(Self.highlighted(Self.workspaceText(info), query: query))
                .foregroundStyle(Theme.ink2)
                .fadeTruncation()
                .lineLimit(1)
        }
        .accessibilityIdentifier("chat.row.workspace")
    }

    /// "Beacon" or "Beacon · feature/retry".
    nonisolated static func workspaceText(_ info: ChatWorkspaceInfo) -> String {
        info.branch.map { "\(info.name) · \($0)" } ?? info.name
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
                        .foregroundStyle(Theme.ink2)
                        .rotationEffect(.degrees(35))
                }
                if session.unread {
                    Circle().fill(Theme.unread).frame(width: markSize, height: markSize)
                }
            }
        }
    }

    nonisolated private var age: String? { Self.age(of: session, now: now, formatter: formatter) }

    /// The age text a row shows for `session` at `now` (what equality compares instead of `now`).
    nonisolated static func age(
        of session: SessionSummary, now: Date, formatter: RelativeTimeFormatter = RelativeTimeFormatter()
    ) -> String? {
        DateGrouping.activityDate(session).map { formatter.string(for: $0, now: now) }
    }

    private func accessibilityText(_ preview: RowPreview?, live: RunningTools.Status?) -> String {
        var parts = [session.displayTitle]
        if awaitingInput { parts.append("Needs your input") }
        if isWorking { parts.append("Running") }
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
        if let workspace { parts.append("In \(Self.workspaceText(workspace))") }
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
            now: .now, isWorking: true
        )
        SessionRow(
            session: SessionSummary(id: "2", title: nil, preview: "", profile: "research", isDefaultProfile: false,
                                    lastActive: Date().addingTimeInterval(-90_000)),
            now: .now,
            agent: AgentBadge(name: "Research", image: nil, color: .teal)
        )
    }
}
