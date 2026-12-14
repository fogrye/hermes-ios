import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// Per-chat model settings (`session.mutate` for the model, `config.set` for the rest) and the overrides a new chat's `session.create` carries.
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

    /// The `session.mutate` receipt of a committed model pick.
    private static func receipt(_ model: String, revision: Int, generation: Int, extra: String = "") -> String {
        #"{"session_id":"rt1","operation":"model","model":"\#(model)","provider":"anthropic","#
            + #""revision":\#(revision),"execution_generation":\#(generation)\#(extra)}"#
    }

    private func refuse(_ socket: FakeWebSocket, id: Int, reason: String, fences: (revision: Int, generation: Int)? = nil) {
        let extra = fences.map { #","revision":\#($0.revision),"execution_generation":\#($0.generation)"# } ?? ""
        socket.push(
            #"{"jsonrpc":"2.0","id":\#(id),"error":{"code":4001,"message":"\#(reason)","data":{"reason":"\#(reason)"\#(extra)}}}"#
        )
    }

    /// Attaches the fake server's session `rt1` at revision 4, generation 2 (what `session.resume` reports).
    private func attach(_ h: Harness, _ socket: FakeWebSocket) async throws {
        async let resumed = h.client.resumeSession(storedID: "rt1", profile: nil)
        let sent = try await nextFrame(socket, method: "session.resume")
        reply(socket, id: sent.id, result: #"{"session_id":"rt1","revision":4,"execution_generation":2,"info":{"model":"m"}}"#)
        _ = try await resumed
    }

    private func mutateFrames(_ socket: FakeWebSocket) -> [JSONValue] {
        socket.sentObjects.filter { $0["method"]?.stringValue == "session.mutate" }.compactMap { $0["params"] }
    }

    @Test("a model pick is session.mutate operation=model at the session's fences; the receipt moves them on")
    func modelPickEncoding() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket)

        async let result = h.client.setSessionModel(
            runtimeID: "rt1", provider: "anthropic", model: "claude-sonnet-4-6", confirmExpensive: false
        )
        let sent = try await nextFrame(socket, method: "session.mutate")
        let requestID = try #require(sent.params["request_id"]?.stringValue)
        #expect(!requestID.isEmpty)
        #expect(sent.params == .object([
            "session_id": .string("rt1"), "request_id": .string(requestID), "expected_revision": .number(4),
            "expected_generation": .number(2), "operation": .string("model"),
            "payload": .object(["model": .string("claude-sonnet-4-6"), "provider": .string("anthropic")]),
        ]))
        reply(socket, id: sent.id, result: Self.receipt("claude-sonnet-4-6", revision: 5, generation: 3))
        #expect(try await result == .applied(model: "claude-sonnet-4-6", deferred: false))

        // The next pick presents the fences the receipt named, as a new request.
        async let next = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "claude-opus-5", confirmExpensive: false)
        let second = try await nextFrame(socket, method: "session.mutate", number: 2)
        #expect(second.params["expected_revision"] == .number(5))
        #expect(second.params["expected_generation"] == .number(3))
        #expect(second.params["request_id"]?.stringValue != requestID)
        reply(socket, id: second.id, result: Self.receipt("claude-opus-5", revision: 6, generation: 4))
        _ = try await next
        #expect(socket.sentObjects.contains { $0["method"]?.stringValue == "config.set" } == false)
        await h.client.stop()
    }

    @Test("a chat of another agent (profile): session.mutate names that profile, or the server answers not_found")
    func pickCarriesTheSessionsProfile() async throws {
        let h = Harness()
        let socket = try await h.connect()

        // Resumed under a profile (a Bot Chat, or any chat of another agent).
        async let resumed = h.client.resumeSession(storedID: "stored-bot", profile: "bot1")
        let resume = try await nextFrame(socket, method: "session.resume")
        #expect(resume.params["profile"] == .string("bot1"))
        reply(socket, id: resume.id, result: #"{"session_id":"rt-bot","revision":2,"execution_generation":1,"info":{"model":"m"}}"#)
        _ = try await resumed
        async let botPick = h.client.setSessionModel(
            runtimeID: "rt-bot", provider: "anthropic", model: "claude-opus-5", confirmExpensive: false
        )
        let bot = try await nextFrame(socket, method: "session.mutate")
        #expect(bot.params["profile"] == .string("bot1"))
        #expect(bot.params["session_id"] == .string("rt-bot"))
        #expect(bot.params["expected_revision"] == .number(2))
        reply(socket, id: bot.id, result: Self.receipt("claude-opus-5", revision: 3, generation: 2))
        _ = try await botPick

        // Every other request about that session is addressed the same way (config.set, a send).
        async let fast: Void = h.client.setSessionFast(runtimeID: "rt-bot", enabled: true)
        let config = try await nextFrame(socket, method: "config.set")
        #expect(config.params["profile"] == .string("bot1"))
        reply(socket, id: config.id, result: #"{"key":"fast","value":"fast"}"#)
        try await fast
        async let sent = h.client.submit(runtimeID: "rt-bot", text: "hi")
        let submit = try await nextFrame(socket, method: "prompt.submit")
        #expect(submit.params["profile"] == .string("bot1"))
        reply(socket, id: submit.id, result: #"{"status":"streaming"}"#)
        _ = try await sent

        // Created under a profile.
        async let created = h.client.createSession(profile: "writer", title: nil, hidden: false)
        let create = try await nextFrame(socket, method: "session.create")
        reply(socket, id: create.id, result: #"{"session_id":"rt-writer","revision":0,"execution_generation":0}"#)
        _ = try await created
        async let writerPick = h.client.setSessionModel(runtimeID: "rt-writer", provider: "anthropic", model: "m", confirmExpensive: false)
        let writer = try await nextFrame(socket, method: "session.mutate", number: 2)
        #expect(writer.params["profile"] == .string("writer"))
        reply(socket, id: writer.id, result: Self.receipt("m", revision: 1, generation: 1))
        _ = try await writerPick

        // The default agent's chat names none (as before).
        async let plain = h.client.resumeSession(storedID: "rt1", profile: nil)
        let plainResume = try await nextFrame(socket, method: "session.resume", number: 2)
        reply(socket, id: plainResume.id, result: #"{"session_id":"rt1","revision":4,"execution_generation":2}"#)
        _ = try await plain
        async let defaultPick = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "m", confirmExpensive: false)
        let defaults = try await nextFrame(socket, method: "session.mutate", number: 3)
        #expect(defaults.params["profile"] == nil)
        reply(socket, id: defaults.id, result: Self.receipt("m", revision: 5, generation: 3))
        _ = try await defaultPick
        await h.client.stop()
    }

    @Test("a refusal that names fresh fences is retried once at them, as a new request")
    func staleFenceRetry() async throws {
        let h = Harness()
        let socket = try await h.connect()
        // No snapshot of this session yet: the first attempt presents zeros and the server names the truth.
        async let result = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "m", confirmExpensive: false)
        let first = try await nextFrame(socket, method: "session.mutate")
        #expect(first.params["expected_revision"] == .number(0))
        #expect(first.params["expected_generation"] == .number(0))
        refuse(socket, id: first.id, reason: "revision_conflict", fences: (7, 3))

        let second = try await nextFrame(socket, method: "session.mutate", number: 2)
        #expect(second.params["expected_revision"] == .number(7))
        #expect(second.params["expected_generation"] == .number(3))
        #expect(second.params["request_id"]?.stringValue != first.params["request_id"]?.stringValue)
        reply(socket, id: second.id, result: Self.receipt("m", revision: 8, generation: 4))
        #expect(try await result == .applied(model: "m", deferred: false))
        await h.client.stop()
    }

    @Test("a second fence refusal is the answer: one retry, then the refusal")
    func staleFenceGivesUp() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let task = Task { [client = h.client] in
            try await client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "m", confirmExpensive: false)
        }
        let first = try await nextFrame(socket, method: "session.mutate")
        refuse(socket, id: first.id, reason: "stale_generation", fences: (1, 1))
        let second = try await nextFrame(socket, method: "session.mutate", number: 2)
        refuse(socket, id: second.id, reason: "stale_generation", fences: (2, 2))
        await #expect(throws: SessionMutationRefusal(reason: "stale_generation")) { try await task.value }
        #expect(mutateFrames(socket).count == 2)
        await h.client.stop()
    }

    @Test("an answer that never arrived is retried with the same request id and fences (the exact retry)")
    func lostAnswerKeepsRequestID() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket)
        let lost = Task { [client = h.client] in
            try await client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "m", confirmExpensive: false)
        }
        let first = try await nextFrame(socket, method: "session.mutate")
        lost.cancel()
        _ = await lost.result

        async let again = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "m", confirmExpensive: false)
        let second = try await nextFrame(socket, method: "session.mutate", number: 2)
        #expect(second.params == first.params)
        reply(socket, id: second.id, result: Self.receipt("m", revision: 5, generation: 3))
        _ = try await again

        // Answered: the next pick of the same model is a new request.
        async let later = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "m", confirmExpensive: false)
        let third = try await nextFrame(socket, method: "session.mutate", number: 3)
        #expect(third.params["request_id"]?.stringValue != first.params["request_id"]?.stringValue)
        reply(socket, id: third.id, result: Self.receipt("m", revision: 6, generation: 3))
        _ = try await later
        await h.client.stop()
    }

    @Test("a guarded model answers confirmation_required; the confirmed resend carries the server's token as payload.confirm")
    func confirmFlow() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket)
        async let first = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "claude-opus-5", confirmExpensive: false)
        let one = try await nextFrame(socket, method: "session.mutate")
        #expect(one.params["payload"]?["confirm"] == nil)
        reply(
            socket, id: one.id,
            result: #"{"session_id":"rt1","operation":"model","status":"confirmation_required","confirm":"tok-1","#
                + #""confirm_required":true,"confirm_message":"Costs more.","target_model":"claude-opus-5"}"#
        )
        #expect(try await first == .confirmationRequired(message: "Costs more."))

        async let second = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "claude-opus-5", confirmExpensive: true)
        let two = try await nextFrame(socket, method: "session.mutate", number: 2)
        #expect(two.params["payload"] == .object([
            "model": .string("claude-opus-5"), "provider": .string("anthropic"), "confirm": .string("tok-1"),
        ]))
        #expect(two.params["expected_revision"] == .number(4))
        #expect(two.params["request_id"]?.stringValue != one.params["request_id"]?.stringValue)
        reply(socket, id: two.id, result: Self.receipt("claude-opus-5", revision: 5, generation: 3))
        #expect(try await second == .applied(model: "claude-opus-5", deferred: false))
        await h.client.stop()
    }

    @Test("a pick during a running turn is stored by the server for the next turn")
    func deferredPick() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket)
        async let result = h.client.setSessionModel(
            runtimeID: "rt1", provider: "nous", model: "nous/welcome", confirmExpensive: false
        )
        let sent = try await nextFrame(socket, method: "session.mutate")
        reply(
            socket, id: sent.id,
            result: #"{"session_id":"rt1","operation":"model","status":"deferred","model":"nous/welcome","revision":5}"#
        )
        #expect(try await result == .applied(model: "nous/welcome", deferred: true))
        await h.client.stop()
    }

    @Test("any other typed refusal throws its reason without a retry")
    func refusedPick() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket)
        let task = Task { [client = h.client] in
            try await client.setSessionModel(runtimeID: "rt1", provider: "x", model: "nope", confirmExpensive: false)
        }
        let sent = try await nextFrame(socket, method: "session.mutate")
        refuse(socket, id: sent.id, reason: "model_resolution_failed")
        await #expect(throws: SessionMutationRefusal(reason: "model_resolution_failed")) { try await task.value }
        #expect(mutateFrames(socket).count == 1)
        await h.client.stop()
    }

    @Test("a server without session.mutate takes the legacy config.set, and is not asked again")
    func legacyServerFallback() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.setSessionModel(
            runtimeID: "rt1", provider: "anthropic", model: "claude-sonnet-4-6", confirmExpensive: true
        )
        let mutate = try await nextFrame(socket, method: "session.mutate")
        socket.push(
            #"{"jsonrpc":"2.0","id":\#(mutate.id),"error":{"code":-32601,"message":"unknown method: session.mutate","data":{"reason":"unknown_method"}}}"#
        )
        let legacy = try await nextFrame(socket, method: "config.set")
        #expect(legacy.params == .object([
            "session_id": .string("rt1"), "key": .string("model"), "value": .string("claude-sonnet-4-6 --provider anthropic"),
            "confirm_expensive_model": .bool(true),
        ]))
        reply(socket, id: legacy.id, result: #"{"key":"model","value":"claude-sonnet-4-6","scope":"session"}"#)
        #expect(try await result == .applied(model: "claude-sonnet-4-6", deferred: false))

        async let again = h.client.setSessionModel(runtimeID: "rt1", provider: "anthropic", model: "m", confirmExpensive: false)
        let second = try await nextFrame(socket, method: "config.set", number: 2)
        reply(socket, id: second.id, result: #"{"key":"model","value":"m","confirm_required":true,"confirm_message":"Costs more."}"#)
        #expect(try await again == .confirmationRequired(message: "Costs more."))
        #expect(mutateFrames(socket).count == 1)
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

    @Test("session.create with a level and speed: a server that refuses the legacy keys gets reasoning and service_tier, from then on")
    func createDialect() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let overrides = SessionOverrides(model: ModelSelection(provider: "anthropic", model: "m"), reasoning: .high, fast: true)
        async let session = h.client.createSession(profile: nil, title: nil, hidden: false, overrides: overrides)
        let legacy = try await nextFrame(socket, method: "session.create")
        #expect(legacy.params["reasoning_effort"] == .string("high"))
        #expect(legacy.params["fast"] == .bool(true))
        socket.push(
            #"{"jsonrpc":"2.0","id":\#(legacy.id),"error":{"code":4001,"message":"invalid_params","data":{"reason":"invalid_params","fields":["reasoning_effort","fast"]}}}"#
        )
        let canonical = try await nextFrame(socket, method: "session.create", number: 2)
        #expect(canonical.params == .object([
            "source": .string("gui"), "model": .string("m"), "provider": .string("anthropic"),
            "reasoning": .string("high"), "service_tier": .string("priority"),
        ]))
        reply(socket, id: canonical.id, result: #"{"session_id":"rt","stored_session_id":"st","revision":0,"execution_generation":0}"#)
        _ = try await session

        async let second = h.client.createSession(profile: nil, title: nil, hidden: false, overrides: SessionOverrides(fast: false))
        let next = try await nextFrame(socket, method: "session.create", number: 3)
        #expect(next.params["service_tier"] == .string("normal"))
        #expect(next.params["fast"] == nil)
        reply(socket, id: next.id, result: #"{"session_id":"rt2"}"#)
        _ = try await second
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
