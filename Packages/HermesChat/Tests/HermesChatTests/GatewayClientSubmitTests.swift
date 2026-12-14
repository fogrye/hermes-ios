import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// How a message and the controls of its turn meet a server with session authority (`submission_id` on `prompt.submit`, the
/// turn's `execution_generation` on steer and interrupt) and one that predates it. Frames as captured from a live canonical
/// gateway (`gateway.ready` with `session_authority: true`).
@Suite("GatewayClient – submission identity", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientSubmitTests {
    typealias Harness = GatewayClientTests.Harness

    private func nextFrame(_ socket: FakeWebSocket, method: String, number: Int = 1) async throws -> (id: Int, params: JSONValue) {
        try await eventually("\(method) #\(number)") {
            socket.sentObjects.filter { $0["method"]?.stringValue == method }.count >= number
        }
        let frame = try #require(socket.sentObjects.filter { $0["method"]?.stringValue == method }[number - 1])
        return (try #require(frame["id"]?.intValue), frame["params"] ?? .null)
    }

    private func reply(_ socket: FakeWebSocket, id: Int, result: String) {
        socket.push(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#)
    }

    private func replyError(_ socket: FakeWebSocket, id: Int, code: Int, message: String, reason: String? = nil) {
        let data = reason.map { #","data":{"reason":"\#($0)"}"# } ?? ""
        socket.push(#"{"jsonrpc":"2.0","id":\#(id),"error":{"code":\#(code),"message":"\#(message)"\#(data)}}"#)
    }

    /// `AdmissionReceipt` as `dataclasses.asdict` sends it (`tui_gateway/contracts/canonical.py::AdmissionStatus`).
    private static func receiptJSON(status: String) -> String {
        #"{"admission_id":"a1","ref":{"profile_id":"/p","session_id":"rt1"},"sequence":1,"status":"\#(status)","#
            + #""outcome":null,"authority_epoch":1,"execution_generation":0}"#
    }

    @Test("a message keeps its submission_id on every attempt, and a duplicate receipt is the first one's answer")
    func submissionIdentity() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let first = h.client.submit(runtimeID: "rt1", text: "hi", origin: .typed, submissionID: "m-1")
        let one = try await nextFrame(socket, method: "prompt.submit")
        #expect(one.params["submission_id"] == .string("m-1"))
        reply(socket, id: one.id, result: Self.receiptJSON(status: "queued"))
        #expect(try await first.status == .queued)

        // The answer never reached the app: the same message is sent again under the same id and the server answers with the
        // receipt of the admission it already holds.
        async let again = h.client.submit(runtimeID: "rt1", text: "hi", origin: .typed, submissionID: "m-1")
        let two = try await nextFrame(socket, method: "prompt.submit", number: 2)
        #expect(two.params["submission_id"] == .string("m-1"))
        reply(socket, id: two.id, result: Self.receiptJSON(status: "started"))
        #expect(try await again.status == .streaming)

        // The id-less convenience mints a new id for each message.
        async let third = h.client.submit(runtimeID: "rt1", text: "hi")
        let three = try await nextFrame(socket, method: "prompt.submit", number: 3)
        let minted = try #require(three.params["submission_id"]?.stringValue)
        #expect(!minted.isEmpty && minted != "m-1")
        reply(socket, id: three.id, result: Self.receiptJSON(status: "queued"))
        _ = try await third
        await h.client.stop()
    }

    @Test("a server that rejects submission_id gets the message without it, and later sends skip the key")
    func legacyServerRefusesIdentity() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let receipt = h.client.submit(runtimeID: "rt1", text: "hi", origin: .typed, submissionID: "m-2")
        let first = try await nextFrame(socket, method: "prompt.submit")
        #expect(first.params["submission_id"] == .string("m-2"))
        replyError(socket, id: first.id, code: 4000, message: "invalid params for prompt.submit: submission_id: extra")
        let second = try await nextFrame(socket, method: "prompt.submit", number: 2)
        #expect(second.params == .object(["session_id": .string("rt1"), "text": .string("hi")]))
        reply(socket, id: second.id, result: #"{"status":"streaming","user_row_id":5}"#)
        #expect(try await receipt.userRowID == 5)

        async let next = h.client.submit(runtimeID: "rt1", text: "again", origin: .typed, submissionID: "m-3")
        let third = try await nextFrame(socket, method: "prompt.submit", number: 3)
        #expect(third.params == .object(["session_id": .string("rt1"), "text": .string("again")]))
        reply(socket, id: third.id, result: #"{"status":"streaming","user_row_id":6}"#)
        #expect(try await next.userRowID == 6)
        await h.client.stop()
    }

    @Test("a voice turn on a server that knows neither the id nor the voice keys steps down to a plain message")
    func voiceOnOldestServer() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let receipt = h.client.submit(runtimeID: "rt1", text: "hi", origin: .voice(interrupted: false), submissionID: "v2")
        var shapes: [JSONValue] = []
        for number in 1...4 {
            let frame = try await nextFrame(socket, method: "prompt.submit", number: number)
            shapes.append(frame.params)
            if number < 4 {
                replyError(socket, id: frame.id, code: 4000, message: "invalid params for prompt.submit: extra")
            } else {
                reply(socket, id: frame.id, result: #"{"status":"streaming","user_row_id":7}"#)
            }
        }
        #expect(shapes.map { $0["submission_id"] != nil } == [true, true, false, false])
        #expect(shapes.map { $0["voice_turn"] != nil } == [true, false, true, false])
        #expect(try await receipt.userRowID == 7)
        await h.client.stop()
    }

    @Test("a server with session authority gets the turn's generation on steer and interrupt; a stale one means no turn")
    func generationOfTheTurn() async throws {
        let h = Harness()
        let socket = try await h.connect()
        // The events of the turn name its generation.
        var events = h.client.events().makeAsyncIterator()
        let started = #"{"type":"message.start","session_id":"rt1","execution_generation":3,"payload":{}}"#
        socket.push(#"{"jsonrpc":"2.0","method":"event","params":\#(started)}"#)
        _ = await events.next()

        async let steer = h.client.steer(runtimeID: "rt1", text: "mention apples")
        let one = try await nextFrame(socket, method: "session.steer")
        #expect(one.params["execution_generation"] == .number(3))
        reply(socket, id: one.id, result: #"{"status":"queued","text":"mention apples","execution_generation":3,"authority_epoch":1}"#)
        #expect(try await steer == .queued)

        // The turn ended meanwhile: the owner refuses the generation, and the text is for the next turn.
        async let late = h.client.steer(runtimeID: "rt1", text: "late")
        let two = try await nextFrame(socket, method: "session.steer", number: 2)
        replyError(socket, id: two.id, code: 4001, message: "stale_generation", reason: "stale_generation")
        #expect(try await late == .rejected)

        async let stop: Void = h.client.interrupt(runtimeID: "rt1")
        let three = try await nextFrame(socket, method: "session.interrupt")
        #expect(three.params == .object(["session_id": .string("rt1"), "execution_generation": .number(3)]))
        replyError(socket, id: three.id, code: 4001, message: "stale_generation", reason: "stale_generation")
        try await stop

        // Another refusal is still an error.
        let refused = Task { [client = h.client] in try await client.steer(runtimeID: "rt1", text: "x") }
        let four = try await nextFrame(socket, method: "session.steer", number: 3)
        replyError(socket, id: four.id, code: 4001, message: "permission_denied", reason: "permission_denied")
        await #expect(throws: GatewayError.rpc(code: 4001, message: "permission_denied")) { try await refused.value }
        await h.client.stop()
    }

    @Test("a server that never named a generation gets steer and interrupt as before")
    func legacyControls() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let stop: Void = h.client.interrupt(runtimeID: "rt1")
        let sent = try await nextFrame(socket, method: "session.interrupt")
        #expect(sent.params == .object(["session_id": .string("rt1")]))
        reply(socket, id: sent.id, result: #"{"status":"interrupted"}"#)
        try await stop
        await h.client.stop()
    }
}
