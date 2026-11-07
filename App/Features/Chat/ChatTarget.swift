import HermesCore

/// What a chat screen opens. Shared by the chat list, the bots tab and the chat feature.
enum ChatTarget: Hashable, Identifiable {
    /// An existing stored session from the chat list.
    case session(SessionSummary)
    /// A fresh conversation; the session is created on the first send. `instance` tells apart the chat `/new` opens
    /// from the one it replaces (an equal target would leave the navigation stack unchanged). `workspace` is the project
    /// folder it runs in (`nil`: the host decides).
    case newChat(profile: String?, instance: Int = 0, workspace: ChatWorkspace? = nil)
    /// The bot's "Bot Chat" (resumed when it exists, created on first send otherwise).
    case bot(BotProfile)

    var id: String {
        switch self {
        case let .session(summary): "session:\(summary.id)"
        case let .newChat(profile, instance, workspace):
            "new:\(profile ?? "")" + (instance == 0 ? "" : "#\(instance)") + (workspace.map { "@\($0.cwd)" } ?? "")
        case let .bot(bot): "bot:\(bot.name)"
        }
    }

    /// The `instance` of a new chat; nil for the other targets.
    var newChatInstance: Int? {
        if case let .newChat(_, instance, _) = self { instance } else { nil }
    }

    /// The project folder a new chat starts in.
    var newChatWorkspace: ChatWorkspace? {
        if case let .newChat(_, _, workspace) = self { workspace } else { nil }
    }

    /// Profile scope for every request about this chat (`nil` = the default agent, the server's unscoped profile).
    var profile: String? {
        switch self {
        case let .session(summary): ProfileScope.normalized(summary.profile)
        case let .newChat(profile, _, _): ProfileScope.normalized(profile)
        case let .bot(bot): ProfileScope.normalized(bot.name)
        }
    }
}
