import Foundation
import HermesCore
import Testing
@testable import HermesChat

@Suite("ChatTranscript – reducer transitions")
struct ChatTranscriptReducerTests {
    private let base = Date(timeIntervalSince1970: 3_000_000)

    /// Applies kinds in order with strictly increasing `seq` (starting at `seq`) and 1 s apart timestamps.
    private func run(
        _ kinds: [GatewayEvent.Kind],
        from transcript: ChatTranscript = ChatTranscript(),
        seq: Int = 1,
        at start: TimeInterval = 0
    ) -> ChatTranscript {
        var transcript = transcript
        for (offset, kind) in kinds.enumerated() {
            let at = base.addingTimeInterval(start + Double(offset))
            transcript.apply(GatewayEvent(sessionID: "s", seq: seq + offset, kind: kind), at: at)
        }
        return transcript
    }

    private func delta(_ text: String?, segment: Int? = 0) -> GatewayEvent.Kind {
        .messageDelta(text: text, segment: segment, turnID: "t")
    }

    private func complete(
        _ text: String,
        status: MessageCompletion.Status = .complete,
        reasoning: String? = nil,
        error: String? = nil
    ) -> GatewayEvent.Kind {
        .messageComplete(MessageCompletion(text: text, status: status, reasoning: reasoning, errorMessage: error))
    }

    private func tool(_ id: String, _ name: String = "terminal", context: String? = nil) -> GatewayEvent.Kind {
        .toolStart(ToolStart(toolID: id, name: name, context: context, args: .object(["command": .string(context ?? "")])))
    }

    private func toolDone(_ id: String, _ name: String = "terminal", result: JSONValue, duration: Double? = 1.5) -> GatewayEvent.Kind {
        .toolComplete(ToolCompletion(toolID: id, name: name, args: nil, duration: duration, result: result))
    }

    // MARK: message lifecycle

    @Test("message.start marks the turn running and keeps an earlier local start time")
    func start() {
        var transcript = ChatTranscript()
        transcript.setRunning(true, at: base)
        transcript = run([.messageStart(turnID: "t")], from: transcript, at: 5)
        #expect(transcript.isRunning)
        #expect(transcript.turnStartedAt == base)

        let fresh = run([.messageStart(turnID: "t")], at: 5)
        #expect(fresh.turnStartedAt == base.addingTimeInterval(5))
    }

    @Test("deltas build one streaming segment; leading whitespace of a segment is dropped")
    func deltaAppend() {
        let transcript = run([.messageStart(turnID: "t"), delta("\n\nHel"), delta("lo"), delta(" there")])
        #expect(transcript.items.count == 1)
        guard case let .assistant(message) = transcript.items[0] else { return fail("assistant expected") }
        #expect(message.text == "Hello there")
        #expect(message.isStreaming)
    }

    @Test("text == nil closes the segment; the next delta starts a new assistant item after tools")
    func segments() {
        let transcript = run([
            .messageStart(turnID: "t"), delta("Let me look", segment: 0), delta(nil, segment: 0),
            tool("a", context: "ls"), toolDone("a", result: .object(["exit_code": .number(0)])),
            delta("Found it", segment: 1),
        ])
        #expect(transcript.items.map(\.kindName) == ["assistant", "tool", "assistant"])
        guard case let .assistant(first) = transcript.items[0], case let .assistant(second) = transcript.items[2] else {
            return fail("assistants expected")
        }
        #expect(first.text == "Let me look")
        #expect(!first.isStreaming)
        #expect(second.text == "Found it")
        #expect(second.isStreaming)
        #expect(first.id != second.id)
    }

    @Test("a new segment number alone starts a new bubble")
    func segmentNumberBoundary() {
        let transcript = run([.messageStart(turnID: "t"), delta("one", segment: 0), delta("two", segment: 1)])
        #expect(transcript.items.count == 2)
        guard case let .assistant(first) = transcript.items[0] else { return fail("assistant expected") }
        #expect(!first.isStreaming)
    }

    @Test("message.interim seals its own assistant item and does not duplicate identical streamed text")
    func interim() {
        let separate = run([.messageStart(turnID: "t"), delta("Working"), .messageInterim(text: "Checking the logs")])
        #expect(separate.items.count == 2)
        guard case let .assistant(second) = separate.items[1] else { return fail("assistant expected") }
        #expect(second.text == "Checking the logs")
        #expect(!second.isStreaming)

        let same = run([.messageStart(turnID: "t"), delta("Checking"), .messageInterim(text: "Checking")])
        #expect(same.items.count == 1)
        guard case let .assistant(only) = same.items[0] else { return fail("assistant expected") }
        #expect(!only.isStreaming)
    }

    @Test("complete replaces the streamed text and stops everything")
    func completeReplaces() {
        let transcript = run([.messageStart(turnID: "t"), delta("\n\nDraft"), complete("Final answer")])
        #expect(transcript.items.count == 1)
        guard case let .assistant(message) = transcript.items[0] else { return fail("assistant expected") }
        #expect(message.text == "Final answer")
        #expect(!message.isStreaming)
        #expect(!transcript.isRunning)
        #expect(transcript.statusText == nil)
        #expect(transcript.turnStartedAt == nil)
    }

    @Test("complete appends when no text was streamed since the last tool, keeping earlier commentary")
    func completeAppendsAfterTool() {
        let transcript = run([
            .messageStart(turnID: "t"), delta("Let me check"), delta(nil),
            tool("a"), toolDone("a", result: .object([:])),
            complete("All good"),
        ])
        #expect(transcript.items.map(\.kindName) == ["assistant", "tool", "assistant"])
        guard case let .assistant(commentary) = transcript.items[0], case let .assistant(final) = transcript.items[2] else {
            return fail("assistants expected")
        }
        #expect(commentary.text == "Let me check")
        #expect(final.text == "All good")
    }

    @Test("complete does not touch an interim item; it appends the final text")
    func completeKeepsInterim() {
        let transcript = run([.messageStart(turnID: "t"), tool("a"), .messageInterim(text: "hmm"), complete("Done")])
        #expect(transcript.items.compactMap { item -> String? in
            if case let .assistant(message) = item { return message.text }
            return nil
        } == ["hmm", "Done"])
    }

    // MARK: reasoning

    @Test("reasoning deltas stream into one block and settle with a measured duration on the first message text")
    func reasoningStreaming() {
        let transcript = run([
            .messageStart(turnID: "t"), .reasoningDelta(text: "**Plan**"), .reasoningDelta(text: " go"), .reasoningDelta(text: "!"),
            delta("Hi"),
        ])
        #expect(transcript.items.map(\.kindName) == ["reasoning", "assistant"])
        guard case let .reasoning(block) = transcript.items[0] else { return fail("reasoning expected") }
        #expect(block.text == "**Plan** go!")
        #expect(!block.isStreaming)
        // First delta at +1 s, closed by the message delta at +4 s.
        #expect(block.startedAt == base.addingTimeInterval(1))
        #expect(block.duration == 3)
    }

    @Test("tool.start closes streaming reasoning; reasoning after a tool opens a new block")
    func reasoningAroundTools() {
        let transcript = run([
            .messageStart(turnID: "t"), .reasoningDelta(text: "first"), tool("a"), toolDone("a", result: .object([:])),
            .reasoningDelta(text: "second"),
        ])
        #expect(transcript.items.map(\.kindName) == ["reasoning", "tool", "reasoning"])
        guard case let .reasoning(first) = transcript.items[0], case let .reasoning(second) = transcript.items[2] else {
            return fail("reasoning expected")
        }
        #expect(!first.isStreaming)
        #expect(first.duration == 1)
        #expect(second.isStreaming)
        #expect(first.id != second.id)
    }

    @Test("reasoning.available settles the streaming block without duplicating it")
    func reasoningAvailableSettles() {
        let transcript = run([.messageStart(turnID: "t"), .reasoningDelta(text: "par"), .reasoningAvailable(text: "partial full")])
        #expect(transcript.items.count == 1)
        guard case let .reasoning(block) = transcript.items[0] else { return fail("reasoning expected") }
        #expect(block.text == "partial full")
        #expect(!block.isStreaming)
    }

    @Test("reasoning.available alone creates one settled block; a later one is ignored")
    func reasoningAvailableAlone() {
        let transcript = run([
            .messageStart(turnID: "t"), .reasoningAvailable(text: "whole thought"), .reasoningAvailable(text: "whole thought"),
        ])
        #expect(transcript.items.count == 1)
        guard case let .reasoning(block) = transcript.items[0] else { return fail("reasoning expected") }
        #expect(block.duration == nil)
    }

    @Test("completion reasoning is added only when the turn had none, before the final text")
    func completionReasoning() {
        let missing = run([.messageStart(turnID: "t"), delta("Hi"), complete("Hi there", reasoning: "because")])
        #expect(missing.items.map(\.kindName) == ["reasoning", "assistant"])
        guard case let .reasoning(block) = missing.items[0] else { return fail("reasoning expected") }
        #expect(block.text == "because")
        #expect(block.duration == nil)

        let present = run([.messageStart(turnID: "t"), .reasoningDelta(text: "because"), delta("Hi"), complete("Hi", reasoning: "because")])
        #expect(present.items.filter { if case .reasoning = $0 { true } else { false } }.count == 1)
    }

    // MARK: status line

    @Test("thinking.delta only drives the status line; empty clears it")
    func thinkingStatus() {
        var transcript = run([.messageStart(turnID: "t"), .thinkingStatus(text: "(⌐■_■) ruminating...")])
        #expect(transcript.statusText == "(⌐■_■) ruminating...")
        #expect(transcript.items.isEmpty)
        transcript = run([.thinkingStatus(text: "")], from: transcript, seq: 10)
        #expect(transcript.statusText == nil)
    }

    @Test("thinking status is ignored when no turn is running")
    func thinkingIgnoredWhenIdle() {
        #expect(run([.thinkingStatus(text: "late")]).statusText == nil)
    }

    @Test("tool.generating shows a present-tense status; tool.start clears it")
    func toolGenerating() {
        var transcript = run([.messageStart(turnID: "t"), .toolGenerating(name: "terminal")])
        #expect(transcript.statusText == "Running terminal…")
        transcript = run([.toolGenerating(name: "read_file")], from: transcript, seq: 10)
        #expect(transcript.statusText == "Exploring read_file…")
        transcript = run([tool("a")], from: transcript, seq: 20)
        #expect(transcript.statusText == nil)
    }

    @Test("tool.progress message becomes the status line")
    func toolProgress() {
        let transcript = run([.messageStart(turnID: "t"), tool("a"), .toolProgress(toolID: "a", message: "45%", percent: 45)])
        #expect(transcript.statusText == "45%")
    }

    @Test("every status line says what it is, so a client can drop the spinner and the tool names")
    func statusKinds() {
        var transcript = run([.messageStart(turnID: "t"), .thinkingStatus(text: "(◔_◔) mulling...")])
        #expect(transcript.statusKind == .spinner)
        transcript = run([.thinkingStatus(text: "⏳ still waiting on the model — 30s")], from: transcript, seq: 10)
        #expect(transcript.statusKind == .wait)
        transcript = run([.toolGenerating(name: "terminal")], from: transcript, seq: 20)
        #expect(transcript.statusKind == .tool)
        transcript = run([.statusUpdate(kind: "lifecycle", text: "Compacting context…")], from: transcript, seq: 30)
        #expect(transcript.statusKind == .server)
        transcript = run([tool("a"), .toolProgress(toolID: "a", message: "45%", percent: 45)], from: transcript, seq: 40)
        #expect(transcript.statusKind == .tool)
        transcript = run([.thinkingStatus(text: "")], from: transcript, seq: 50)
        #expect(transcript.statusText == nil)
        #expect(transcript.statusKind == .server)
    }

    @Test("a thinking frame is a wait only when it names one (Desktop's providerWaitText)")
    func thinkingFrameClassification() {
        let waits = [
            "⏳ waiting on anthropic", "⚠ rate limited — retrying", "↻ provider overloaded", "⚙ processing prompt — 31%",
            "⏳ loading qwen into memory — 43%", "⚠ no response for 60s",
        ]
        for text in waits {
            #expect(StatusKind.ofThinkingFrame(text) == .wait, "\(text)")
        }
        for text in ["(°ロ°) brainstorming...", "( •_•)>⌐■-■ pondering...", "⏳", "waiting on nothing", ""] {
            #expect(StatusKind.ofThinkingFrame(text) == .spinner, "\(text)")
        }
    }

    // MARK: tools

    @Test("tool.start appends a running tool; repeated start updates it")
    func toolStartUpdates() {
        let transcript = run([
            .messageStart(turnID: "t"),
            .toolStart(ToolStart(toolID: "a", name: "terminal", context: nil, args: nil)),
            .toolStart(ToolStart(toolID: "a", name: "terminal", context: "echo hi", args: .object(["command": .string("echo hi")]))),
        ])
        #expect(transcript.items.count == 1)
        guard case let .tool(item) = transcript.items[0] else { return fail("tool expected") }
        #expect(item.status == .running)
        #expect(item.context == "echo hi")
        #expect(item.startedAt == base.addingTimeInterval(1))
    }

    @Test("tool.complete status table", arguments: [
        (JSONValue.object(["output": .string("ok"), "exit_code": .number(0), "error": .null]), ToolActivity.Status.succeeded),
        (.object(["exit_code": .number(1)]), .failed),
        (.object(["error": .string("boom")]), .failed),
        (.object(["error": .string("")]), .succeeded),
        (.object(["success": .bool(false)]), .failed),
        (.object(["success": .bool(true), "error": .string("stale")]), .succeeded),
        (.string("Error: nope"), .failed),
        (.string("fine"), .succeeded),
        (.array([]), .succeeded),
    ])
    func toolCompleteStatus(result: JSONValue, expected: ToolActivity.Status) {
        let transcript = run([.messageStart(turnID: "t"), tool("a"), toolDone("a", result: result, duration: 2)])
        guard case let .tool(item) = transcript.items[0] else { return fail("tool expected") }
        #expect(item.status == expected)
        #expect(item.duration == 2)
        #expect(item.result == result)
    }

    @Test("tool.complete without a prior start appends the finished tool")
    func toolCompleteWithoutStart() {
        let transcript = run([.messageStart(turnID: "t"), toolDone("zz", result: .object(["success": .bool(true)]))])
        guard case let .tool(item) = transcript.items[0] else { return fail("tool expected") }
        #expect(item.id == "tool-zz")
        #expect(item.status == .succeeded)
    }

    @Test("tool.complete without a duration falls back to the measured time")
    func toolDurationFallback() {
        let transcript = run([.messageStart(turnID: "t"), tool("a"), toolDone("a", result: .object([:]), duration: nil)])
        guard case let .tool(item) = transcript.items[0] else { return fail("tool expected") }
        #expect(item.duration == 1)
    }

    // MARK: interruption, errors, stop

    @Test("complete(status: interrupted) adds a Stopped notice and fails running tools")
    func interrupted() {
        let transcript = run([.messageStart(turnID: "t"), tool("a"), complete("", status: .interrupted)])
        #expect(transcript.items.map(\.kindName) == ["tool", "notice"])
        guard case let .tool(item) = transcript.items[0], case let .notice(notice) = transcript.items[1] else {
            return fail("tool + notice expected")
        }
        #expect(item.status == .failed)
        #expect(notice.kind == .interrupted)
        #expect(notice.message == "Stopped")
        #expect(!transcript.isRunning)
    }

    @Test("complete(status: error) uses the error message for the notice")
    func completeError() {
        let transcript = run([.messageStart(turnID: "t"), complete("", status: .error, error: "quota exceeded")])
        guard case let .notice(notice)? = transcript.items.last else { return fail("notice expected") }
        #expect(notice.kind == .error)
        #expect(notice.message == "quota exceeded")
        #expect(!transcript.isRunning)
    }

    @Test("complete(status: error) with only text shows the text once, as the notice")
    func completeErrorTextOnly() {
        let transcript = run([.messageStart(turnID: "t"), complete("Provider unavailable", status: .error)])
        #expect(transcript.items.map(\.kindName) == ["notice"])
    }

    @Test("error event adds a notice and stops the turn")
    func errorEvent() {
        let transcript = run([.messageStart(turnID: "t"), delta("par"), tool("a"), .error(message: "socket closed")])
        #expect(!transcript.isRunning)
        guard case let .notice(notice)? = transcript.items.last else { return fail("notice expected") }
        #expect(notice.kind == .error)
        #expect(notice.message == "socket closed")
        guard case let .tool(item) = transcript.items[1] else { return fail("tool expected") }
        #expect(item.status == .failed)
        guard case let .assistant(message) = transcript.items[0] else { return fail("assistant expected") }
        #expect(!message.isStreaming)
    }

    @Test("session.info running:false ends a running turn; running:nil does not")
    func sessionInfo() {
        var transcript = run([.messageStart(turnID: "t"), tool("a")])
        transcript = run([.sessionInfo(model: "m", provider: "p", running: nil)], from: transcript, seq: 50)
        #expect(transcript.isRunning)
        transcript = run([.sessionInfo(model: "m", provider: "p", running: false)], from: transcript, seq: 60)
        #expect(!transcript.isRunning)
        guard case let .tool(item) = transcript.items[0] else { return fail("tool expected") }
        #expect(item.status == .failed)
    }

    @Test("setRunning(false) settles streaming output")
    func setRunningFalse() {
        var transcript = run([.messageStart(turnID: "t"), .reasoningDelta(text: "x")])
        transcript.setRunning(false, at: base.addingTimeInterval(10))
        guard case let .reasoning(block) = transcript.items[0] else { return fail("reasoning expected") }
        #expect(!block.isStreaming)
        #expect(block.duration == 9)
        #expect(!transcript.isRunning)
    }

    @Test("events without message.start (resumed mid-turn) begin a turn")
    func implicitTurn() {
        let transcript = run([delta("hel"), delta("lo")])
        #expect(transcript.isRunning)
        #expect(transcript.items.count == 1)
    }

    // MARK: sequencing

    @Test("events with seq <= last applied are ignored; nil seq always applies; replaceHistory resets the watermark")
    func sequencing() {
        var transcript = ChatTranscript()
        transcript.apply(GatewayEvent(sessionID: "s", seq: 10, kind: .messageStart(turnID: nil)), at: base)
        transcript.apply(GatewayEvent(sessionID: "s", seq: 11, kind: delta("a")), at: base)
        transcript.apply(GatewayEvent(sessionID: "s", seq: 11, kind: delta("DUP")), at: base)
        transcript.apply(GatewayEvent(sessionID: "s", seq: 5, kind: delta("OLD")), at: base)
        transcript.apply(GatewayEvent(sessionID: "s", seq: nil, kind: delta("b")), at: base)
        guard case let .assistant(message) = transcript.items[0] else { return fail("assistant expected") }
        #expect(message.text == "ab")

        transcript.replaceHistory([])
        transcript.apply(GatewayEvent(sessionID: "s", seq: 1, kind: .messageStart(turnID: nil)), at: base)
        transcript.apply(GatewayEvent(sessionID: "s", seq: 2, kind: delta("fresh")), at: base)
        #expect(transcript.items.count == 1)
    }

    // MARK: server requests

    private var approval: ServerRequest {
        .approval(ApprovalRequest(id: "srq-1", sessionID: "s", command: "rm x", description: "d", choices: [.once, .deny], toolName: nil))
    }

    private var clarify: ServerRequest {
        .clarify(ClarifyRequest(id: "srq-2", sessionID: "s", questions: []))
    }

    @Test("server request lifecycle: receive (deduped), resolve, cancel events")
    func serverRequests() {
        var transcript = ChatTranscript()
        transcript.receive(approval)
        transcript.receive(approval)
        transcript.receive(clarify)
        #expect(transcript.pendingRequests.map(\.id) == ["srq-1", "srq-2"])

        transcript.resolveRequest(id: "srq-1")
        #expect(transcript.pendingRequests.map(\.id) == ["srq-2"])

        transcript.receive(approval)
        transcript = run([.requestCancelled(requestID: "srq-2")], from: transcript)
        #expect(transcript.pendingRequests.map(\.id) == ["srq-1"])

        transcript.receive(clarify)
        transcript = run([.approvalCancelled(requestIDs: ["srq-1"])], from: transcript, seq: 5)
        #expect(transcript.pendingRequests.map(\.id) == ["srq-2"])

        transcript.receive(approval)
        transcript = run([.approvalCancelled(requestIDs: [])], from: transcript, seq: 9)
        #expect(transcript.pendingRequests.map(\.id) == ["srq-2"])   // empty list withdraws every approval, not clarify
    }

    // MARK: local messages

    @Test("local user messages: append, delivery updates, duplicate ids ignored")
    func localMessages() {
        var transcript = ChatTranscript()
        let attachment = MessageAttachment(kind: .image, path: "/tmp/a.png", name: "a.png", localPreview: Data([1]))
        transcript.appendLocalUserMessage(id: "local-1", text: "hi", attachments: [attachment], at: base)
        transcript.appendLocalUserMessage(id: "local-1", text: "again", attachments: [], at: base)
        #expect(transcript.items.count == 1)
        guard case let .user(message) = transcript.items[0] else { return fail("user expected") }
        #expect(message.delivery == .sending)
        #expect(message.timestamp == base)
        #expect(message.attachments == [attachment])

        transcript.updateDelivery(of: "local-1", to: .queued)
        transcript.updateDelivery(of: "missing", to: .sent)
        guard case let .user(queued) = transcript.items[0] else { return fail("user expected") }
        #expect(queued.delivery == .queued)
    }

    @Test("replaceHistory keeps sending / failed / queued local messages at the end and drops sent ones")
    func replaceKeepsPending() {
        var transcript = ChatTranscript(history: [RawMessage(rowID: 1, role: .user, content: "old")])
        transcript.appendLocalUserMessage(id: "l-sending", text: "a", attachments: [], at: base)
        transcript.appendLocalUserMessage(id: "l-failed", text: "b", attachments: [], at: base)
        transcript.appendLocalUserMessage(id: "l-queued", text: "c", attachments: [], at: base)
        transcript.appendLocalUserMessage(id: "l-sent", text: "d", attachments: [], at: base)
        transcript.updateDelivery(of: "l-failed", to: .failed("offline"))
        transcript.updateDelivery(of: "l-queued", to: .queued)
        transcript.updateDelivery(of: "l-sent", to: .sent)

        transcript.replaceHistory([
            RawMessage(rowID: 1, role: .user, content: "old"),
            RawMessage(rowID: 2, role: .assistant, content: "reply"),
        ])
        #expect(transcript.items.map(\.id) == ["row-1", "row-2", "l-sending", "l-failed", "l-queued"])
    }

    @Test("replaceHistory leaves turn state alone but starts a fresh bookkeeping for later events")
    func replaceMidTurn() {
        var transcript = run([.messageStart(turnID: "t"), delta("partial")])
        transcript.replaceHistory([RawMessage(rowID: 1, role: .user, content: "q")])
        #expect(transcript.isRunning)
        transcript = run([delta("next")], from: transcript, seq: 1)
        #expect(transcript.items.map(\.kindName) == ["user", "assistant"])
    }
}
