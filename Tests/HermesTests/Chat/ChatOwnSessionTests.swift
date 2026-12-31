import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// The server's plugin sends notices for the chats this phone started or wrote into: the chat model says which, by the stored
/// session id, whenever a message leaves for it or it creates a session (`ChatSessionContext.ownSession`).
@MainActor
@Suite("Chats written from this phone")
struct ChatOwnSessionTests {
    @Test("opening and reading an existing chat reports nothing")
    func openingIsNotWriting() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        #expect(harness.ownedSessions.ids.isEmpty, "a chat another client started stays another client's until the phone writes")
    }

    @Test("a message sent into an existing chat reports its stored id before it is submitted")
    func sendingReportsTheChat() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "and a third?"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(harness.ownedSessions.ids == ["s1"])
    }

    @Test("a new chat reports the session it created, and again with its first message")
    func creatingReportsTheNewChat() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }
        #expect(harness.ownedSessions.ids.isEmpty, "nothing exists before the first send")

        harness.model.composer.draft = "hello"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(Set(harness.ownedSessions.ids) == ["stored1"])
        #expect(harness.ownedSessions.ids.count >= 1)
    }

    @Test("a bot's hidden chat counts as the phone's once a message is sent into it")
    func botChatIsReported() async {
        let harness = ChatHarness(target: .bot(Fixture.bot(canonical: "canon-1")), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        #expect(harness.ownedSessions.ids.isEmpty)

        harness.model.composer.draft = "status?"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(harness.ownedSessions.ids.contains("canon-1"))
    }

    @Test("a retried message reports the chat again")
    func retryReportsAgain() async throws {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        }
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "again please"
        harness.model.send()
        #expect(await eventually { if case .failed = harness.model.lastUserDelivery { true } else { false } })
        let failed = try #require(harness.model.transcript.lastUser)
        #expect(harness.ownedSessions.ids == ["s1"], "even a send that failed was written from this phone")

        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 3)) }
        harness.model.retry(messageID: failed.id)
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        #expect(harness.ownedSessions.ids == ["s1", "s1"])
    }

    @Test("a spoken message is written from this phone like a typed one")
    func voiceMessageReports() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }

        harness.model.show(OutgoingMessage(
            localID: ChatViewModel.newLocalID(), text: "what is the weather", attachments: [], origin: .voice(interrupted: false)
        ))
        #expect(await harness.waitForCall("submit("))
        #expect(harness.ownedSessions.ids == ["s1"])
    }
}
