import Foundation
import Testing
@testable import HermesShare

@Suite("Share sheet: where it starts")
struct ShareLastChoiceTests {
    private func context(
        agents: [String?] = [nil, "ops"], botChats: [String?]? = nil, rooms: [String] = ["r1"]
    ) -> ShareContext {
        func agent(_ profile: String?) -> ShareContext.Agent { .init(profile: profile, title: profile ?? "Hermes") }
        return ShareContext(
            signedIn: true, agents: agents.map(agent), botChats: (botChats ?? agents).map(agent),
            groupChats: rooms.map { .init(roomID: $0, name: $0, members: []) }
        )
    }

    @Test func everyChoiceSurvivesTheDefaultsString() {
        let choices: [ShareLastChoice] = [
            .newChat(profile: nil), .newChat(profile: "ops"), .botChat(profile: nil), .botChat(profile: "ops"), .room("r:1"),
        ]
        for choice in choices {
            #expect(ShareLastChoice(rawValue: choice.rawValue) == choice)
        }
        #expect(ShareLastChoice(rawValue: "room:") == nil)
        #expect(ShareLastChoice(rawValue: "ops") == nil)
        #expect(ShareLastChoice(rawValue: "") == nil)
    }

    @Test func aFirstShareStartsAsANewChatWithTheDefaultAgent() {
        #expect(ShareLastChoice.initial(in: context(), remembered: nil) == .newChat(profile: nil))
        #expect(ShareLastChoice.initial(in: context(), remembered: "garbage") == .newChat(profile: nil))
    }

    @Test func aBotChatUsedLastIsPreselected() {
        let remembered = ShareLastChoice.botChat(profile: "ops").rawValue
        #expect(ShareLastChoice.initial(in: context(), remembered: remembered) == .botChat(profile: "ops"))
        let defaultBotChat = ShareLastChoice.botChat(profile: nil).rawValue
        #expect(ShareLastChoice.initial(in: context(), remembered: defaultBotChat) == .botChat(profile: nil))
    }

    @Test func aGroupChatUsedLastIsPreselectedWhileItExists() {
        #expect(ShareLastChoice.initial(in: context(), remembered: "room:r1") == .room("r1"))
        #expect(ShareLastChoice.initial(in: context(rooms: []), remembered: "room:r1") == .newChat(profile: nil))
    }

    @Test func anAgentThatIsGoneKeepsTheKindOfChatWithTheDefaultAgent() {
        #expect(ShareLastChoice.initial(in: context(), remembered: "bot:deleted") == .botChat(profile: nil))
        #expect(ShareLastChoice.initial(in: context(), remembered: "new:deleted") == .newChat(profile: nil))
    }

    @Test func withoutADefaultRowTheFirstAgentIsTheDefault() {
        let context = context(agents: ["ops", "scout"])
        #expect(context.defaultAgent.profile == "ops")
        #expect(ShareLastChoice.initial(in: context, remembered: "bot:gone") == .botChat(profile: "ops"))
    }

    @Test func aSnapshotWithoutBotChatsStillOffersEveryAgentsBotChat() {
        let bare = context(botChats: [])
        #expect(bare.botChatAgents.map(\.profile) == [nil, "ops"])
        let partial = context(botChats: ["ops"])
        #expect(partial.botChatAgents.map(\.profile) == ["ops", nil], "the listed order first, then whoever it left out")
    }
}
