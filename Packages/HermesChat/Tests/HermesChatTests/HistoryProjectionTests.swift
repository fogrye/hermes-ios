import Foundation
import HermesCore
import Testing
@testable import HermesChat

@Suite("ChatTranscript – history projection")
struct HistoryProjectionTests {
    @Test("a transcript built from a projection made earlier equals one built from the rows")
    func projectedHistoryEqualsRows() throws {
        let rows = try Fixture.rawMessages()
        let projected = ProjectedHistory(rows: rows)
        #expect(ChatTranscript(history: projected) == ChatTranscript(history: rows))
        var replaced = ChatTranscript()
        replaced.replaceHistory(projected)
        #expect(replaced == ChatTranscript(history: rows))
    }

    @Test("real session-messages.json: ids, tool results, reasoning and attachment parsing")
    func realSession() throws {
        let transcript = ChatTranscript(history: try Fixture.rawMessages())
        #expect(transcript.items.map(\.id) == [
            "row-5", "row-6", "row-7", "row-8-reasoning", "tool-call_yvw7z4vMzTGFhB0WNgdpvrzu", "row-10",
            "row-11", "tool-call_ZV69yqlB0VzqJDgZ0eRf8Vtz", "row-14-reasoning", "row-14",
        ])
        #expect(!transcript.isRunning)

        guard case let .user(first) = transcript.items[0] else { return fail("user expected") }
        #expect(first.text == "Think briefly, then reply with a short markdown list of 2 fruits and one inline `code` word.")
        #expect(first.delivery == .sent)
        #expect(first.timestamp != nil)

        guard case let .reasoning(reasoning) = transcript.items[3] else { return fail("reasoning expected") }
        #expect(reasoning.text.hasPrefix("**Figuring out tool usage**"))
        #expect(reasoning.duration == nil)
        #expect(!reasoning.isStreaming)

        guard case let .tool(terminal) = transcript.items[4] else { return fail("tool expected") }
        #expect(terminal.name == "terminal")
        #expect(terminal.status == .succeeded)
        #expect(terminal.result?["output"]?.stringValue == "hermes-ios-probe")
        #expect(terminal.result?["exit_code"]?.intValue == 0)
        #expect(terminal.arguments?["command"]?.stringValue == "echo hermes-ios-probe")
        #expect(terminal.context == "echo hermes-ios-probe")

        guard case let .assistant(answer) = transcript.items[5] else { return fail("assistant expected") }
        #expect(answer.text == "The output was `hermes-ios-probe`.")

        guard case let .user(withAttachments) = transcript.items[6] else { return fail("user expected") }
        #expect(withAttachments.text == "Describe the attached image in 5 words and quote the note file.")
        #expect(withAttachments.attachments == [
            MessageAttachment(kind: .file, path: "/Users/yuriikuvshynov/.hermes/attachments/note.txt", name: "note.txt"),
            MessageAttachment(kind: .image, path: "/Users/yuriikuvshynov/.hermes/images/upload_lbyaywpa.png", name: "upload_lbyaywpa.png"),
        ])

        guard case let .tool(vision) = transcript.items[7] else { return fail("tool expected") }
        #expect(vision.name == "vision_analyze")
        #expect(vision.status == .succeeded)
        #expect(vision.result?["success"]?.boolValue == true)
    }

    private func row(
        _ id: Int,
        _ role: RawMessage.Role,
        _ content: String = "",
        calls: [RawToolCall] = [],
        callID: String? = nil,
        reasoning: String? = nil,
        display: String? = nil
    ) -> RawMessage {
        RawMessage(rowID: id, role: role, content: content, toolCalls: calls, toolCallID: callID, toolName: nil,
                   timestamp: Date(timeIntervalSince1970: Double(id)), reasoning: reasoning, displayKind: display)
    }

    @Test("hidden and system rows are skipped")
    func skipsHidden() {
        let transcript = ChatTranscript(history: [
            row(1, .system, "be nice"),
            row(2, .user, "hi"),
            row(3, .assistant, "secret", display: "hidden"),
            row(4, .assistant, "hello"),
        ])
        #expect(transcript.items.map(\.id) == ["row-2", "row-4"])
    }

    @Test("backend-authored rows become info notes, not user bubbles")
    func machineNoticesAreNotUserMessages() {
        let marker = "[System: The active model for this chat has changed to k3.]"
        let transcript = ChatTranscript(history: [
            row(1, .user, "hi"),
            row(2, .assistant, "hello"),
            row(3, .user, marker, display: "model_switch"),
            row(4, .user, "again"),
        ])
        #expect(transcript.items.map(\.id) == ["row-1", "row-2", "row-3", "row-4"])
        guard case let .notice(notice) = transcript.items[2] else { return fail("notice expected") }
        #expect(notice.kind == .info)
        #expect(notice.message == "Model changed")
    }

    @Test("tool failure detection from result text")
    func failureClassification() {
        func status(for content: String) -> ToolActivity.Status {
            let call = RawToolCall(id: "c", name: "terminal", arguments: #"{"command":"x"}"#)
            let transcript = ChatTranscript(history: [
                row(1, .assistant, calls: [call]),
                row(2, .tool, content, callID: "c"),
                row(3, .assistant, "done"),
            ])
            guard case let .tool(tool) = transcript.items[0] else { return .running }
            return tool.status
        }
        #expect(status(for: #"{"output":"ok","exit_code":0,"error":null}"#) == .succeeded)
        #expect(status(for: #"{"output":"","exit_code":2,"error":null}"#) == .failed)
        #expect(status(for: #"{"error":"boom"}"#) == .failed)
        #expect(status(for: #"{"error":""}"#) == .succeeded)
        #expect(status(for: #"{"success":false,"message":"no"}"#) == .failed)
        #expect(status(for: #"{"success":true,"error":"stale"}"#) == .succeeded)
        #expect(status(for: "Error: file not found") == .failed)
        #expect(status(for: "42") == .succeeded)
    }

    @Test("plain-text tool results are kept as strings, JSON results parsed")
    func resultParsing() {
        let call = RawToolCall(id: "c", name: "read_file", arguments: #"{"path":"/a/b.txt"}"#)
        let transcript = ChatTranscript(history: [
            row(1, .assistant, calls: [call]), row(2, .tool, "plain text", callID: "c"), row(3, .assistant, "ok"),
        ])
        guard case let .tool(tool) = transcript.items[0] else { return fail("tool expected") }
        #expect(tool.result == .string("plain text"))
        #expect(tool.context == "/a/b.txt")
    }

    @Test("unmatched call at the tail stays running; abandoned ones before newer rows fail")
    func unmatchedCalls() {
        let abandoned = RawToolCall(id: "old", name: "terminal", arguments: "{}")
        let tail = RawToolCall(id: "tail", name: "terminal", arguments: "{}")
        let transcript = ChatTranscript(history: [
            row(1, .user, "go"),
            row(2, .assistant, calls: [abandoned]),
            row(3, .user, "never mind"),
            row(4, .assistant, calls: [tail]),
        ])
        guard case let .tool(old) = transcript.items[1], case let .tool(latest) = transcript.items[3] else {
            return fail("tools expected")
        }
        #expect(old.status == .failed)
        #expect(latest.status == .running)
    }

    @Test("parallel calls: results may arrive in any order and fill their own call")
    func parallelCalls() {
        let a = RawToolCall(id: "a", name: "read_file", arguments: "{}")
        let b = RawToolCall(id: "b", name: "terminal", arguments: "{}")
        let transcript = ChatTranscript(history: [
            row(1, .assistant, "checking", calls: [a, b]),
            row(2, .tool, #"{"exit_code":1}"#, callID: "b"),
            row(3, .tool, "contents", callID: "a"),
        ])
        #expect(transcript.items.map(\.id) == ["row-1", "tool-a", "tool-b"])
        guard case let .tool(first) = transcript.items[1], case let .tool(second) = transcript.items[2] else {
            return fail("tools expected")
        }
        #expect(first.status == .succeeded)
        #expect(second.status == .failed)
    }

    @Test("orphan tool row without its call is still shown")
    func orphanTool() {
        var tool = row(5, .tool, #"{"ok":true}"#, callID: "zzz")
        tool.toolName = "memory"
        let transcript = ChatTranscript(history: [tool])
        guard case let .tool(item)? = transcript.items.first else { return fail("tool expected") }
        #expect(item.id == "tool-zzz")
        #expect(item.name == "memory")
    }

    // MARK: stopped turns (`display_metadata.interrupted`)

    private func stopped(_ transcript: ChatTranscript) -> [String] {
        transcript.items.compactMap { item in
            if case let .assistant(message) = item, message.isStopped { message.id } else { nil }
        }
    }

    @Test("the partial reply of a stopped turn is marked, the replies around it are not")
    func stoppedReply() {
        let transcript = ChatTranscript(history: [
            RawMessage(rowID: 1, role: .user, content: "first"),
            RawMessage(rowID: 2, role: .assistant, content: "Once upon", interrupted: true),
            RawMessage(rowID: 3, role: .user, content: "next"),
            RawMessage(rowID: 4, role: .assistant, content: "Sure."),
        ])
        #expect(transcript.items.map(\.id) == ["row-1", "row-2", "row-3", "row-4"])
        #expect(stopped(transcript) == ["row-2"])
    }

    @Test("the empty row that closes a turn stopped in a tool marks the newest reply of that turn only")
    func stoppedInATool() {
        let call = RawToolCall(id: "c", name: "terminal", arguments: "{}")
        let transcript = ChatTranscript(history: [
            RawMessage(rowID: 1, role: .user, content: "earlier"),
            RawMessage(rowID: 2, role: .assistant, content: "done"),
            RawMessage(rowID: 3, role: .user, content: "run it"),
            RawMessage(rowID: 4, role: .assistant, content: "Running.", toolCalls: [call]),
            RawMessage(rowID: 5, role: .tool, content: "[Command interrupted]", toolCallID: "c"),
            RawMessage(rowID: 6, role: .assistant, content: "", displayKind: "hidden", interrupted: true),
        ])
        #expect(stopped(transcript) == ["row-4"])

        // A turn that wrote no text at all has no reply to carry the mark: nothing is marked, nor the earlier turn's reply.
        let silent = ChatTranscript(history: [
            RawMessage(rowID: 1, role: .user, content: "earlier"),
            RawMessage(rowID: 2, role: .assistant, content: "done"),
            RawMessage(rowID: 3, role: .user, content: "run it"),
            RawMessage(rowID: 4, role: .assistant, content: "", toolCalls: [call]),
            RawMessage(rowID: 5, role: .tool, content: "[Command interrupted]", toolCallID: "c"),
            RawMessage(rowID: 6, role: .assistant, content: "", displayKind: "hidden", interrupted: true),
        ])
        #expect(stopped(silent).isEmpty)
    }

    @Test("a hidden row that is not a stop marks nothing")
    func hiddenRowWithoutAStop() {
        let transcript = ChatTranscript(history: [
            RawMessage(rowID: 1, role: .user, content: "go"),
            RawMessage(rowID: 2, role: .assistant, content: "Working."),
            RawMessage(rowID: 3, role: .assistant, content: "", displayKind: "hidden"),
        ])
        #expect(stopped(transcript).isEmpty)
    }
}
