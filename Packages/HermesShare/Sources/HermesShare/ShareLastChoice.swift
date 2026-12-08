import Foundation

/// Where the sheet starts: the destination the last share from it went to, when that is still on offer, else a new chat
/// with the default agent. Kept in the App Group's defaults as one string.
public enum ShareLastChoice: Equatable, Sendable {
    /// A new chat with the agent (`nil`: the default agent).
    case newChat(profile: String?)
    /// The agent's Bot Chat.
    case botChat(profile: String?)
    /// A group chat, by room id.
    case room(String)

    public static let defaultsKey = "share.lastChoice"

    /// `new:<profile>`, `bot:<profile>` or `room:<id>`; the default agent's profile is empty.
    public var rawValue: String {
        switch self {
        case let .newChat(profile): "new:" + (profile ?? "")
        case let .botChat(profile): "bot:" + (profile ?? "")
        case let .room(id): "room:" + id
        }
    }

    public init?(rawValue: String) {
        guard let colon = rawValue.firstIndex(of: ":") else { return nil }
        let value = String(rawValue[rawValue.index(after: colon)...])
        switch rawValue[..<colon] {
        case "new": self = .newChat(profile: value.isEmpty ? nil : value)
        case "bot": self = .botChat(profile: value.isEmpty ? nil : value)
        case "room" where !value.isEmpty: self = .room(value)
        default: return nil
        }
    }

    /// The choice the sheet opens on for `context`: the remembered one while its agent or group chat is still there; an
    /// agent that is gone keeps the kind of chat (new or Bot Chat) with the default agent, a group chat that is gone is a
    /// new chat with the default agent.
    public static func initial(in context: ShareContext, remembered: String?) -> Self {
        let fallback = context.defaultAgent.profile
        guard let remembered, let last = Self(rawValue: remembered) else { return .newChat(profile: fallback) }
        switch last {
        case let .newChat(profile):
            return .newChat(profile: context.agents.contains { $0.profile == profile } ? profile : fallback)
        case let .botChat(profile):
            return .botChat(profile: context.agents.contains { $0.profile == profile } ? profile : fallback)
        case let .room(id):
            return context.groupChats.contains { $0.roomID == id } ? last : .newChat(profile: fallback)
        }
    }
}

extension ShareContext {
    /// The default agent: the unscoped profile, else the first agent, else a stand-in named Hermes (a snapshot that lists
    /// no agents still offers somewhere to send to).
    public var defaultAgent: Agent {
        agents.first { $0.profile == nil } ?? agents.first ?? Agent(profile: nil, title: "Hermes")
    }

    /// Every agent whose Bot Chat takes a share: the listed Bot Chats (most recently active first), then any agent the
    /// list leaves out. Every agent has a Bot Chat (the first message creates it), so a snapshot written without the list,
    /// or by an older app, still offers all of them.
    public var botChatAgents: [Agent] {
        let listed = Set(botChats.map(\.id))
        return botChats + agents.filter { !listed.contains($0.id) }
    }
}
