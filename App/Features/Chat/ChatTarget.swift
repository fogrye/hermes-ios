import HermesCore

/// What a chat screen opens. Shared by the chat list, the bots tab and the chat feature.
enum ChatTarget: Hashable, Identifiable {
    /// An existing stored session from the chat list.
    case session(SessionSummary)
    /// A fresh conversation; the session is created on the first send.
    case newChat(profile: String?)
    /// The bot's "Bot Chat" (resumed when it exists, created on first send otherwise).
    case bot(BotProfile)

    var id: String {
        switch self {
        case let .session(summary): "session:\(summary.id)"
        case let .newChat(profile): "new:\(profile ?? "")"
        case let .bot(bot): "bot:\(bot.name)"
        }
    }

    /// Profile scope for every request about this chat (`nil` = server default).
    var profile: String? {
        switch self {
        case let .session(summary): summary.profile
        case let .newChat(profile): profile
        case let .bot(bot): bot.name
        }
    }
}
