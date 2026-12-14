import Foundation
import HermesCore
import Testing
@testable import HermesGateway

@Suite("GatewayFrame codec")
struct GatewayFrameTests {
    /// Event types the app has no typed case for (they decode to `.unknown`, which the reducer ignores).
    private static let untypedEventTypes: Set<String> = ["session.usage", "platforms.changed"]

    @Test("every captured line decodes; only deliberately untyped event types are .unknown",
          arguments: ["turn-with-tool.jsonl", "turn-with-approval.jsonl"])
    func decodesEveryCapturedLine(fixture: String) throws {
        let lines = try Fixture.lines(fixture)
        #expect(lines.count > 100)
        var unknownTypes: Set<String> = []
        var eventCount = 0
        var responseCount = 0
        for line in lines {
            switch try GatewayFrame.decode(line: line) {
            case let .event(event):
                eventCount += 1
                if case let .unknown(type) = event.kind { unknownTypes.insert(type) }
            case .response:
                responseCount += 1
            case .serverRequest, .connection, .prompt:
                Issue.record("unexpected server request in captured turn")
            }
        }
        #expect(unknownTypes.isSubset(of: Self.untypedEventTypes), "unexpected unknown types: \(unknownTypes)")
        #expect(eventCount + responseCount == lines.count)
        #expect(responseCount >= 1)
    }

    @Test("turn-with-tool: typed payloads of the tool turn")
    func toolTurnPayloads() throws {
        let events = try Fixture.frames("turn-with-tool.jsonl").compactMap { frame -> GatewayEvent? in
            if case let .event(event) = frame { return event }
            return nil
        }
        let start = try #require(events.compactMap { event -> ToolStart? in
            if case let .toolStart(start) = event.kind { return start }
            return nil
        }.first)
        #expect(start.toolID == "call_ZV69yqlB0VzqJDgZ0eRf8Vtz")
        #expect(start.name == "vision_analyze")
        #expect(start.context == "Describe the image in exactly 5 words.")
        #expect(start.args?["question"]?.stringValue == "Describe the image in exactly 5 words.")

        let completion = try #require(events.compactMap { event -> ToolCompletion? in
            if case let .toolComplete(completion) = event.kind { return completion }
            return nil
        }.first)
        #expect(completion.duration == 5.066569089889526)
        #expect(completion.result?["success"]?.boolValue == true)

        let final = try #require(events.compactMap { event -> MessageCompletion? in
            if case let .messageComplete(completion) = event.kind { return completion }
            return nil
        }.first)
        #expect(final.status == .complete)
        #expect(final.text == "A blank white document icon.\n\nThe note says: “hello from a text attachment”")
        #expect(final.finalAssistantRowID == 14)
        #expect(final.reasoning?.hasPrefix("**Preparing quote attachment**") == true)

        let delta = try #require(events.first { if case .messageDelta = $0.kind { true } else { false } })
        #expect(delta.kind == .messageDelta(text: "\n\nA", segment: 0, turnID: "b91550796e8f4ee086c9b9beeff4fbe8"))
        #expect(delta.sessionID == "584ae0d9")
        #expect(delta.seq == 220)

        let info = try #require(events.first { if case .sessionInfo = $0.kind { true } else { false } })
        #expect(info.kind == .sessionInfo(
            model: "nous/welcome", provider: "nous", running: false, reasoningEffort: "medium", fast: false
        ))
    }

    @Test("session.info names the running turn's start; the idle one has none (turn-with-manual-approval, Hermes 0.22.7)")
    func sessionInfoTurnStart() throws {
        let infos = try Fixture.frames("turn-with-manual-approval.jsonl").compactMap { frame -> (Bool?, Date?)? in
            guard case let .event(event) = frame, case let .sessionInfo(_, _, running, _, _, started) = event.kind else { return nil }
            return (running, started)
        }
        let running = try #require(infos.first { $0.0 == true })
        #expect(running.1 == Date(timeIntervalSince1970: 1_793_916_081.539916))
        let idle = try #require(infos.last { $0.0 == false })
        #expect(idle.1 == nil, "a finished turn carries `turn_started_at: null`")
    }

    @Test("session-less broadcast events have no session id")
    func broadcastEvent() throws {
        let frame = try GatewayFrame.decode(
            line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"sessions.changed","session_id":"","payload":{}}}"#
        )
        guard case let .event(event) = frame else { return fail("not an event") }
        #expect(event.sessionID == nil)
        #expect(event.seq == nil)
        #expect(event.kind == .sessionsChanged)
    }

    @Test("cron.changed is a payload-less signal for the scheduled jobs")
    func cronChanged() throws {
        let frame = try GatewayFrame.decode(
            line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"cron.changed","session_id":"","payload":{}}}"#
        )
        guard case let .event(event) = frame else { return fail("not an event") }
        #expect(event.sessionID == nil)
        #expect(event.kind == .cronChanged)
    }

    @Test("responses: result, error and integer ids")
    func responses() throws {
        let ok = try GatewayFrame.decode(line: #"{"jsonrpc":"2.0","id":11,"result":{"status":"streaming","user_row_id":11}}"#)
        #expect(ok == .response(id: .int(11), result: .object(["status": .string("streaming"), "user_row_id": .number(11)]), error: nil))
        let failure = try GatewayFrame.decode(line: #"{"jsonrpc":"2.0","id":4,"error":{"code":-32000,"message":"session not found"}}"#)
        #expect(failure == .response(id: .int(4), result: nil, error: RPCErrorBody(code: -32000, message: "session not found")))
    }

    @Test("server requests keep their string id and params")
    func serverRequest() throws {
        let line = #"{"jsonrpc":"2.0","id":"srq-0123456789ab","method":"approval","params":{"session_id":"584ae0d9","command":"rm -rf x"}}"#
        let frame = try GatewayFrame.decode(line: line)
        guard case let .serverRequest(id, method, params) = frame else { return fail("not a server request") }
        #expect(id == "srq-0123456789ab")
        #expect(method == "approval")
        #expect(params["command"]?.stringValue == "rm -rf x")
    }

    @Test("one WebSocket message may hold several newline-separated objects; blank and broken lines are skipped")
    func multiLineMessage() {
        let message = """
        {"jsonrpc":"2.0","method":"event","params":{"type":"sessions.changed","session_id":"","payload":{}}}

        not json
        {"jsonrpc":"2.0","id":1,"result":{}}
        """
        let frames = GatewayFrame.frames(in: message)
        #expect(frames.count == 2)
        #expect(frames.first == .event(GatewayEvent(sessionID: nil, kind: .sessionsChanged)))
    }

    @Test("unknown event types decode to .unknown with the type name")
    func unknownType() throws {
        let frame = try GatewayFrame.decode(
            line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"display.lease","session_id":"s","payload":{},"seq":3}}"#
        )
        #expect(frame == .event(GatewayEvent(sessionID: "s", seq: 3, kind: .unknown(type: "display.lease"))))
    }

    @Test("request.cancel and approval.cancelled decode")
    func cancellations() throws {
        let cancel = try GatewayFrame.decode(
            line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"request.cancel","session_id":"s","#
                + #""payload":{"id":"srq-1","method":"approval","reason":"timeout"}}}"#
        )
        #expect(cancel == .event(GatewayEvent(sessionID: "s", kind: .requestCancelled(requestID: "srq-1"))))
        let approval = try GatewayFrame.decode(
            line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"approval.cancelled","session_id":"","#
                + #""payload":{"session_id":"s","request_ids":["srq-1","srq-2"],"reason":"interrupt"}}}"#
        )
        #expect(approval == .event(GatewayEvent(sessionID: "s", kind: .approvalCancelled(requestIDs: ["srq-1", "srq-2"]))))
    }

    @Test("message.complete: error status and error text")
    func completeError() throws {
        let frame = try GatewayFrame.decode(
            line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"message.complete","session_id":"s","#
                + #""payload":{"text":"","status":"error","error":"quota exceeded"}}}"#
        )
        #expect(frame == .event(GatewayEvent(sessionID: "s", kind: .messageComplete(
            MessageCompletion(text: "", status: .error, reasoning: nil, errorMessage: "quota exceeded", finalAssistantRowID: nil)
        ))))
    }

    @Test("tool.progress derives percent from progress/total")
    func toolProgress() throws {
        let frame = try GatewayFrame.decode(
            line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"tool.progress","session_id":"s","#
                + #""payload":{"tool_id":"t","progress":1,"total":4,"message":"step"}}}"#
        )
        #expect(frame == .event(GatewayEvent(sessionID: "s", kind: .toolProgress(toolID: "t", message: "step", percent: 25))))
    }

    @Test("outgoing frames: one sorted-key JSON object followed by a newline")
    func encoding() {
        #expect(GatewayFrame.encodeRequest(id: 7, method: "session.interrupt", params: .object(["session_id": .string("abc")]))
            == #"{"id":7,"jsonrpc":"2.0","method":"session.interrupt","params":{"session_id":"abc"}}"# + "\n")
        #expect(GatewayFrame.encodeResult(id: "srq-1", result: .object(["choice": .string("once")]))
            == #"{"id":"srq-1","jsonrpc":"2.0","result":{"choice":"once"}}"# + "\n")
        #expect(GatewayFrame.encodeError(id: "srq-2", code: -32601, message: "unsupported")
            == #"{"error":{"code":-32601,"message":"unsupported"},"id":"srq-2","jsonrpc":"2.0"}"# + "\n")
    }

    @Test("approval / clarify request decoding")
    func serverRequestDecoding() throws {
        let approval = ServerRequestDecoder.decode(id: "srq-1", method: "approval", params: .object([
            "session_id": .string("s"), "command": .string("rm x"), "description": .string("delete"),
            "choices": .array([.string("once"), .string("deny")]), "tool_name": .string("terminal"),
        ]))
        #expect(approval == .approval(ApprovalRequest(
            id: "srq-1", sessionID: "s", command: "rm x", description: "delete", choices: [.once, .deny], toolName: "terminal"
        )))

        let noChoices = ServerRequestDecoder.decode(id: "srq-2", method: "approval", params: .object([
            "session_id": .string("s"), "allow_permanent": .bool(false),
        ]))
        guard case let .approval(request)? = noChoices else { return fail("approval expected") }
        #expect(request.choices == [.once, .session, .deny])

        let clarify = ServerRequestDecoder.decode(id: "srq-3", method: "clarify", params: .object([
            "session_id": .string("s"),
            "questions": .array([.object([
                "qid": .string("q1"), "question": .string("Which?"),
                "choices": .array([.string("a"), .string("b")]), "multi_select": .bool(true),
            ])]),
        ]))
        #expect(clarify == .clarify(ClarifyRequest(
            id: "srq-3", sessionID: "s",
            questions: [ClarifyQuestion(id: "q1", question: "Which?", choices: ["a", "b"], multiSelect: true)]
        )))

        // The desktop-only bridges stay unsupported (the server is told at once); every prompt kind is decoded.
        #expect(ServerRequestDecoder.decode(id: "srq-4", method: "terminal.read", params: .object([:])) == nil)
        #expect(ServerRequestDecoder.decode(id: "srq-5", method: "sudo", params: .object([:])) != nil)
    }
}
