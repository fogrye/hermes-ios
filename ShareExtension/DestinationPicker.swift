import HermesShare
import SwiftUI

/// Pick the agent for a new chat, an agent's Bot Chat, a group chat or one of the recent chats; the field filters all of
/// them.
struct DestinationPicker: View {
    let model: ShareModel
    let done: () -> Void
    @State private var query = ""

    private var needle: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var agents: [ShareContext.Agent] {
        needle.isEmpty ? model.context.agents : model.context.agents.filter { $0.title.localizedStandardContains(needle) }
    }

    private var botChats: [ShareContext.Agent] {
        needle.isEmpty ? model.context.botChatAgents : model.context.botChatAgents.filter { $0.title.localizedStandardContains(needle) }
    }

    private var groupChats: [ShareContext.GroupChat] {
        guard !needle.isEmpty else { return model.context.groupChats }
        return model.context.groupChats.filter { room in
            room.name.localizedStandardContains(needle) || room.members.contains { $0.title.localizedStandardContains(needle) }
        }
    }

    private var chats: [ShareContext.Chat] {
        guard !needle.isEmpty else { return model.context.chats }
        return model.context.chats.filter {
            $0.title.localizedStandardContains(needle) || ($0.agentTitle?.localizedStandardContains(needle) ?? false)
        }
    }

    var body: some View {
        List {
            if !agents.isEmpty {
                Section {
                    ForEach(agents) { agent in row(.newChat(agent)) }
                } header: { SectionTitle("New chat with") }
                .listRowBackground(SharePalette.surface)
            }
            if !botChats.isEmpty {
                Section {
                    ForEach(botChats) { agent in row(.botChat(agent)) }
                } header: { SectionTitle("Bot Chats") }
                .listRowBackground(SharePalette.surface)
            }
            if !groupChats.isEmpty {
                Section {
                    ForEach(groupChats) { room in row(.room(room)) }
                } header: { SectionTitle("Group Chats") }
                .listRowBackground(SharePalette.surface)
            }
            if !chats.isEmpty {
                Section {
                    ForEach(chats) { chat in row(.chat(chat)) }
                } header: { SectionTitle("Recent chats") }
                .listRowBackground(SharePalette.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(SharePalette.ground)
        .overlay {
            if agents.isEmpty, botChats.isEmpty, groupChats.isEmpty, chats.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .navigationTitle("Send to")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search chats, bots and groups")
    }

    private func row(_ choice: DestinationChoice) -> some View {
        Button {
            model.choose(choice)
            done()
        } label: {
            HStack {
                DestinationLabel(choice: choice, container: model.container, showsNewChatTitle: false)
                Spacer(minLength: 8)
                if model.destination == choice {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(SharePalette.ink)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(choice.rowIdentifier)
    }
}

/// Avatar, title and agent of a destination.
struct DestinationLabel: View {
    let choice: DestinationChoice
    let container: ShareContainer?
    var showsNewChatTitle = true
    /// Title + subtitle is the tallest content; single-line "New chat with …" rows keep the same height.
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 48

    var body: some View {
        HStack(spacing: 12) {
            if case let .room(room) = choice {
                GroupAvatar(members: room.members, container: container)
            } else {
                AgentAvatar(file: choice.avatarFile, name: choice.initialSource, container: container)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(showsNewChatTitle ? choice.title : rowTitle)
                    .lineLimit(1)
                if let subtitle = rowSubtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(SharePalette.ink2).lineLimit(1)
                }
            }
        }
        .frame(minHeight: rowHeight, alignment: .leading)
    }

    private var rowTitle: String {
        if case let .newChat(agent) = choice { return agent.title }
        return choice.title
    }

    private var rowSubtitle: String? {
        switch choice {
        case .newChat: showsNewChatTitle ? nil : "New chat"
        default: choice.subtitle
        }
    }
}

/// An agent's round picture from the App Group (the app renders them), or its initial.
struct AgentAvatar: View {
    let file: String?
    let name: String
    let container: ShareContainer?
    var size: CGFloat = 34

    var body: some View {
        Group {
            if let image = AvatarCache.image(file: file, container: container) {
                // The app drew it in the agent's own shape; nothing clips it again.
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Text(String(name.first(where: \.isLetter) ?? "H").uppercased())
                    .font(.system(size: size * 0.47, weight: .semibold, design: .rounded))
                    .foregroundStyle(SharePalette.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SharePalette.fill, in: .circle)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A group chat's picture: the faces of up to three of its bots, overlapping, in the same square every other destination
/// has (34 points in a list row, 44 in the sheet's row of agents), so the rows keep one column. Which face goes where is
/// fixed by the member count in the snapshot.
struct GroupAvatar: View {
    let members: [ShareContext.GroupChat.Member]
    let container: ShareContainer?
    var side: CGFloat = 34

    var body: some View {
        let faces = Array(members.prefix(3))
        let layout = Self.layout(count: faces.count, side: side)
        ZStack(alignment: .topLeading) {
            ForEach(Array(faces.enumerated()), id: \.offset) { index, member in
                AgentAvatar(file: member.avatarFile, name: member.title, container: container, size: layout.size)
                    .overlay { if index > 0 { Circle().stroke(SharePalette.surface, lineWidth: 1.5) } }
                    .offset(layout.offsets[index])
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// Face size and the top-left corner of each face inside the square (laid out for 34 points, scaled to `side`).
    static func layout(count: Int, side: CGFloat) -> (size: CGFloat, offsets: [CGSize]) {
        let scale = side / 34
        func at(_ x: CGFloat, _ y: CGFloat) -> CGSize { CGSize(width: x * scale, height: y * scale) }
        switch count {
        case 0, 1:
            return (side, [.zero])
        case 2:
            return (22 * scale, [.zero, at(12, 12)])
        default:
            return (20 * scale, [at(7, 0), at(0, 14), at(14, 14)])
        }
    }
}

/// The avatars are a few KB each; a list scrolling reads each file once.
@MainActor
enum AvatarCache {
    private static var images: [String: UIImage] = [:]

    static func image(file: String?, container: ShareContainer?) -> UIImage? {
        guard let file, let container else { return nil }
        if let cached = images[file] { return cached }
        guard let image = UIImage(contentsOfFile: container.avatars.appendingPathComponent(file).path) else { return nil }
        images[file] = image
        return image
    }
}
