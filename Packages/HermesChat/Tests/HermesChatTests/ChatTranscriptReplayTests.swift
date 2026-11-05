import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

/// Replays real captured turns through the reducer.
@Suite("ChatTranscript – replay of captured turns")
struct ChatTranscriptReplayTests {
    private let base = Date(timeIntervalSince1970: 2_000_000)

    private func replay(_ fixture: String, session: String = "584ae0d9", prompt: String) throws -> (ChatTranscript, [GatewayEvent]) {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: prompt, attachments: [], at: base)
        transcript.updateDelivery(of: "local-1", to: .sent)
        transcript.setRunning(true, at: base)
        var events: [GatewayEvent] = []
        var tick = 0.0
        for frame in try Fixture.frames(fixture) {
            guard case let .event(event) = frame, event.sessionID == session else { continue }
            tick += 1
            events.append(event)
            transcript.apply(event, at: base.addingTimeInterval(tick))
        }
        return (transcript, events)
    }

    private func completion(in events: [GatewayEvent]) throws -> MessageCompletion {
        try #require(events.compactMap { event -> MessageCompletion? in
            if case let .messageComplete(completion) = event.kind { return completion }
            return nil
        }.first)
    }

    @Test("turn-with-tool: tool → reasoning → assistant, no duplicated reasoning")
    func toolTurn() throws {
        let (transcript, events) = try replay("turn-with-tool.jsonl", prompt: "describe")
        let final = try completion(in: events)

        #expect(!transcript.isRunning)
        #expect(transcript.statusText == nil)
        #expect(transcript.turnStartedAt == nil)
        #expect(transcript.pendingRequests.isEmpty)

        let kinds = transcript.items.map(\.kindName)
        #expect(kinds == ["user", "tool", "reasoning", "assistant"])

        guard case let .tool(tool) = transcript.items[1] else { return fail("tool expected") }
        #expect(tool.id == "tool-call_ZV69yqlB0VzqJDgZ0eRf8Vtz")
        #expect(tool.name == "vision_analyze")
        #expect(tool.status == .succeeded)
        #expect(tool.duration == 5.066569089889526)
        #expect(tool.result?["success"]?.boolValue == true)
        #expect(tool.arguments?["question"]?.stringValue == "Describe the image in exactly 5 words.")

        guard case let .reasoning(reasoning) = transcript.items[2] else { return fail("reasoning expected") }
        let streamed = events.compactMap { event -> String? in
            if case let .reasoningDelta(text) = event.kind { return text }
            return nil
        }.joined()
        #expect(reasoning.text == streamed)
        #expect(reasoning.text == final.reasoning)
        #expect(!reasoning.isStreaming)
        #expect(reasoning.duration != nil)

        guard case let .assistant(assistant) = transcript.items[3] else { return fail("assistant expected") }
        #expect(assistant.text == final.text)
        #expect(!assistant.isStreaming)
        #expect(Set(transcript.items.map(\.id)).count == transcript.items.count)
    }

    @Test("turn-with-approval fixture: terminal tool with exit 0 and null error succeeds")
    func terminalTurn() throws {
        let (transcript, events) = try replay("turn-with-approval.jsonl", prompt: "rm")
        let final = try completion(in: events)
        #expect(final.text == "Completed; the command produced no output.")
        #expect(transcript.items.map(\.kindName) == ["user", "tool", "reasoning", "assistant"])
        guard case let .tool(tool) = transcript.items[1] else { return fail("tool expected") }
        #expect(tool.name == "terminal")
        #expect(tool.context == "rm -rf /tmp/hermes-ios-probe-empty-dir")
        #expect(tool.status == .succeeded)
        #expect(tool.duration == 1.758636236190796)
        guard case let .assistant(assistant) = transcript.items[3] else { return fail("assistant expected") }
        #expect(assistant.text == final.text)
        #expect(!transcript.isRunning)
    }

    @Test("mid-turn snapshot: status line, running tool, streaming assistant")
    func midTurn() throws {
        var transcript = ChatTranscript()
        transcript.setRunning(true, at: base)
        var tick = 0.0
        var snapshots: [(seq: Int, transcript: ChatTranscript)] = []
        for frame in try Fixture.frames("turn-with-tool.jsonl") {
            guard case let .event(event) = frame, event.sessionID == "584ae0d9", let seq = event.seq else { continue }
            tick += 1
            transcript.apply(event, at: base.addingTimeInterval(tick))
            snapshots.append((seq, transcript))
        }
        let afterThinking = try #require(snapshots.first { $0.seq == 124 }).transcript
        #expect(afterThinking.statusText == "(°ロ°) brainstorming...")
        #expect(afterThinking.items.isEmpty)

        let generating = try #require(snapshots.first { $0.seq == 126 }).transcript
        #expect(generating.statusText == "Analyzing vision_analyze…")

        let running = try #require(snapshots.first { $0.seq == 128 }).transcript
        #expect(running.statusText == nil)
        guard case let .tool(tool)? = running.items.last else { return fail("tool expected") }
        #expect(tool.status == .running)

        let streaming = try #require(snapshots.first { $0.seq == 223 }).transcript
        guard case let .assistant(message)? = streaming.items.last else { return fail("assistant expected") }
        #expect(message.isStreaming)
        #expect(message.text == "A blank white document")
        guard case let .reasoning(block) = streaming.items[1] else { return fail("reasoning expected") }
        #expect(!block.isStreaming)   // closed by the first message delta
        #expect(block.duration != nil)
    }
}

extension TranscriptItem {
    var kindName: String {
        switch self {
        case .user: "user"
        case .reasoning: "reasoning"
        case .tool: "tool"
        case .assistant: "assistant"
        case .notice: "notice"
        }
    }
}
