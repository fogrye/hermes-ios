import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// What a chat row says under its title: the last message (with "You: " for the user's own), the server's preview only
/// when it adds something to the title, nothing otherwise.
struct ChatRowPreviewTests {
    private func resolve(_ title: String?, server: String? = nil, last: ChatPreview? = nil) -> RowPreview? {
        RowPreview.resolve(title: title, serverPreview: server, last: last)
    }

    // MARK: Duplicates of the title

    @Test func aServerPreviewEqualToTheTitleIsDropped() {
        #expect(resolve("Fix flaky test", server: "Fix flaky test") == nil)
        #expect(resolve("Fix flaky test", server: "  fix FLAKY test.\n") == nil)
    }

    @Test func aPreviewThatIsTheStartOfTheTitleIsDropped() {
        #expect(resolve("Summarize the weekly report for the team", server: "Summarize the weekly report") == nil)
    }

    @Test func aTitleCutShortFromTheFirstMessageKeepsOnlyTheContinuation() {
        let preview = resolve("Fix flaky test…", server: "Fix flaky test in CI where the retry loops forever")
        #expect(preview == RowPreview(text: "…in CI where the retry loops forever", fromUser: false))
    }

    @Test func aPreviewThatOnlyStartsWithTheTitleLettersIsNotTheTitle() {
        #expect(resolve("Fix", server: "Fixture setup is slow")?.text == "Fixture setup is slow")
        #expect(resolve("History of Rome", server: "Hi")?.text == "Hi")
    }

    @Test func aDifferentServerPreviewIsKept() {
        #expect(resolve("Lisbon trip", server: "Plan three days in Lisbon with kids") == RowPreview(
            text: "Plan three days in Lisbon with kids", fromUser: false
        ))
    }

    @Test func anUntitledChatShowsItsServerPreview() {
        #expect(resolve(nil, server: "What is the capital of Portugal?")?.text == "What is the capital of Portugal?")
        #expect(resolve(nil, server: "   ") == nil)
        #expect(resolve(nil, server: nil) == nil)
    }

    @Test func accentsAndPunctuationDoNotHideADuplicate() {
        #expect(resolve("Café, plans!", server: "cafe plans") == nil)
    }

    // MARK: Last message

    @Test func theLastAssistantMessageWinsOverTheServerPreview() {
        let last = ChatPreview(text: "Done. The test passes now.", fromUser: false)
        #expect(resolve("Fix flaky test", server: "Fix flaky test in CI", last: last) == RowPreview(
            text: "Done. The test passes now.", fromUser: false
        ))
    }

    @Test func theUsersLastMessageIsMarkedAsTheirs() {
        let last = ChatPreview(text: "thanks, ship it", fromUser: true)
        #expect(resolve("Fix flaky test", last: last) == RowPreview(text: "thanks, ship it", fromUser: true))
    }

    @Test func aLastMessageThatIsTheTitleFallsBackToTheServerPreviewThenToNothing() {
        let last = ChatPreview(text: "Fix flaky test", fromUser: true)
        #expect(resolve("Fix flaky test", server: "Fix flaky test", last: last) == nil)
        #expect(resolve("Fix flaky test", server: "Fix flaky test please", last: last)?.text == "…please")
    }

    // MARK: From a cached transcript

    private func user(_ text: String, attachments: [MessageAttachment] = []) -> TranscriptItem {
        .user(UserMessage(id: UUID().uuidString, text: text, attachments: attachments))
    }

    private func assistant(_ text: String) -> TranscriptItem {
        .assistant(AssistantMessage(id: UUID().uuidString, text: text))
    }

    private func tool() -> TranscriptItem {
        .tool(ToolActivity(id: UUID().uuidString, name: "terminal", status: .succeeded))
    }

    @Test func theLastMessageSkipsToolsAndReasoning() {
        let items = [user("list files"), assistant("Here are the files."), tool(),
                     .reasoning(ReasoningBlock(id: "r", text: "hmm"))]
        #expect(ChatPreview.lastMessage(in: items) == ChatPreview(text: "Here are the files.", fromUser: false))
    }

    @Test func aTurnThatEndedWithTheUsersMessageIsTheirs() {
        #expect(ChatPreview.lastMessage(in: [assistant("Hi!"), user("and tomorrow?")]) == ChatPreview(
            text: "and tomorrow?", fromUser: true
        ))
    }

    @Test func aPhotoAloneReadsAsPhoto() {
        let photo = MessageAttachment(kind: .image, path: "/tmp/a.png", name: "a.png")
        #expect(ChatPreview.lastMessage(in: [user("", attachments: [photo])]) == ChatPreview(text: "Photo", fromUser: true))
    }

    @Test func aChatWithoutMessagesHasNoLastMessage() {
        #expect(ChatPreview.lastMessage(in: []) == nil)
        #expect(ChatPreview.lastMessage(in: [tool()]) == nil)
    }

    @Test func markdownReducesToOneLineOfPlainText() {
        let markdown = """
        ## Plan

        - **Book** the [flights](https://example.com)
        - Check `visa` rules

        ```swift
        let x = 1
        ```
        1. Pack
        """
        #expect(ChatPreview.plainText(fromMarkdown: markdown) == "Plan Book the flights Check visa rules let x = 1 Pack")
    }

    @Test func aTableLosesItsRulesAndPipes() {
        let table = "| a | b |\n|---|---|\n| 1 | 2 |"
        #expect(ChatPreview.plainText(fromMarkdown: table) == "a b 1 2")
    }

    @Test func theTextIsBounded() {
        let long = String(repeating: "word ", count: 500)
        #expect(ChatPreview.plainText(fromMarkdown: long).count <= ChatPreview.characterLimit)
    }
}

/// The live line of a chat row: the step of a turn this socket sees.
@MainActor
struct RunningToolsTests {
    private func make(mapping: [String: String] = ["rt1": "stored1"]) -> (RunningTools, FakeGateway) {
        let gateway = FakeGateway()
        let tools = RunningTools(gateway: gateway, storedID: { mapping[$0] })
        return (tools, gateway)
    }

    private func event(_ kind: GatewayEvent.Kind, seq: Int, runtime: String = "rt1") -> GatewayEvent {
        GatewayEvent(sessionID: runtime, seq: seq, kind: kind)
    }

    @Test func aToolStartShowsItsTitleAndTheTurnEndClearsIt() {
        let (tools, _) = make()
        tools.receive(event(.messageStart(turnID: "t1"), seq: 1))
        #expect(tools.status(forStored: "stored1") == .thinking)
        tools.receive(event(.toolStart(ToolStart(toolID: "c1", name: "terminal", args: .object(["command": .string("sleep 12")]))), seq: 2))
        #expect(tools.status(forStored: "stored1") == .tool("Running sleep 12"))
        #expect(tools.status(forStored: "stored1")?.line == "Running sleep 12…")
        tools.receive(event(.messageDelta(text: "Done", segment: nil, turnID: "t1"), seq: 3))
        #expect(tools.status(forStored: "stored1") == .writing)
        tools.receive(event(.messageComplete(MessageCompletion(text: "Done", status: .complete)), seq: 4))
        #expect(tools.status(forStored: "stored1") == nil)
    }

    @Test func aReplayedEventDoesNotBringTheTurnBack() {
        let (tools, _) = make()
        tools.receive(event(.messageStart(turnID: "t1"), seq: 1))
        tools.receive(event(.messageComplete(MessageCompletion(text: "x", status: .complete)), seq: 2))
        tools.receive(event(.toolStart(ToolStart(toolID: "c1", name: "terminal")), seq: 1))
        #expect(tools.status(forStored: "stored1") == nil)
    }

    @Test func aSessionTheMappingDoesNotKnowIsNotShown() {
        let (tools, _) = make(mapping: [:])
        tools.receive(event(.messageStart(turnID: "t1"), seq: 1))
        #expect(tools.statuses.isEmpty)
    }

    @Test func eventsFromTheGatewayStreamDriveIt() async {
        let (tools, gateway) = make()
        tools.start()
        gateway.emit(event(.messageStart(turnID: "t1"), seq: 1))
        #expect(await eventually { tools.status(forStored: "stored1") == .thinking })
        tools.stop()
        #expect(tools.statuses.isEmpty)
    }
}
