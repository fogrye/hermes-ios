import HermesShare
import SwiftUI

/// Pick the agent for a new chat, or one of the recent chats; the field filters both.
struct DestinationPicker: View {
    let model: ShareModel
    let done: () -> Void
    @State private var query = ""

    private var agents: [ShareContext.Agent] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty ? model.context.agents : model.context.agents.filter { $0.title.localizedStandardContains(needle) }
    }

    private var chats: [ShareContext.Chat] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return model.context.chats }
        return model.context.chats.filter {
            $0.title.localizedStandardContains(needle) || ($0.agentTitle?.localizedStandardContains(needle) ?? false)
        }
    }

    var body: some View {
        List {
            if !agents.isEmpty {
                Section("New chat with") {
                    ForEach(agents) { agent in row(.newChat(agent)) }
                }
            }
            if !chats.isEmpty {
                Section("Recent chats") {
                    ForEach(chats) { chat in row(.chat(chat)) }
                }
            }
        }
        .overlay {
            if agents.isEmpty, chats.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .navigationTitle("Send to")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search chats and agents")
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
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Avatar, title and agent of a destination.
struct DestinationLabel: View {
    let choice: DestinationChoice
    let container: ShareContainer?
    var showsNewChatTitle = true

    var body: some View {
        HStack(spacing: 12) {
            AgentAvatar(file: choice.avatarFile, name: choice.initialSource, container: container)
            VStack(alignment: .leading, spacing: 2) {
                Text(showsNewChatTitle ? choice.title : rowTitle)
                    .lineLimit(1)
                if let subtitle = rowSubtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var rowTitle: String {
        if case let .newChat(agent) = choice { return agent.title }
        return choice.title
    }

    private var rowSubtitle: String? {
        switch choice {
        case .newChat: showsNewChatTitle ? nil : "New chat"
        case let .chat(chat): chat.agentTitle
        }
    }
}

/// The agent's round picture from the App Group (the app renders them), or its initial.
struct AgentAvatar: View {
    let file: String?
    let name: String
    let container: ShareContainer?

    var body: some View {
        Group {
            if let image = AvatarCache.image(file: file, container: container) {
                // The app drew it in the agent's own shape; nothing clips it again.
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Text(String(name.first(where: \.isLetter) ?? "H").uppercased())
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.accentColor.gradient, in: .circle)
            }
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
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
