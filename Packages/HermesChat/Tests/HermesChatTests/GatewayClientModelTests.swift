import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// Per-chat model settings over `config.set` and the overrides a new chat's `session.create` carries.
@Suite("GatewayClient – model settings", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientModelTests {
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

    /// The `config.set` answer for a model switch; `confirm` is the confirm message of a guarded model.
    private static func modelAnswer(_ model: String, confirm: String = "", deferred: Bool = false) -> String {
        let extra = deferred ? #","deferred":true"# : ""
        return #"{"key":"model","value":"\#(model)","warning":"\#(confirm)","#
            + #""confirm_required":\#(!confirm.isEmpty),"confirm_message":"\#(confirm)","scope":"session"\#(extra)}"#
    }

    @Test("a model pick is config.set key=model with `<model> --provider <slug>` and no confirm flag")
    func modelPickEncoding() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.setSessionModel(
            runtimeID: "rt1", provider: "anthropic", model: "claude-sonnet-4-6", confirmExpensive: false
        )
        let sent = try await nextFrame(socket, method: "config.set")
        #expect(sent.params == .object([
            "session_id": .string("rt1"), "key": .string("model"), "value": .string("claude-sonnet-4-6 --provider anthropic"),
        ]))
        reply(socket, id: sent.id, result: Self.modelAnswer("claude-sonnet-4-6"))
        #expect(try await result == .applied(model: "claude-sonnet-4-6", deferred: false))
        await h.client.stop()
    }

    @Test("a guarded model answers confirmation required; the resend carries confirm_expensive_model")
    func confirmFlow() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let first = h.client.setSessionModel(
            runtimeID: "rt1", provider: "anthropic", model: "claude-opus-5", confirmExpensive: false
        )
        let one = try await nextFrame(socket, method: "config.set")
        reply(socket, id: one.id, result: Self.modelAnswer("claude-opus-5", confirm: "Costs more."))
        #expect(try await first == .confirmationRequired(message: "Costs more."))
        #expect(one.params["confirm_expensive_model"] == nil)

        async let second = h.client.setSessionModel(
            runtimeID: "rt1", provider: "anthropic", model: "claude-opus-5", confirmExpensive: true
        )
        let two = try await nextFrame(socket, method: "config.set", number: 2)
        #expect(two.params["confirm_expensive_model"] == .bool(true))
        reply(socket, id: two.id, result: Self.modelAnswer("claude-opus-5"))
        #expect(try await second == .applied(model: "claude-opus-5", deferred: false))
        await h.client.stop()
    }

    @Test("a pick during a running turn is deferred to the next turn")
    func deferredPick() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.setSessionModel(
            runtimeID: "rt1", provider: "nous", model: "nous/welcome", confirmExpensive: false
        )
        let sent = try await nextFrame(socket, method: "config.set")
        reply(socket, id: sent.id, result: Self.modelAnswer("nous/welcome", deferred: true))
        #expect(try await result == .applied(model: "nous/welcome", deferred: true))
        await h.client.stop()
    }

    @Test("reasoning and fast are config.set with the level word and fast|normal")
    func reasoningAndFastEncoding() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let reasoning: Void = h.client.setSessionReasoning(runtimeID: "rt1", effort: .xhigh)
        let one = try await nextFrame(socket, method: "config.set")
        #expect(one.params == .object(["session_id": .string("rt1"), "key": .string("reasoning"), "value": .string("xhigh")]))
        reply(socket, id: one.id, result: #"{"key":"reasoning","value":"xhigh"}"#)
        try await reasoning

        async let fast: Void = h.client.setSessionFast(runtimeID: "rt1", enabled: true)
        let two = try await nextFrame(socket, method: "config.set", number: 2)
        #expect(two.params == .object(["session_id": .string("rt1"), "key": .string("fast"), "value": .string("fast")]))
        reply(socket, id: two.id, result: #"{"key":"fast","value":"fast"}"#)
        try await fast

        async let normal: Void = h.client.setSessionFast(runtimeID: "rt1", enabled: false)
        let three = try await nextFrame(socket, method: "config.set", number: 3)
        #expect(three.params["value"] == .string("normal"))
        reply(socket, id: three.id, result: #"{"key":"fast","value":"normal"}"#)
        try await normal
        await h.client.stop()
    }

    @Test("a refused setting surfaces the server error")
    func refusedFast() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let task = Task { [client = h.client] in try await client.setSessionFast(runtimeID: "rt1", enabled: true) }
        let sent = try await nextFrame(socket, method: "config.set")
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"error":{"code":4002,"message":"fast mode is not available for this model"}}"#)
        await #expect(throws: GatewayError.rpc(code: 4002, message: "fast mode is not available for this model")) {
            try await task.value
        }
        await h.client.stop()
    }

    @Test("session.create carries the picked model, provider, reasoning and speed; info comes back on the session")
    func createOverrides() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let session = h.client.createSession(
            profile: nil, title: nil, hidden: false,
            overrides: SessionOverrides(model: ModelSelection(provider: "anthropic", model: "claude-opus-5"), reasoning: .high, fast: true)
        )
        let sent = try await nextFrame(socket, method: "session.create")
        #expect(sent.params == .object([
            "source": .string("gui"), "model": .string("claude-opus-5"), "provider": .string("anthropic"),
            "reasoning_effort": .string("high"), "fast": .bool(true),
        ]))
        reply(
            socket, id: sent.id,
            result: #"{"session_id":"rt","stored_session_id":"st","info":{"model":"claude-opus-5","provider":"anthropic","#
                + #""reasoning_effort":"high","fast":true}}"#
        )
        let live = try await session
        #expect(live == LiveSession(
            runtimeID: "rt", storedID: "st", running: false, model: "claude-opus-5", provider: "anthropic",
            reasoningEffort: "high", fast: true
        ))
        await h.client.stop()
    }

    @Test("a fresh chat without picks sends none of the override fields")
    func createWithoutOverrides() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let session = h.client.createSession(profile: "p", title: nil, hidden: false)
        let sent = try await nextFrame(socket, method: "session.create")
        #expect(sent.params == .object(["source": .string("gui"), "profile": .string("p")]))
        reply(socket, id: sent.id, result: #"{"session_id":"rt"}"#)
        _ = try await session
        await h.client.stop()
    }

    @Test("session.resume reports the session's provider, reasoning level and speed")
    func resumeInfo() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let resumed = h.client.resumeSession(storedID: "st", profile: nil)
        let sent = try await nextFrame(socket, method: "session.resume")
        reply(
            socket, id: sent.id,
            result: #"{"session_id":"rt","info":{"model":"nous/welcome","provider":"nous","#
                + #""reasoning_effort":"medium","fast":false}}"#
        )
        let live = try await resumed
        #expect(live.provider == "nous")
        #expect(live.reasoningEffort == "medium")
        #expect(live.fast == false)
        await h.client.stop()
    }

    @Test("session.resume names the running turn's start: top level first, `info` as the fallback, never for an idle session")
    func resumeTurnStart() async throws {
        let h = Harness()
        let socket = try await h.connect()

        async let top = h.client.resumeSession(storedID: "st", profile: nil)
        let first = try await nextFrame(socket, method: "session.resume")
        reply(
            socket, id: first.id,
            result: #"{"session_id":"rt","running":true,"turn_started_at":1794083054.37952,"#
                + #""info":{"model":"m","running":true,"turn_started_at":1794083000.5}}"#
        )
        let topLive = try await top
        #expect(topLive.turnStartedAt == Date(timeIntervalSince1970: 1_794_083_054.37952))

        async let nested = h.client.resumeSession(storedID: "st", profile: nil)
        let second = try await nextFrame(socket, method: "session.resume", number: 2)
        reply(socket, id: second.id, result: #"{"session_id":"rt","running":true,"info":{"model":"m","turn_started_at":1794083000.5}}"#)
        let nestedLive = try await nested
        #expect(nestedLive.turnStartedAt == Date(timeIntervalSince1970: 1_794_083_000.5))

        // A finished turn the gateway keeps for a reconnecting client leaves its start behind; an idle session has no turn.
        async let idle = h.client.resumeSession(storedID: "st", profile: nil)
        let third = try await nextFrame(socket, method: "session.resume", number: 3)
        reply(socket, id: third.id, result: #"{"session_id":"rt","running":false,"turn_started_at":1794083054.0}"#)
        let idleLive = try await idle
        #expect(idleLive.turnStartedAt == nil)

        // Zero, negative and null are no time.
        async let none = h.client.resumeSession(storedID: "st", profile: nil)
        let fourth = try await nextFrame(socket, method: "session.resume", number: 4)
        reply(socket, id: fourth.id, result: #"{"session_id":"rt","running":true,"turn_started_at":0,"info":{"turn_started_at":null}}"#)
        let noneLive = try await none
        #expect(noneLive.turnStartedAt == nil)
        await h.client.stop()
    }
}
