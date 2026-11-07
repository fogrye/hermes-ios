import HermesCore
import Testing
@testable import Hermes

/// Which agent owns a chat that a Live Activity or a `hermes://chat` link names, and how it is titled. A bot's Bot Chat is
/// hidden from the chat list, so the list alone knows nothing about it.
@MainActor
struct ChatIdentityLookupTests {
    private let shopper = BotProfile(
        name: "shopper", displayName: "Shopper",
        lastSession: BotSessionRef(id: "worker"),
        canonicalSession: BotSessionRef(id: "bot-chat", resolvedID: "bot-chat-2", title: "Bot Chat")
    )
    private let primary = BotProfile(name: "default", isDefault: true)

    private var bots: [BotProfile] { [primary, shopper] }

    private func owner(_ id: String, rows: [SessionSummary] = [], learned: String?? = nil) -> LiveActivityIdentityResolver.Owner? {
        LiveActivityIdentityResolver.owner(of: id, rows: rows, bots: bots, learned: learned)
    }

    @Test("a bot's Bot Chat is the bot's, under either of its ids, though the chat list does not hold it")
    func botChatBelongsToItsBot() {
        for id in ["bot-chat", "bot-chat-2"] {
            let found = owner(id)
            #expect(found?.profile == "shopper")
            #expect(found?.isBotChat == true)
            #expect(found?.bot?.name == "shopper")
        }
    }

    @Test("a chat of the chat list keeps its row's profile; a default chat is the default agent")
    func listedChats() {
        let rows = [SessionSummary(id: "a", title: "Trip", profile: "shopper"), SessionSummary(id: "b", title: "Mine")]
        #expect(owner("a", rows: rows)?.profile == "shopper")
        #expect(owner("a", rows: rows)?.bot?.name == "shopper")
        #expect(owner("b", rows: rows)?.profile == nil)
        #expect(owner("b", rows: rows)?.bot?.isDefault == true)
    }

    @Test("a Bot Chat created a moment ago is the bot's before the Bots list knows it")
    func freshBotChat() {
        let found = LiveActivityIdentityResolver.owner(of: "new", rows: [], bots: bots, learned: .some("shopper"), learnedBotChat: true)
        #expect(found?.isBotChat == true)
        #expect(found?.bot?.name == "shopper")
        let target = ChatLinkTarget.target(
            storedID: "new", profile: nil, rows: [], bots: bots, learned: .some("shopper"), learnedBotChat: true
        )
        #expect(target.profile == "shopper", "opens under the bot's profile and loads that very session")
        #expect(target.storedID == "new")
    }

    @Test("a hidden row of the server's list marks a Bot Chat the Bots list does not report yet")
    func hiddenRowIsABotChat() {
        let hidden = [SessionSummary(id: "h", title: "Bot Chat", hidden: true, profile: "shopper")]
        let found = LiveActivityIdentityResolver.owner(of: "h", rows: [], bots: bots, learned: nil, hidden: hidden)
        #expect(found?.isBotChat == true)
        #expect(found?.profile == "shopper")
        let target = ChatLinkTarget.target(storedID: "h", profile: nil, rows: [], bots: bots, hidden: hidden)
        #expect(target.profile == "shopper")
        #expect(target.storedID == "h")
    }

    @Test("a bot's worker session and a profile learned from an open chat name their agent; the unknown has no owner")
    func otherSources() {
        #expect(owner("worker")?.profile == "shopper")
        #expect(owner("x", learned: .some("shopper"))?.bot?.name == "shopper")
        #expect(owner("x", learned: .some(nil))?.profile == nil)
        #expect(owner("x") == nil)
    }

    @Test("titles: the server's newest title, else the list's, a Bot Chat is its bot's name, never New chat once titled")
    func titles() {
        typealias Resolver = LiveActivityIdentityResolver
        #expect(Resolver.chatTitle(isBotChat: false, agentName: "Shopper", announced: "Trip plan", listed: "Untitled") == "Trip plan")
        #expect(Resolver.chatTitle(isBotChat: false, agentName: "Shopper", announced: nil, listed: "Groceries") == "Groceries")
        #expect(Resolver.chatTitle(isBotChat: false, agentName: "Shopper", announced: "", listed: nil) == "New chat")
        #expect(Resolver.chatTitle(isBotChat: true, agentName: "Shopper", announced: "Bot Chat", listed: nil) == "Shopper")
    }

    // MARK: Links

    @Test("a link to a bot's Bot Chat opens it as that bot's chat, with or without the profile in the link")
    func linkToBotChat() {
        for profile in [nil, "shopper"] {
            let target = ChatLinkTarget.target(storedID: "bot-chat", profile: profile, rows: [], bots: bots)
            #expect(target == .bot(shopper))
            #expect(target.profile == "shopper")
        }
    }

    @Test("a link to a chat of a non-default agent opens under that agent, from the row, the link or what was learned")
    func linkToProfileChat() {
        let row = SessionSummary(id: "a", title: "Trip", profile: "shopper")
        #expect(ChatLinkTarget.target(storedID: "a", profile: nil, rows: [row], bots: bots) == .session(row))
        #expect(ChatLinkTarget.target(storedID: "unlisted", profile: "shopper", rows: [], bots: bots).profile == "shopper")
        let learned = ChatLinkTarget.target(storedID: "unlisted", profile: nil, rows: [], bots: bots, learned: .some("shopper"))
        #expect(learned.profile == "shopper")
    }

    @Test("a link to a default chat opens under the default agent")
    func linkToDefaultChat() {
        let row = SessionSummary(id: "b", title: "Mine")
        #expect(ChatLinkTarget.target(storedID: "b", profile: nil, rows: [row], bots: bots) == .session(row))
        #expect(ChatLinkTarget.target(storedID: "elsewhere", profile: "", rows: [], bots: bots).profile == nil)
    }
}
