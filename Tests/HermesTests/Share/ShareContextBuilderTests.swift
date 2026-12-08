import Foundation
import HermesCore
import HermesShare
import Testing
@testable import Hermes

@Suite("Share sheet snapshot")
@MainActor
struct ShareContextBuilderTests {
    private func bot(_ name: String, isDefault: Bool = false) -> BotProfile {
        BotProfile(name: name, isDefault: isDefault)
    }

    @Test func theDefaultAgentComesFirstAndIsTheUnscopedProfile() {
        let context = ShareContextBuilder.build(
            serverName: "gw", bots: [bot("ops"), bot("default", isDefault: true)], sessions: [], avatarFile: { _ in nil }
        )
        #expect(context.signedIn)
        #expect(context.agents.map(\.profile) == [nil, "ops"])
        #expect(context.agents.first?.title == "Hermes")
    }

    @Test func chatsAreNewestFirstWithoutArchivedOrHiddenRows() {
        let sessions = [
            SessionSummary(id: "old", title: "Old", profile: "ops", lastActive: Date(timeIntervalSince1970: 1)),
            SessionSummary(id: "new", title: "New", lastActive: Date(timeIntervalSince1970: 9)),
            SessionSummary(id: "gone", title: "Gone", archived: true, lastActive: Date(timeIntervalSince1970: 20)),
            SessionSummary(id: "bot", title: "Bot chat", hidden: true, lastActive: Date(timeIntervalSince1970: 30)),
        ]
        let context = ShareContextBuilder.build(
            serverName: nil, bots: [bot("default", isDefault: true), bot("ops")], sessions: sessions, avatarFile: { _ in nil }
        )
        #expect(context.chats.map(\.sessionID) == ["new", "old"])
        #expect(context.chats.last?.agentTitle == "ops")
        #expect(context.chats.first?.profile == nil)
    }

    @Test func aChatOfAHiddenAgentStillNamesItsAgent() {
        let hidden = BotProfile(name: "secret", meta: BotMeta(pinned: false, hidden: true))
        let sessions = [SessionSummary(id: "s", title: "Hush", profile: "secret", lastActive: Date(timeIntervalSince1970: 3))]
        let context = ShareContextBuilder.build(
            serverName: nil, bots: [bot("default", isDefault: true), hidden], sessions: sessions, avatarFile: { _ in nil }
        )
        #expect(context.chats.first?.agentTitle == "secret")
    }

    @Test func aChatWithoutTitleFallsBackToItsPreview() {
        let sessions = [SessionSummary(id: "a", preview: "What about tides?"), SessionSummary(id: "b")]
        let context = ShareContextBuilder.build(serverName: nil, bots: [], sessions: sessions, avatarFile: { _ in nil })
        #expect(Set(context.chats.map(\.title)) == ["What about tides?", "New chat"])
    }

    @Test func sharedTextJoinsWhatWasTypedWithoutRepeatingIt() {
        #expect(ChatViewModel.merged("", "Shared") == "Shared")
        #expect(ChatViewModel.merged("Typed", "Shared") == "Typed\n\nShared")
        #expect(ChatViewModel.merged("Typed\nShared", "Shared") == "Typed\nShared")
        #expect(ChatViewModel.merged("Typed", " ") == "Typed")
    }
}
