import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

/// What chat control adds to the reducer (mid-turn corrections, rewinds, queued rows), the skill projection and the
/// pure models of `ChatControl.swift`.
@Suite("Chat control – reducer and models")
struct ChatControlReducerTests {
    private let base = Date(timeIntervalSince1970: 4_000_000)

    private func apply(_ transcript: inout ChatTranscript, _ kinds: [GatewayEvent.Kind], seq: Int = 1) {
        for (offset, kind) in kinds.enumerated() {
            transcript.apply(GatewayEvent(sessionID: "s", seq: seq + offset, kind: kind), at: base.addingTimeInterval(Double(offset)))
        }
    }

    private func delta(_ text: String) -> GatewayEvent.Kind {
        .messageDelta(text: text, segment: 0, turnID: "t")
    }

    @Test("a redirect seals what was streamed, stands after it, and the rest streams below it")
    func redirect() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "slow one", attachments: [], at: base)
        transcript.updateDelivery(of: "local-1", to: .sent)
        transcript.setRunning(true, at: base)
        apply(&transcript, [.messageStart(turnID: "t"), delta("Slow reply: w1 w2 w3 ")])

        transcript.appendLocalUserMessage(id: "local-2", text: "actually say hi", attachments: [], at: base.addingTimeInterval(3))
        transcript.acceptMidTurnMessage(id: "local-2", as: .redirected, at: base.addingTimeInterval(3))
        apply(&transcript, [delta("\n\nHi!")], seed: 10)
        apply(&transcript, [.messageComplete(MessageCompletion(text: "Hi!", status: .complete))], seed: 11)

        let kinds = transcript.items.map { item -> String in
            switch item {
            case let .user(message): "user:\(message.text):\(message.delivery)"
            case let .assistant(message): "assistant:\(message.text):\(message.isStreaming)"
            default: "other"
            }
        }
        #expect(kinds == [
            "user:slow one:sent", "assistant:Slow reply: w1 w2 w3 :false",
            "user:actually say hi:redirected", "assistant:Hi!:false",
        ])
    }

    @Test("a message accepted after the turn already streamed more moves behind that output")
    func acceptedLateMovesToTheEnd() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "go", attachments: [], at: base)
        transcript.appendLocalUserMessage(id: "local-2", text: "also", attachments: [], at: base)
        transcript.setRunning(true, at: base)
        apply(&transcript, [.messageStart(turnID: "t"), delta("working ")])
        transcript.acceptMidTurnMessage(id: "local-2", as: .steered, at: base.addingTimeInterval(2))
        #expect(transcript.items.map(\.id).last == "local-2")
        guard case let .user(message) = transcript.items.last else { return fail("user expected") }
        #expect(message.delivery == .steered)
        #expect(transcript.isRunning)
    }

    @Test("a steer keeps the running tool running and its row is updated by id when it finishes")
    func steerKeepsTools() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "sleep", attachments: [], at: base)
        transcript.setRunning(true, at: base)
        apply(&transcript, [
            .messageStart(turnID: "t"),
            .toolStart(ToolStart(toolID: "call_1", name: "terminal", context: "sleep 8", args: nil)),
        ])
        transcript.appendLocalUserMessage(id: "local-2", text: "mention bananas", attachments: [], at: base)
        transcript.acceptMidTurnMessage(id: "local-2", as: .steered, at: base)
        apply(&transcript, [
            .toolComplete(ToolCompletion(toolID: "call_1", name: "terminal", result: .object(["exit_code": .number(0)]))),
            .messageComplete(MessageCompletion(text: "Done", status: .complete)),
        ], seed: 20)
        let ids = transcript.items.map(\.id)
        #expect(ids.first == "local-1")
        #expect(ids.contains("tool-call_1") && ids.contains("local-2"))
        guard case let .tool(tool) = transcript.items.first(where: { $0.id == "tool-call_1" }) else { return fail("tool expected") }
        #expect(tool.status == .succeeded)
        #expect(ids.firstIndex(of: "tool-call_1")! < ids.firstIndex(of: "local-2")!)
        #expect(ids.last != "local-2", "the final reply stands after the steered message")
    }

    // MARK: Queue

    @Test("server-queued messages are sent once the next turn starts")
    func queuedBecomeSent() {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "first", attachments: [], at: base)
        transcript.setRunning(true, at: base)
        apply(&transcript, [.messageStart(turnID: "t1")])
        transcript.appendLocalUserMessage(id: "local-2", text: "queued", attachments: [], at: base)
        transcript.updateDelivery(of: "local-2", to: .queued)
        apply(&transcript, [.messageComplete(MessageCompletion(text: "ok", status: .complete))], seed: 5)
        guard case let .user(stillQueued) = transcript.items.first(where: { $0.id == "local-2" }) else { return fail("user expected") }
        #expect(stillQueued.delivery == .queued)
        apply(&transcript, [.messageStart(turnID: "t2")], seed: 8)
        guard case let .user(consumed) = transcript.items.first(where: { $0.id == "local-2" }) else { return fail("user expected") }
        #expect(consumed.delivery == .sent)
    }

    @Test("a repeated start of the same turn does not clear a queued message")
    func sameTurnStartKeepsQueued() {
        var transcript = ChatTranscript()
        transcript.setRunning(true, at: base)
        apply(&transcript, [.messageStart(turnID: "t1")])
        transcript.appendLocalUserMessage(id: "local-2", text: "queued", attachments: [], at: base)
        transcript.updateDelivery(of: "local-2", to: .queued)
        apply(&transcript, [.messageStart(turnID: "t1")], seed: 4)
        guard case let .user(message) = transcript.items.first(where: { $0.id == "local-2" }) else { return fail("user expected") }
        #expect(message.delivery == .queued)
    }

    // MARK: Rewind

    @Test("truncate drops the message and everything after it and settles the turn bookkeeping")
    func truncate() {
        var transcript = ChatTranscript(history: [
            RawMessage(rowID: 1, role: .user, content: "one"), RawMessage(rowID: 2, role: .assistant, content: "pong one"),
            RawMessage(rowID: 3, role: .user, content: "two"), RawMessage(rowID: 4, role: .assistant, content: "pong two"),
        ])
        let dropped = transcript.truncate(fromItem: "row-3")
        #expect(dropped == 2)
        #expect(transcript.items.map(\.id) == ["row-1", "row-2"])
        #expect(transcript.truncate(fromItem: "missing") == 0)
        transcript.removeItem(id: "row-2")
        #expect(transcript.items.map(\.id) == ["row-1"])
    }

    // MARK: Skill invocations

    @Test("a stored skill scaffold shows as the invocation the user typed")
    func skillProjection() {
        let body = "[IMPORTANT: The user has invoked the \"apple-notes\" skill, indicating they want you to follow its instructions. "
            + "The full skill content is loaded below.]\n\n---\nname: apple-notes\n---\n# Apple Notes\n\n"
            + "[Runtime note: x]\n\nThe user has provided the following instruction alongside the skill invocation: list my  notes\n"
        #expect(SkillInvocation.text(from: body) == "/apple-notes list my notes")
        let bare = "[IMPORTANT: The user has invoked the \"work\" skill, indicating they want you to follow its instructions. "
            + "The full skill content is loaded below.]\n\nbody"
        #expect(UserContentParser.parse(bare).text == "/work")
        #expect(SkillInvocation.text(from: "[IMPORTANT: read the docs]") == nil)
        #expect(SkillInvocation.text(from: "just a normal message") == nil)
    }

    @Test("a bundle shows its typed keys and the instruction")
    func bundleProjection() {
        let body = "[IMPORTANT: The user has invoked the \"/clean /work\" skill bundle, loading them in order.]\n\nstuff"
            + "\nUser instruction: ship it\n\n[Loaded as part of the bundle]\nbody"
        #expect(SkillInvocation.text(from: body) == "/clean /work ship it")
    }

    // MARK: Events carry usage

    @Test("usage rides session.info, session.usage and message.complete events")
    func usageOnEvents() throws {
        let info = try #require(GatewayEventDecoder.decode(params: JSONValue.parse(
            #"{"type":"session.info","session_id":"s","payload":{"model":"m","usage":{"model":"m","calls":2,"#
                + #""context_used":13059,"context_max":256000,"context_percent":5,"context_estimated":true}}}"#
        )!))
        #expect(info.usage?.contextUsed == 13059)
        #expect(info.usage?.meter?.tokensLabel == "~13K / 256K")
        let tick = try #require(GatewayEventDecoder.decode(params: JSONValue.parse(
            #"{"type":"session.usage","session_id":"s","payload":{"usage":{"calls":4,"total":10}}}"#
        )!))
        #expect(tick.usage?.calls == 4)
        #expect(tick.usage?.meter == nil)
        let done = try #require(GatewayEventDecoder.decode(params: JSONValue.parse(
            #"{"type":"message.complete","session_id":"s","payload":{"text":"x","status":"complete","usage":{"calls":1}}}"#
        )!))
        #expect(done.usage?.calls == 1)
        let delta = try #require(GatewayEventDecoder.decode(params: JSONValue.parse(
            #"{"type":"message.delta","session_id":"s","payload":{"text":"x"}}"#
        )!))
        #expect(delta.usage == nil)
    }

    // MARK: Meter math

    @Test("the meter labels compact numbers and marks estimates")
    func meterLabels() {
        #expect(ContextMeter.compact(950) == "950")
        #expect(ContextMeter.compact(9500) == "9.5K")
        #expect(ContextMeter.compact(10_000) == "10K")
        #expect(ContextMeter.compact(13_059) == "13K")
        #expect(ContextMeter.compact(256_000) == "256K")
        #expect(ContextMeter.compact(1_000_000) == "1M")
        #expect(ContextMeter.compact(1_250_000) == "1.3M")
        #expect(ContextMeter.compact(-5) == "0")
        #expect(ContextMeter(used: 13_059, max: 256_000, isEstimate: true).tokensLabel == "~13K / 256K")
        #expect(ContextMeter(used: 900, max: 200_000).tokensLabel == "900 / 200K")
    }

    @Test("the percentage is the server's when given, else computed and clamped; levels warn from 70 and 90")
    func meterPercent() {
        #expect(ContextMeter(used: 50, max: 200).percent == 25)
        #expect(ContextMeter(used: 50, max: 200, percent: 30).percent == 30)
        #expect(ContextMeter(used: 500, max: 200).percent == 100)
        #expect(ContextMeter(used: 500, max: 200).fraction == 1)
        #expect(ContextMeter(used: 0, max: 0).fraction == 0)
        #expect(ContextMeter(used: 69, max: 100).level == .normal)
        #expect(ContextMeter(used: 70, max: 100).level == .high)
        #expect(ContextMeter(used: 89, max: 100).level == .high)
        #expect(ContextMeter(used: 90, max: 100).level == .critical)
        #expect(ContextMeter(used: 5, max: 100).percentLabel == "5% full")
    }

    @Test("usage without a window has no meter; a zeroed breakdown has none either")
    func noMeter() {
        #expect(SessionUsage(calls: 3).meter == nil)
        #expect(SessionUsage(contextUsed: 5, contextMax: 0).meter == nil)
        #expect(ContextBreakdown(categories: [], contextUsed: 0, contextMax: 0, contextPercent: 0, isEstimate: false).meter == nil)
        #expect(SessionUsage(contextUsed: 10, contextMax: 100, contextPercent: 10).meter?.percent == 10)
    }

    // MARK: Slash outcome

    @Test("slash outcomes decode every directive and the plain output with its warning")
    func slashOutcomes() throws {
        func outcome(_ json: String) throws -> SlashOutcome? { SlashOutcome(json: try #require(JSONValue.parse(json))) }
        #expect(try outcome(#"{"output":"hi"}"#) == .output("hi"))
        #expect(try outcome(#"{"output":"hi","warning":"careful"}"#) == .output("hi\ncareful"))
        #expect(try outcome(#"{"type":"exec","output":"x"}"#) == .output("x"))
        #expect(try outcome(#"{"type":"plugin","output":"p"}"#) == .output("p"))
        #expect(try outcome(#"{"type":"alias","target":"new"}"#) == .alias(target: "new"))
        #expect(try outcome(#"{"type":"send","message":"m","notice":"n"}"#) == .send(message: "m", notice: "n"))
        #expect(try outcome(#"{"type":"prefill","message":"m"}"#) == .prefill(message: "m", notice: nil))
        #expect(try outcome(#"{"type":"skill","message":"body","name":"work","display":"/work x"}"#)
            == .skill(message: "body", display: "/work x", name: "work"))
        #expect(try outcome(#"{"type":"mystery"}"#) == nil)
        #expect(try outcome(#"{}"#) == nil)
    }

    @Test("busy modes parse the server word")
    func busyWords() {
        #expect(BusyInputMode(serverValue: "queue") == .queue)
        #expect(BusyInputMode(serverValue: " Steer ") == .steer)
        #expect(BusyInputMode(serverValue: nil) == .interrupt)
        #expect(BusyInputMode(serverValue: "other") == .interrupt)
    }
}

private extension ChatControlReducerTests {
    /// Applies kinds with sequence numbers starting at `seed`, so successive calls never repeat one.
    func apply(_ transcript: inout ChatTranscript, _ kinds: [GatewayEvent.Kind], seed: Int) {
        apply(&transcript, kinds, seq: seed)
    }
}
