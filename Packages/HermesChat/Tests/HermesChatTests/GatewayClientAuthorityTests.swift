import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// What a server with session authority takes instead of the sidecar's methods: the rewind mutation, prompt events and
/// their `approval.respond`, pictures as `attachments`. The legacy forms stay for a server without a snapshot's fences.
@Suite("GatewayClient – session authority", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientAuthorityTests {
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

    private func attach(_ h: Harness, _ socket: FakeWebSocket, snapshot: String) async throws {
        async let resumed = h.client.resumeSession(storedID: "rt1", profile: nil)
        let sent = try await nextFrame(socket, method: "session.resume")
        reply(socket, id: sent.id, result: snapshot)
        _ = try await resumed
    }

    private static let snapshot = #"{"session_id":"rt1","revision":4,"execution_generation":2,"info":{"model":"m"}}"#

    @Test("a rewind is the rewind mutation of the user row, then a plain submit; no truncation keys")
    func rewindIsMutationThenSubmit() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket, snapshot: Self.snapshot)
        async let receipt = h.client.submit(runtimeID: "rt1", text: "again", truncating: Truncation(rowID: 19), submissionID: "sub-1")
        let mutate = try await nextFrame(socket, method: "session.mutate")
        #expect(mutate.params["operation"] == .string("rewind"))
        #expect(mutate.params["payload"] == .object(["target_message_id": .number(19)]))
        #expect(mutate.params["expected_revision"] == .number(4))
        #expect(mutate.params["expected_generation"] == .number(2))
        reply(
            socket, id: mutate.id,
            result: #"{"session_id":"rt1","revision":5,"execution_generation":3,"operation":"rewind","rewound_count":2}"#
        )
        let submit = try await nextFrame(socket, method: "prompt.submit")
        #expect(submit.params == .object(["session_id": .string("rt1"), "text": .string("again"), "submission_id": .string("sub-1")]))
        reply(socket, id: submit.id, result: #"{"admission_id":"a","status":"queued"}"#)
        #expect(try await receipt.status == .queued)
        await h.client.stop()
    }

    @Test("a send that fails after the cut is a RewindSendFailure; a vanished row is the sidecar's 4018")
    func rewindFailures() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket, snapshot: Self.snapshot)
        let missing = Task { [client = h.client] in
            try await client.submit(runtimeID: "rt1", text: "x", truncating: Truncation(rowID: 99), submissionID: "s")
        }
        let first = try await nextFrame(socket, method: "session.mutate")
        let gone = "target user message is no longer in session history"
        socket.push(
            #"{"jsonrpc":"2.0","id":\#(first.id),"error":{"code":4001,"message":"invalid_params","#
                + #""data":{"reason":"invalid_params","detail":"\#(gone)"}}}"#
        )
        await #expect(throws: GatewayError.rpc(code: 4018, message: gone)) { try await missing.value }

        let cut = Task { [client = h.client] in
            try await client.submit(runtimeID: "rt1", text: "x", truncating: Truncation(rowID: 19), submissionID: "s2")
        }
        let second = try await nextFrame(socket, method: "session.mutate", number: 2)
        reply(socket, id: second.id, result: #"{"session_id":"rt1","revision":6,"execution_generation":3}"#)
        let submit = try await nextFrame(socket, method: "prompt.submit")
        socket.push(#"{"jsonrpc":"2.0","id":\#(submit.id),"error":{"code":4009,"message":"session busy"}}"#)
        await #expect(throws: RewindSendFailure.self) { try await cut.value }
        await h.client.stop()
    }

    @Test("an approval event is a card answered by approval.respond at the prompt's generation")
    func approvalPrompt() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket, snapshot: Self.snapshot)
        var requests = h.client.serverRequests().makeAsyncIterator()
        socket.push(
            #"{"jsonrpc":"2.0","method":"event","params":{"type":"approval.request","session_id":"rt1","execution_generation":3,"#
                + #""payload":{"kind":"approval","prompt_id":"p1","execution_generation":3,"command":"rm x","#
                + #""description":"d","choices":["once","deny"]}}}"#
        )
        guard case let .approval(request)? = await requests.next() else { Issue.record("no approval card"); return }
        #expect(request.id == "p1")
        #expect(request.command == "rm x")
        #expect(request.choices == [.once, .deny])
        async let answered: Void = h.client.answer(request, choice: .once)
        let respond = try await nextFrame(socket, method: "approval.respond")
        #expect(respond.params == .object([
            "session_id": .string("rt1"), "execution_generation": .number(3), "prompt_id": .string("p1"), "choice": .string("once"),
        ]))
        reply(socket, id: respond.id, result: #"{"status":"resolved","prompt_id":"p1"}"#)
        try await answered
        await h.client.stop()
    }

    @Test("a staged picture goes out as an attachment of the next submit, once")
    func picturesAreAttachments() async throws {
        let h = Harness()
        let socket = try await h.connect()
        try await attach(h, socket, snapshot: Self.snapshot)
        async let image = h.client.attachImage(runtimeID: "rt1", data: Data([1, 2]), filename: "p.png")
        let attach = try await nextFrame(socket, method: "image.attach_bytes")
        reply(socket, id: attach.id, result: #"{"attached":true,"path":"/h/p.png","mime":"image/png","name":"p.png"}"#)
        _ = try await image
        async let sent = h.client.submit(runtimeID: "rt1", text: "look")
        let submit = try await nextFrame(socket, method: "prompt.submit")
        #expect(submit.params["attachments"] == .array([.object(["path": .string("/h/p.png"), "mime": .string("image/png")])]))
        reply(socket, id: submit.id, result: #"{"status":"queued"}"#)
        _ = try await sent
        async let next = h.client.submit(runtimeID: "rt1", text: "again")
        let second = try await nextFrame(socket, method: "prompt.submit", number: 2)
        #expect(second.params["attachments"] == nil)
        reply(socket, id: second.id, result: #"{"status":"queued"}"#)
        _ = try await next
        await h.client.stop()
    }

    @Test("a session without fences (a legacy server) keeps the truncation keys")
    func legacyRewind() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let receipt = h.client.submit(runtimeID: "rt1", text: "again", truncating: Truncation(rowID: 7), submissionID: "s")
        let submit = try await nextFrame(socket, method: "prompt.submit")
        #expect(submit.params["truncate_before_row_id"] == .number(7))
        reply(socket, id: submit.id, result: #"{"status":"streaming","user_row_id":8}"#)
        #expect(try await receipt.userRowID == 8)
        #expect(socket.sentObjects.contains { $0["method"]?.stringValue == "session.mutate" } == false)
        await h.client.stop()
    }
}

@Suite("GatewayClient – workspace move", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientWorkspaceMoveTests {
    typealias Harness = GatewayClientTests.Harness

    private func nextFrame(_ socket: FakeWebSocket, method: String, number: Int = 1) async throws -> (id: Int, params: JSONValue) {
        try await eventually("\(method) #\(number)") {
            socket.sentObjects.filter { $0["method"]?.stringValue == method }.count >= number
        }
        let frame = try #require(socket.sentObjects.filter { $0["method"]?.stringValue == method }[number - 1])
        return (try #require(frame["id"]?.intValue), frame["params"] ?? .null)
    }

    @Test("session.workspace.move unknown: the workspace mutation of the chat, in its profile; the server is not asked again")
    func movesByMutation() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let moved = h.client.moveSession(storedID: "s1", profile: "bot1", to: "/w")
        let legacy = try await nextFrame(socket, method: "session.workspace.move")
        socket.push(#"{"jsonrpc":"2.0","id":\#(legacy.id),"error":{"code":-32601,"message":"unknown method"}}"#)
        let mutate = try await nextFrame(socket, method: "session.mutate")
        #expect(mutate.params["operation"] == .string("workspace"))
        #expect(mutate.params["payload"] == .object(["cwd": .string("/w")]))
        #expect(mutate.params["profile"] == .string("bot1"))
        #expect(mutate.params["session_id"] == .string("s1"))
        socket.push(
            #"{"jsonrpc":"2.0","id":\#(mutate.id),"result":{"session_id":"s1","revision":3,"execution_generation":3,"#
                + #""operation":"workspace","cwd":"/w","branch":"main","git_repo_root":"/w"}}"#
        )
        #expect(try await moved == WorkspaceMove(cwd: "/w", branch: "main", gitRepoRoot: "/w"))

        let again = Task { [client = h.client] in try await client.moveSession(storedID: "s1", profile: "bot1", to: "/v") }
        _ = try await nextFrame(socket, method: "session.mutate", number: 2)
        #expect(socket.sentObjects.filter { $0["method"]?.stringValue == "session.workspace.move" }.count == 1)
        again.cancel()
        await h.client.stop()
    }
}
