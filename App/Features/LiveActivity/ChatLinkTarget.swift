import HermesCore

/// Which chat a `hermes://chat?session=…&profile=…` link (a Live Activity tap) opens.
enum ChatLinkTarget {
    /// The chat the link names, attributed to the right agent: a bot's Bot Chat (hidden from the chat list) opens as that
    /// bot's chat, a listed chat as its row, any other as a session under the agent the lists (or the link) say owns it.
    /// A link without an agent opens under the agent that owns the session when the lists know it, else the default one.
    static func target(
        storedID: String,
        profile: String?,
        rows: [SessionSummary],
        bots: [BotProfile],
        learned: String?? = nil,
        learnedBotChat: Bool = false,
        hidden: [SessionSummary] = []
    ) -> ChatTarget {
        let claimed = ProfileScope.normalized(profile)
        let hint: String?? = learned ?? claimed.map { Optional($0) }
        let owner = LiveActivityIdentityResolver.owner(
            of: storedID, rows: rows, bots: bots, learned: hint, learnedBotChat: learnedBotChat, hidden: hidden
        )
        // `.bot` resumes the bot's canonical session: only right when the list knows that very session.
        if owner?.isBotChat == true, let bot = owner?.bot, bot.canonicalSession.map({ [$0.id, $0.resolvedID].contains(storedID) }) == true {
            return .bot(bot)
        }
        if let row = rows.first(where: { $0.id == storedID && ProfileScope.normalized($0.profile) == owner?.profile }) {
            return .session(row)
        }
        return .session(SessionSummary(id: storedID, profile: owner?.profile ?? claimed))
    }
}

extension AppSession {
    /// The target of a chat link. When nothing knows the session's agent yet (a cold start before the lists arrived) and
    /// the link names none, the lists are loaded first so the chat opens under the right profile and loads.
    func chatTarget(storedID: String, profile: String?) async -> ChatTarget {
        if ProfileScope.normalized(profile) == nil { await identities.prepare(storedID: storedID) }
        return ChatLinkTarget.target(
            storedID: storedID, profile: profile, rows: chatList.sessions, bots: bots.bots,
            learned: awaitingInput.knownProfile(forStored: storedID), learnedBotChat: awaitingInput.isKnownBotChat(storedID),
            hidden: chatList.hiddenRows
        )
    }
}
