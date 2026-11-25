import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// "Response stopped": the line under the reply of a turn the user stopped (Desktop's; the gateway stores it with the reply as
/// `display_metadata.interrupted`). It belongs to that reply, so it stays under it however many messages come after, comes back
/// on every reload and from the saved copy, goes with the reply when the turn is rewound, and is never a second line or a line
/// at the end of the chat.
@MainActor
@Suite("Chat – a stopped reply")
struct StoppedReplyTests {
    private func stoppedHistory() -> [RawMessage] {
        Fixture.history() + [
            RawMessage(rowID: 3, role: .user, content: "tell me a story", timestamp: Date(timeIntervalSince1970: 3)),
            RawMessage(rowID: 4, role: .assistant, content: "Once upon", timestamp: Date(timeIntervalSince1970: 4), interrupted: true),
        ]
    }

    private func harness(history: [RawMessage] = Fixture.history()) async -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: history)
        await harness.start()
        return harness
    }

    /// What the reader sees, in order (the action rows come and go with the newest turn and are left out).
    private func shape(_ rows: [ChatRow]) -> [String] {
        rows.compactMap { row -> String? in
            switch row {
            case let .user(message): "user:\(message.text)"
            case let .assistant(message): "assistant:\(message.text)"
            case .stopped: "stopped"
            case .notice: "notice"
            case .turn: nil
            default: "other"
            }
        }
    }

    private func stoppedCount(_ h: ChatHarness) -> Int {
        shape(h.model.rows).filter { $0 == "stopped" }.count
    }

    /// A turn of this device: the message, the reply streaming up to `partial`, and the end the gateway reports.
    private func turn(
        _ h: ChatHarness, text: String, id: String, partial: String, end: MessageCompletion.Status, finalText: String? = nil
    ) async {
        h.model.composer.draft = text
        h.model.send()
        #expect(await h.waitForCall("submit(rt-s1,\(text))"))
        h.emit(.messageStart(turnID: id), runtimeID: "rt-s1")
        h.emit(.messageDelta(text: partial, segment: 0, turnID: id), runtimeID: "rt-s1")
        #expect(await eventually { h.model.transcript.assistantTexts.last == partial })
        if end == .interrupted {
            h.model.stop()
            #expect(await h.waitForCall("interrupt(rt-s1)"))
        }
        h.emit(.messageComplete(MessageCompletion(text: finalText ?? partial, status: end)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
    }

    // MARK: Stop, then the next message

    @Test("Stop, then the next message: the line stays under the stopped reply, once, and the next reply has none")
    func stopThenSend() async {
        let h = await harness()
        defer { h.stop() }
        await turn(h, text: "tell me a story", id: "t1", partial: "Once upon", end: .interrupted, finalText: "Once upon a")
        #expect(shape(h.model.rows) == [
            "user:List two fruits", "assistant:Apple and pear.", "user:tell me a story", "assistant:Once upon a", "stopped",
        ])
        let kinds = h.model.rows.map { row -> String in
            switch row {
            case .stopped: "stopped"
            case .turn: "turn"
            case .assistant: "assistant"
            default: "other"
            }
        }
        #expect(kinds.suffix(3) == ["assistant", "stopped", "turn"], "the line is under the reply, above its actions")

        await turn(h, text: "go on", id: "t2", partial: "Sure.", end: .complete)
        #expect(shape(h.model.rows) == [
            "user:List two fruits", "assistant:Apple and pear.", "user:tell me a story", "assistant:Once upon a", "stopped",
            "user:go on", "assistant:Sure.",
        ])
    }

    @Test("a turn stopped before it wrote anything leaves no line, and none on the reply before it")
    func stopBeforeAnyReply() async {
        let h = await harness()
        defer { h.stop() }
        h.model.composer.draft = "think hard"
        h.model.send()
        #expect(await h.waitForCall("submit(rt-s1,think hard)"))
        h.emit(.messageStart(turnID: "t1"), runtimeID: "rt-s1")
        #expect(await eventually { h.model.isRunning })
        h.model.stop()
        h.emit(.messageComplete(MessageCompletion(text: "", status: .interrupted)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
        #expect(shape(h.model.rows) == ["user:List two fruits", "assistant:Apple and pear.", "user:think hard"])
    }

    // MARK: Queue

    @Test("Stop with a message in the queue: the line is under the stopped reply, before the queued message that runs next")
    func stopWithQueue() async {
        let h = await harness()
        defer { h.stop() }
        h.model.composer.draft = "tell me a story"
        h.model.send()
        #expect(await h.waitForCall("submit(rt-s1,tell me a story)"))
        h.emit(.messageStart(turnID: "t1"), runtimeID: "rt-s1")
        h.emit(.messageDelta(text: "Once upon", segment: 0, turnID: "t1"), runtimeID: "rt-s1")
        #expect(await eventually { h.model.transcript.assistantTexts.last == "Once upon" })
        h.model.composer.draft = "later"
        h.model.queueDraft()
        h.model.stop()
        h.emit(.messageComplete(MessageCompletion(text: "Once upon a", status: .interrupted)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
        #expect(stoppedCount(h) == 1)

        h.model.resumeQueue()
        #expect(await h.waitForCall("submit(rt-s1,later)"))
        h.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        h.emit(.messageDelta(text: "Sure.", segment: 0, turnID: "t2"), runtimeID: "rt-s1")
        h.emit(.messageComplete(MessageCompletion(text: "Sure.", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning && h.model.transcript.assistantTexts.last == "Sure." })
        #expect(shape(h.model.rows).suffix(4) == ["assistant:Once upon a", "stopped", "user:later", "assistant:Sure."])
        #expect(stoppedCount(h) == 1)
    }

    // MARK: Regenerate, edit & resend

    @Test("Regenerate of a stopped reply takes the line with it: the new reply has none")
    func regenerateStopped() async {
        let h = await harness(history: stoppedHistory())
        defer { h.stop() }
        #expect(stoppedCount(h) == 1)
        h.model.requestRegenerate(fromItem: "row-4")
        #expect(await h.waitForCall("rewind("))
        #expect(await eventually { h.model.transcript.assistantTexts == ["Apple and pear."] })
        #expect(stoppedCount(h) == 0)

        h.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        h.emit(.messageDelta(text: "A whole story.", segment: 0, turnID: "t2"), runtimeID: "rt-s1")
        h.emit(.messageComplete(MessageCompletion(text: "A whole story.", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning && h.model.transcript.assistantTexts.last == "A whole story." })
        #expect(stoppedCount(h) == 0)
    }

    @Test("Edit & Resend before a stopped reply drops it with its line")
    func editResendStopped() async {
        let h = await harness(history: stoppedHistory())
        defer { h.stop() }
        h.model.beginEdit(itemID: "row-3")
        #expect(await eventually { h.model.controls.editing?.rowID == 3 })
        h.model.composer.draft = "tell me a poem"
        h.model.send()
        #expect(await h.waitForCall("rewind("))
        #expect(await eventually { h.model.transcript.userTexts.last == "tell me a poem" })
        #expect(h.model.transcript.assistantTexts == ["Apple and pear."])
        #expect(stoppedCount(h) == 0)
    }

    // MARK: Reopen, relaunch, another client

    @Test("Reopening the chat shows the line once, under the reply the server stored it with")
    func reopen() async {
        let h = await harness(history: stoppedHistory() + [
            RawMessage(rowID: 5, role: .user, content: "go on", timestamp: Date(timeIntervalSince1970: 5)),
            RawMessage(rowID: 6, role: .assistant, content: "Sure.", timestamp: Date(timeIntervalSince1970: 6)),
        ])
        defer { h.stop() }
        let rows = shape(h.model.rows)
        #expect(rows.suffix(5) == ["user:tell me a story", "assistant:Once upon", "stopped", "user:go on", "assistant:Sure."])
        #expect(h.model.rows.contains { if case .stopped("row-4") = $0 { true } else { false } })

        // Reading the history again changes nothing: still one line.
        await h.model.reloadHistory()
        #expect(shape(h.model.rows) == rows)
    }

    @Test("A chat opened from its saved copy shows the line in the first frame, and the server's history keeps it")
    func relaunchFromCache() async {
        let rows = stoppedHistory()
        let h = ChatHarness(target: .session(Fixture.summary()), history: rows, cached: rows)
        h.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        h.begin()
        defer { h.stop() }
        #expect(await eventually { h.model.composer.isReconnecting })
        #expect(stoppedCount(h) == 1, "there in the first frame")

        h.gateway.setConnectionState(.connected)
        #expect(await eventually { h.model.connection == .connected && h.model.phase == .ready })
        #expect(stoppedCount(h) == 1)
    }

    @Test("Another client sends the next message: the line stays under its reply, and the new turn's reply has none")
    func anotherClientSendsNext() async {
        let h = await harness(history: stoppedHistory())
        defer { h.stop() }
        let message = RawMessage(rowID: 5, role: .user, content: "from my laptop", timestamp: Date(timeIntervalSince1970: 5))
        h.dashboard.update { $0.recentMessagesResult = .success(stoppedHistory() + [message]) }
        h.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        h.emit(.messageDelta(text: "Sure.", segment: 0, turnID: "t2"), runtimeID: "rt-s1")
        #expect(await eventually { h.model.transcript.userTexts.last == "from my laptop" })
        h.emit(.messageComplete(MessageCompletion(text: "Sure.", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
        #expect(shape(h.model.rows).suffix(4) == ["assistant:Once upon", "stopped", "user:from my laptop", "assistant:Sure."])
        #expect(stoppedCount(h) == 1)
    }
}
