import Foundation
import HermesCore
import Testing
@testable import HermesChat

/// Server idempotence, late frames, id stability and other review findings.
@Suite("ChatTranscript – robustness")
struct ChatTranscriptRobustnessTests {
    private let base = Date(timeIntervalSince1970: 4_000_000)

    private func event(_ kind: GatewayEvent.Kind, seq: Int? = nil, offset: Int? = nil) -> GatewayEvent {
        GatewayEvent(sessionID: "s", seq: seq, kind: kind, offset: offset)
    }

    private func delta(_ text: String, segment: Int = 0, offset: Int?, turn: String = "t1") -> GatewayEvent {
        event(.messageDelta(text: text, segment: segment, turnID: turn), offset: offset)
    }

    private func apply(_ transcript: inout ChatTranscript, _ events: [GatewayEvent]) {
        for (index, item) in events.enumerated() {
            transcript.apply(item, at: base.addingTimeInterval(Double(index)))
        }
    }

    private func assistantTexts(_ transcript: ChatTranscript) -> [String] {
        transcript.items.compactMap { item in
            if case let .assistant(message) = item { return message.text }
            return nil
        }
    }

    private func complete(_ text: String, rowID: Int? = nil, reasoning: String? = nil) -> GatewayEvent {
        event(.messageComplete(MessageCompletion(text: text, status: .complete, reasoning: reasoning, finalAssistantRowID: rowID)))
    }

    // MARK: dangling tools (#4)

    @Test("a dangling tool call at the tail of history is settled as failed by setRunning(false)")
    func danglingToolSettles() {
        var transcript = ChatTranscript(history: [
            RawMessage(rowID: 1, role: .user, content: "go"),
            RawMessage(
                rowID: 2, role: .assistant, content: "",
                toolCalls: [RawToolCall(id: "c", name: "terminal", arguments: #"{"command":"sleep 99"}"#)]
            ),
        ])
        guard case let .tool(before) = transcript.items[1] else { return fail("tool expected") }
        #expect(before.status == .running)
        #expect(!transcript.isRunning)

        transcript.setRunning(false, at: base)
        guard case let .tool(after) = transcript.items[1] else { return fail("tool expected") }
        #expect(after.status == .failed)
        #expect(ToolPresentation.describe(after).title == "Ran sleep 99 failed")
    }

    // MARK: re-sent deltas (#5)

    @Test("re-sent deltas are applied once, by (turn, segment, offset)")
    func offsetDedupe() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("Hello", offset: 0),
            delta(" world", offset: 5),
            delta(" world", offset: 5),          // identical re-send
            delta("lo wor", offset: 3),          // fully covered re-send
            delta("world!!", offset: 6),         // overlaps; only "!!" is new
        ])
        #expect(assistantTexts(transcript) == ["Hello world!!"])
    }

    @Test("offsets count UTF-16 units: a re-sent astral character is not split")
    func offsetSurrogates() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("a😀", offset: 0),             // 3 UTF-16 units
            delta("a😀b", offset: 0),            // re-send with one new character
        ])
        #expect(assistantTexts(transcript) == ["a😀b"])
    }

    @Test("a new segment restarts offsets at 0")
    func offsetPerSegment() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("one", segment: 0, offset: 0),
            delta("two", segment: 1, offset: 0),
        ])
        #expect(assistantTexts(transcript) == ["one", "two"])
    }

    @Test("message.start of the same turn id again does not reset the turn")
    func repeatedStart() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("A", offset: 0),
            event(.messageStart(turnID: "t1")),
            delta("A", offset: 0),
            delta("B", offset: 1),
        ])
        #expect(assistantTexts(transcript) == ["AB"])
        #expect(transcript.items.count == 1)
    }

    // MARK: cumulative completion (#6)

    @Test("single-segment turn across tools: completion repeating earlier text is merged, not duplicated")
    func cumulativeCompletion() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("Checking the file.", offset: 0),
            event(.toolStart(ToolStart(toolID: "a", name: "read_file", context: "x", args: nil))),
            event(.toolComplete(ToolCompletion(toolID: "a", name: "read_file", result: .object([:])))),
            delta("\n\nAll good", offset: 18),
            complete("Checking the file.\n\nAll good"),
        ])
        #expect(assistantTexts(transcript) == ["Checking the file.", "All good"])
    }

    @Test("cumulative completion when nothing was streamed after the tool appends only the remainder")
    func cumulativeNoTail() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("Checking.", offset: 0),
            event(.toolStart(ToolStart(toolID: "a", name: "terminal", context: nil, args: nil))),
            event(.toolComplete(ToolCompletion(toolID: "a", name: "terminal", result: .object([:])))),
            complete("Checking.\n\nDone."),
        ])
        #expect(assistantTexts(transcript) == ["Checking.", "Done."])
    }

    @Test("a final text that merely differs from earlier commentary is untouched")
    func nonCumulativeCompletion() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("Let me look.", offset: 0),
            event(.toolStart(ToolStart(toolID: "a", name: "terminal", context: nil, args: nil))),
            event(.toolComplete(ToolCompletion(toolID: "a", name: "terminal", result: .object([:])))),
            complete("It works."),
        ])
        #expect(assistantTexts(transcript) == ["Let me look.", "It works."])
    }

    // MARK: late frames (#9)

    @Test("frames after message.complete neither reopen the turn nor add content")
    func lateFrames() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            delta("Hi", offset: 0),
            complete("Hi there", rowID: 9),
        ])
        let settled = transcript
        apply(&transcript, [
            event(.messageInterim(text: "Hi there")),
            event(.toolStart(ToolStart(toolID: "z", name: "terminal", context: nil, args: nil))),
            event(.reasoningDelta(text: "late")),
            delta("again", offset: 2),
            event(.messageStart(turnID: "t1")),   // redelivered start of the finished turn
            complete("Hi there", rowID: 9),        // duplicate completion
        ])
        #expect(transcript == settled)
        #expect(!transcript.isRunning)
    }

    @Test("a new message.start or setRunning(true) re-enables content after completion")
    func resumesAfterSettle() {
        var transcript = ChatTranscript()
        apply(&transcript, [event(.messageStart(turnID: "t1")), delta("a", offset: 0), complete("a")])
        apply(&transcript, [event(.messageStart(turnID: "t2")), delta("b", offset: 0)])
        #expect(transcript.isRunning)
        #expect(assistantTexts(transcript) == ["a", "b"])

        var steered = ChatTranscript()
        apply(&steered, [event(.messageStart(turnID: "t1")), complete("done")])
        steered.setRunning(true, at: base)
        apply(&steered, [delta("mid-turn", offset: nil, turn: "t9")])
        #expect(assistantTexts(steered).last == "mid-turn")
    }

    @Test("a redelivered interim inside the turn does not duplicate")
    func duplicateInterim() {
        var transcript = ChatTranscript()
        apply(&transcript, [
            event(.messageStart(turnID: "t1")),
            event(.messageInterim(text: "Checking logs")),
            event(.messageInterim(text: "Checking logs")),
        ])
        #expect(assistantTexts(transcript) == ["Checking logs"])
    }

    // MARK: approval.cancelled ids (#8)

    @Test("approval.cancelled matches the approval queue id, not only the srq id")
    func approvalCancelledByQueueID() {
        var transcript = ChatTranscript()
        transcript.receive(.approval(ApprovalRequest(
            id: "srq-1", sessionID: "s", command: "rm", description: "", choices: [.once, .deny], toolName: nil, approvalRequestID: "q-7"
        )))
        transcript.receive(.approval(ApprovalRequest(
            id: "srq-2", sessionID: "s", command: "ls", description: "", choices: [.once], toolName: nil, approvalRequestID: "q-8"
        )))
        transcript.receive(.clarify(ClarifyRequest(id: "srq-3", sessionID: "s", questions: [])))
        transcript.apply(event(.approvalCancelled(requestIDs: ["q-7"])), at: base)
        #expect(transcript.pendingRequests.map(\.id) == ["srq-2", "srq-3"])
    }

    @Test("replacePendingRequests installs the server's open requests and drops stale cards")
    func replacePending() {
        var transcript = ChatTranscript()
        transcript.receive(.clarify(ClarifyRequest(id: "old", sessionID: "s", questions: [])))
        let fresh = ServerRequest.clarify(ClarifyRequest(id: "new", sessionID: "s", questions: []))
        transcript.replacePendingRequests([fresh, fresh])
        #expect(transcript.pendingRequests == [fresh])
    }

    // MARK: replaceHistory duplicates (#10)

    @Test("replaceHistory drops pending local messages the fetched rows already contain")
    func replaceDropsPersistedLocal() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "l1", text: "hello", attachments: [], at: base)
        transcript.appendLocalUserMessage(id: "l2", text: "hello", attachments: [], at: base)   // same text, second send
        transcript.appendLocalUserMessage(id: "l3", text: "other", attachments: [], at: base)
        transcript.updateDelivery(of: "l1", to: .queued)

        transcript.replaceHistory([
            RawMessage(rowID: 4, role: .user, content: "hello", timestamp: base.addingTimeInterval(1)),
            RawMessage(rowID: 1, role: .user, content: "other", timestamp: base.addingTimeInterval(-3600)),   // older: not ours
        ])
        // One persisted "hello" consumes one local "hello"; the old "other" row does not match l3.
        #expect(transcript.items.map(\.id) == ["row-4", "row-1", "l2", "l3"])
    }

    // MARK: id stability

    @Test("the final live bubble and its reasoning take the ids history will use")
    func finalBubbleRekey() throws {
        var transcript = ChatTranscript()
        transcript.setRunning(true, at: base)
        var tick = 0.0
        for frame in try Fixture.frames("turn-with-tool.jsonl") {
            guard case let .event(live) = frame, live.sessionID == "584ae0d9" else { continue }
            tick += 1
            transcript.apply(live, at: base.addingTimeInterval(tick))
        }
        let liveIDs = transcript.items.map(\.id)
        #expect(liveIDs == ["tool-call_ZV69yqlB0VzqJDgZ0eRf8Vtz", "row-14-reasoning", "row-14"])

        let history = ChatTranscript(history: try Fixture.rawMessages())
        let historyIDs = Set(history.items.map(\.id))
        #expect(Set(liveIDs).isSubset(of: historyIDs))
    }

    @Test("streaming text is appended in place: 5k deltas into a long transcript stay linear")
    func appendPerformanceShape() {
        var transcript = ChatTranscript(history: (0..<2000).map {
            RawMessage(rowID: $0, role: $0.isMultiple(of: 2) ? .user : .assistant, content: "message \($0)")
        })
        apply(&transcript, [event(.messageStart(turnID: "t1"))])
        var expected = ""
        for index in 0..<5000 {
            transcript.apply(delta("x", offset: index), at: base)
            expected += "x"
        }
        #expect(assistantTexts(transcript).last == expected)
    }
}
