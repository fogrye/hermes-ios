import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// A Bot Chat is one conversation that never resets; `@agent` mentions in any chat are identified for the model; the
/// header says what the bot is doing.
@MainActor
struct BotChatTests {
    private let roster = [
        BotProfile(name: "default", isDefault: true),
        BotProfile(name: "scout", meta: BotMeta(title: "Scout")),
        BotProfile(name: "scribe"),
    ]

    private func harness(_ target: ChatTarget, history: [RawMessage] = Fixture.history()) async -> ChatHarness {
        let harness = ChatHarness(target: target, history: history, roster: roster)
        await harness.start()
        return harness
    }

    // MARK: Never resets

    @Test func newInABotChatCompactsInsteadOfOpeningAnotherChat() async {
        let h = await harness(.bot(Fixture.bot(name: "scout", canonical: "s1")))
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/new")!)
        #expect(h.model.controls.navigation == nil, "no new chat view")
        #expect(h.gateway.calls.contains { $0.hasPrefix("compress(") })
        #expect(h.model.controls.notice == "This chat never resets, so it was compacted instead.")
    }

    @Test func resetIsTheSameCommand() async {
        let h = await harness(.bot(Fixture.bot(name: "scout", canonical: "s1")))
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/reset")!)
        #expect(h.model.controls.navigation == nil)
        #expect(h.gateway.calls.contains { $0.hasPrefix("compress(") })
    }

    @Test func aRunningBotChatDoesNotCompactMidTurn() async {
        let h = ChatHarness(target: .bot(Fixture.bot(name: "scout", canonical: "s1")), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = true }
        }
        await h.start()
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/new")!)
        #expect(h.model.controls.notice == "Stop the current reply first, then run /new.")
        #expect(!h.gateway.calls.contains { $0.hasPrefix("compress(") })
    }

    @Test func otherChatsKeepNewChatFreedom() async {
        let h = await harness(.session(Fixture.summary(profile: "scout")))
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/new")!)
        #expect(h.model.controls.navigation == .replaceWithNewChat)
        #expect(!h.gateway.calls.contains { $0.hasPrefix("compress(") })
    }

    // MARK: Mentions

    @Test func aMentionIsSentWithTheNoteButShownAsTyped() async {
        let h = await harness(.bot(Fixture.bot(name: "scribe", canonical: "s1")))
        defer { h.stop() }
        h.model.composer.draft = "@scout please check the numbers"
        h.model.send()
        #expect(await h.waitForCall("submit("))
        let sent = h.gateway.calls.first { $0.hasPrefix("submit(") } ?? ""
        #expect(sent.contains("@scout please check the numbers"))
        #expect(sent.contains("@scout = agent profile \"scout\" (\"Scout\")"))
        #expect(sent.contains("message_agent"))
        #expect(h.model.transcript.userTexts.last == "@scout please check the numbers", "the row shows what was typed")
    }

    @Test func aMessageWithoutMentionsOrToItsOwnAgentCarriesNoNote() async {
        let h = await harness(.bot(Fixture.bot(name: "scribe", canonical: "s1")))
        defer { h.stop() }
        h.model.composer.draft = "plain message to @scribe myself"
        h.model.send()
        #expect(await h.waitForCall("submit("))
        #expect(h.gateway.calls.first { $0.hasPrefix("submit(") } == "submit(rt-s1,plain message to @scribe myself)")
    }

    @Test func theComposerOffersAgentsRightAwayAndInsertsTheirTag() async throws {
        let h = await harness(.bot(Fixture.bot(name: "scribe", canonical: "s1")))
        defer { h.stop() }
        let suggestions = try #require(h.model.composer.suggestions)
        suggestions.draftChanged("ask @sc")
        let first = try #require(suggestions.items.first)
        #expect(first.kind == .agent)
        #expect(first.insertion == "@scout")
        #expect(suggestions.accepted(first, in: "ask @sc") == "ask @scout ")
    }

    // MARK: Header

    @Test func theHeaderStatusPutsAQuestionBeforeARunningTurn() {
        #expect(BotChatStatus.of(awaitingInput: false, running: false) == .idle)
        #expect(BotChatStatus.of(awaitingInput: false, running: true) == .working)
        #expect(BotChatStatus.of(awaitingInput: true, running: true) == .needsInput)
        #expect(BotChatStatus.of(awaitingInput: true, running: false) == .needsInput)
    }
}
