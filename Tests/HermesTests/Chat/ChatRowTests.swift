import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

@MainActor
@Suite("ChatRow.build")
struct ChatRowTests {
    private func tool(_ id: String, status: ToolActivity.Status = .succeeded) -> TranscriptItem {
        .tool(ToolActivity(id: id, name: "terminal", context: id, status: status))
    }

    private func ids(_ rows: [ChatRow]) -> [String] { rows.map(\.id) }

    @Test("consecutive tool items fold into one row whose id is stable as the group grows")
    func toolsFold() {
        let user = TranscriptItem.user(UserMessage(id: "u", text: "go"))
        let text = TranscriptItem.assistant(AssistantMessage(id: "a", text: "done"))

        let two = ChatRow.build(items: [user, tool("t1"), tool("t2"), text], answered: [], requests: [])
        let three = ChatRow.build(items: [user, tool("t1"), tool("t2"), tool("t3"), text], answered: [], requests: [])

        #expect(ids(two) == ["u", "tools-t1", "a"])
        #expect(ids(three) == ["u", "tools-t1", "a"])
        guard case let .tools(_, grouped) = three[1] else {
            Issue.record("expected a tools row")
            return
        }
        #expect(grouped.map(\.id) == ["t1", "t2", "t3"])
    }

    @Test("tools separated by text form separate rows")
    func toolsSeparatedByText() {
        let items: [TranscriptItem] = [
            tool("t1"), .assistant(AssistantMessage(id: "a", text: "between")), tool("t2"),
        ]
        #expect(ids(ChatRow.build(items: items, answered: [], requests: [])) == ["tools-t1", "a", "tools-t2"])
    }

    @Test("answered notes follow the item they were answered after, even inside a tool run")
    func answeredNotesPlacement() {
        let items: [TranscriptItem] = [
            .user(UserMessage(id: "u", text: "go")), tool("t1"), tool("t2"),
            .assistant(AssistantMessage(id: "a", text: "ok")),
        ]
        let afterTool = AnsweredRequest(id: "r1", afterItemID: "t1", symbol: "checkmark.circle", text: "Allowed once")
        let atStart = AnsweredRequest(id: "r0", afterItemID: nil, symbol: "checkmark.circle", text: "Denied")
        let rows = ChatRow.build(items: items, answered: [afterTool, atStart], requests: [])
        #expect(ids(rows) == ["answered-r0", "u", "tools-t1", "answered-r1", "a"])
    }

    @Test("pending requests close the list")
    func pendingRequestsLast() {
        let request = ServerRequest.approval(Fixture.approval(id: "srq-9", session: "rt"))
        let rows = ChatRow.build(items: [.user(UserMessage(id: "u", text: "x"))], answered: [], requests: [request])
        #expect(ids(rows) == ["u", "request-srq-9"])
    }

    @Test("an empty transcript has no rows")
    func empty() {
        #expect(ChatRow.build(items: [], answered: [], requests: []).isEmpty)
    }
}

@MainActor
@Suite("ChatFormat")
struct ChatFormatTests {
    @Test("elapsed time reads as seconds, then minutes with zero-padded seconds")
    func elapsed() {
        #expect(ChatFormat.elapsed(0) == "0s")
        #expect(ChatFormat.elapsed(8.9) == "8s")
        #expect(ChatFormat.elapsed(59.9) == "59s")
        #expect(ChatFormat.elapsed(65) == "1m 05s")
        #expect(ChatFormat.elapsed(-3) == "0s")
    }

    @Test("tool durations keep a decimal under ten seconds")
    func toolDuration() {
        #expect(ChatFormat.toolDuration(0.04) == "0.0s")
        #expect(ChatFormat.toolDuration(1.26) == "1.3s")
        #expect(ChatFormat.toolDuration(12.7) == "12s")
    }

    @Test("reasoning titles follow Desktop: Thinking / Thought briefly / Thought for Ns / Thought")
    func reasoningTitles() {
        #expect(ChatFormat.reasoningTitle(isStreaming: true, duration: nil) == "Thinking")
        #expect(ChatFormat.reasoningTitle(isStreaming: false, duration: nil) == "Thought")
        #expect(ChatFormat.reasoningTitle(isStreaming: false, duration: 0.4) == "Thought briefly")
        #expect(ChatFormat.reasoningTitle(isStreaming: false, duration: 12.2) == "Thought for 12s")
    }

    @Test("the recording clock is m:ss")
    func clock() {
        #expect(ChatFormat.clock(0) == "0:00")
        #expect(ChatFormat.clock(7.9) == "0:07")
        #expect(ChatFormat.clock(300) == "5:00")
    }

    @Test("tool payloads are pretty-printed, clipped when huge, and empty values are hidden")
    func payloads() {
        #expect(ChatFormat.payload(nil) == nil)
        #expect(ChatFormat.payload(.null) == nil)
        #expect(ChatFormat.payload(.object([:])) == nil)
        #expect(ChatFormat.payload(.string("  plain output \n")) == "plain output")
        #expect(ChatFormat.payload(.object(["b": .number(1), "a": .string("x")]))?.contains("\"a\" : \"x\"") == true)

        let huge = ChatFormat.payload(.string(String(repeating: "x", count: 20_000)))
        #expect(huge?.hasSuffix("… (8000 more characters)") == true)
    }

    @Test("errors map to plain sentences")
    func errorText() {
        #expect(ChatErrorText.describe(GatewayError.notConnected) == "Not connected to Hermes.")
        #expect(ChatErrorText.describe(GatewayError.timeout(method: "x")) == "Hermes didn't respond in time.")
        #expect(ChatErrorText.describe(GatewayError.rpc(code: 4007, message: "session not found")) == "session not found")
        #expect(ChatErrorText.describe(DashboardError.http(status: 500, detail: nil)) == "The request failed.")
        #expect(ChatErrorText.describe(AuthError.sessionExpired) == "Your session expired. Sign in again.")
        #expect(ChatErrorText.describe(CancellationError()) == "Something went wrong.")
    }
}
