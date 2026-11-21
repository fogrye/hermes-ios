import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

/// Every interactive prompt of the gateway beyond approval and clarify: decoding, the connection card's frames and the exact
/// answer payloads.
@Suite("Prompt requests", .serialized, .timeLimit(.minutes(1)))
struct PromptRequestTests {
    // MARK: Connection operation (`connection.request` → `connection.update` → `connection.respond`)

    private static let enableFrame = #"{"jsonrpc":"2.0","method":"event","params":{"type":"connection.request","session_id":"rt","#
        + #""payload":{"op_id":"op-1","seq":1,"deadline_at":2000000000.0,"timeout_seconds":300.0,"tool_call_id":"call_9","#
        + #""targets":[{"name":"audit-mcp","kind":"mcp","action":"enable","state":"pending","#
        + #""launch":{"kind":"stdio","target":"python3 server.py --flag","env":["TOKEN"],"cwd":"/work"},"#
        + #""required_env":[{"name":"TOKEN","required":true,"secret":true,"default":"","prompt":"Token"}]}]}}}"#

    @Test("connection.request is a card: operation, row, launch line and required credentials decode")
    func connectionRequestDecodes() throws {
        guard case let .connection(operation) = try GatewayFrame.decode(line: Self.enableFrame) else { return fail("connection expected") }
        #expect(operation.opID == "op-1" && operation.sessionID == "rt" && operation.seq == 1)
        #expect(operation.toolCallID == "call_9" && operation.deadlineAt == 2_000_000_000 && !operation.isSettled)
        let row = try #require(operation.targets.first)
        #expect(row.name == "audit-mcp" && row.kind == "mcp" && row.action == "enable" && row.state == .pending)
        #expect(row.launch == ConnectionLaunch(isRemote: false, target: "python3 server.py --flag", env: ["TOKEN"], cwd: "/work"))
        #expect(row.requiredEnv == [ConnectionEnvField(name: "TOKEN", prompt: "Token", isRequired: true, isSecret: true)])
        #expect(operation.action == "enable" && !operation.allResolved)
    }

    @Test("a connection frame without a session (an account operation) stays an ordinary event")
    func connectionWithoutSession() throws {
        let line = #"{"jsonrpc":"2.0","method":"event","params":{"type":"connection.update","session_id":"","#
            + #""payload":{"op_id":"op-2","seq":2,"settled":false,"#
            + #""targets":[{"name":"gmail","kind":"connector","action":"connect","state":"initiated"}]}}}"#
        guard case let .event(event) = try GatewayFrame.decode(line: line) else { return fail("event expected") }
        #expect(event.kind == .unknown(type: "connection.update"))
    }

    @Test("an unknown target kind or state reads as an MCP row that is pending")
    func tolerantTargets() throws {
        let fields: [String: JSONValue] = ["name": .string("x"), "kind": .string("future"), "state": .string("later")]
        let target = try #require(ConnectionTarget(json: .object(fields)))
        #expect(target.kind == "mcp" && target.state == .pending)
        #expect(ConnectionTarget(json: .object(["name": .string("  ")])) == nil)
    }

    @Test("the transcript holds one card per operation: updates move its rows in place, older frames change nothing, settlement removes it")
    func connectionUpdatesMoveTheCard() throws {
        guard case let .connection(first) = try GatewayFrame.decode(line: Self.enableFrame) else { return fail("connection expected") }
        var transcript = ChatTranscript()
        transcript.receive(.connection(first))
        transcript.receive(.connection(first))   // a repeat adds nothing
        #expect(transcript.pendingRequests.count == 1)

        var initiated = first
        initiated.seq = 2
        initiated.toolCallID = nil
        initiated.targets = [ConnectionTarget(name: "audit-mcp", kind: "mcp", action: "enable", state: .initiated, detail: "Starting…")]
        transcript.receive(.connection(initiated))
        guard case let .connection(open)? = transcript.pendingRequests.first else { return fail("card expected") }
        #expect(open.seq == 2 && open.toolCallID == "call_9", "the call id of the first frame is kept")
        let row = try #require(open.targets.first)
        #expect(row.state == .initiated && row.detail == "Starting…")
        #expect(row.launch?.target == "python3 server.py --flag", "a frame without the launch line keeps it")
        #expect(row.requiredEnv.count == 1)

        transcript.receive(.connection(first))   // older than the card: ignored
        guard case let .connection(still)? = transcript.pendingRequests.first else { return fail("card expected") }
        #expect(still.seq == 2)

        var settled = initiated
        settled.seq = 3
        settled.isSettled = true
        settled.targets[0].state = .connected
        transcript.receive(.connection(settled))
        #expect(transcript.pendingRequests.isEmpty)
        transcript.receive(.connection(settled))   // a settlement of an operation nobody shows opens no card
        #expect(transcript.pendingRequests.isEmpty)
    }

    @Test("session.resume restores the card of pending_connection next to open_requests")
    func pendingConnectionIsAnOpenRequest() throws {
        let payload = try #require(JSONValue.parse(
            #"{"session_id":"rt","open_requests":[{"id":"srq-1","method":"secret","#
                + #""params":{"session_id":"rt","env_var":"K","prompt":"Key?"}}],"#
                + #""pending_connection":{"op_id":"op-1","seq":4,"deadline_at":2000000000.0,"tool_call_id":"c","#
                + #""targets":[{"name":"m","kind":"mcp","action":"install","state":"pending"}]}}"#
        ))
        let requests = GatewayClient.openRequests(in: payload)
        #expect(requests.count == 2)
        guard case .input? = requests.first, case let .connection(operation)? = requests.last else {
            return fail("input + connection expected")
        }
        #expect(operation.sessionID == "rt" && operation.seq == 4 && operation.action == "install")
    }

    @Test("connection.respond: approve with credentials, skip, and Continue carry the exact payload")
    func connectionAnswers() async throws {
        let h = GatewayClientTests.Harness()
        var requests = h.client.serverRequests().makeAsyncIterator()
        let socket = try await h.connect()
        socket.push(Self.enableFrame)
        guard case let .connection(operation)? = await requests.next() else { return fail("connection expected") }

        let approve = Task { try await h.client.answer(operation, with: .approve("audit-mcp", env: ["TOKEN": "t0k"])) }
        try await eventually("connection.respond frame") { socket.sentFrame(method: "connection.respond") != nil }
        let frame = try #require(socket.sentFrame(method: "connection.respond"))
        let params = try #require(frame["params"])
        #expect(params["op_id"]?.stringValue == "op-1")
        #expect(params["owner"] == .object(["type": .string("session"), "session_id": .string("rt")]))
        #expect(params["result"] == .object(["targets": .array([.object([
            "name": .string("audit-mcp"), "status": .string("approved"), "env": .object(["TOKEN": .string("t0k")]),
        ])])]))
        socket.push(#"{"jsonrpc":"2.0","id":\#(try #require(frame["id"]?.intValue)),"result":{"status":"ok","settled":false}}"#)
        try await approve.value

        let skip = Task { try await h.client.answer(operation, with: .skip("audit-mcp")) }
        try await eventually("second frame") { socket.sent.filter { $0.contains("connection.respond") }.count == 2 }
        let skipFrame = try #require(socket.sentFrames(method: "connection.respond").last)
        let skipped: JSONValue = .object(["targets": .array([.object(["name": .string("audit-mcp"), "status": .string("skipped")])])])
        #expect(skipFrame["params"]?["result"] == skipped)
        socket.push(#"{"jsonrpc":"2.0","id":\#(try #require(skipFrame["id"]?.intValue)),"result":{"status":"ok","settled":false}}"#)
        try await skip.value

        let finish = Task { try await h.client.answer(operation, with: .finish) }
        try await eventually("third frame") { socket.sent.filter { $0.contains("connection.respond") }.count == 3 }
        let finishFrame = try #require(socket.sentFrames(method: "connection.respond").last)
        #expect(finishFrame["params"]?["result"] == .object(["targets": .array([]), "settled_by": .string("continue")]))
        socket.push(#"{"jsonrpc":"2.0","id":\#(try #require(finishFrame["id"]?.intValue)),"result":{"status":"ok","settled":true}}"#)
        try await finish.value
        await h.client.stop()
    }

    // MARK: Masked and typed inputs

    @Test("secret, sudo and vault prompts decode with their own words")
    func inputKinds() {
        let params: (String) -> JSONValue = { session in .object(["session_id": .string(session)]) }
        func decode(_ method: String, _ extra: [String: JSONValue] = [:]) -> InputRequest? {
            var object = params("rt").objectValue ?? [:]
            object.merge(extra) { $1 }
            if case let .input(request)? = ServerRequestDecoder.decode(id: "srq-1", method: method, params: .object(object)) {
                return request
            }
            return nil
        }
        #expect(decode("secret", ["env_var": .string("OPENAI_KEY"), "prompt": .string("Paste the key")])
            == InputRequest(id: "srq-1", sessionID: "rt", kind: .secret, method: "secret", envVar: "OPENAI_KEY", prompt: "Paste the key"))
        #expect(decode("sudo", ["command": .string("sudo apt-get install jq")])?.command == "sudo apt-get install jq")
        #expect(decode("sudo")?.kind == .sudo && decode("sudo")?.isMasked == true)
        let code = decode("vault.code", ["site": .string("github.com"), "hint": .string("From your authenticator")])
        #expect(code?.kind == .vaultCode && code?.subject == "github.com" && code?.isMasked == false)
        #expect(code?.prompt == "From your authenticator")
        #expect(decode("vault.unlock_prompt", ["backend": .string("bw"), "display_name": .string("Bitwarden")])?.subject == "Bitwarden")
        #expect(decode("vault.save_login", ["origin": .string("https://a.test"), "site": .string("a.test")])?.kind == .vaultSaveLogin)
    }

    @Test("the value of an input rides only in the reply: {value}; an empty value skips")
    func inputAnswers() async throws {
        let h = GatewayClientTests.Harness()
        var requests = h.client.serverRequests().makeAsyncIterator()
        let socket = try await h.connect()
        socket.push(#"{"jsonrpc":"2.0","id":"srq-dddddddddddd","method":"sudo","params":{"session_id":"rt","command":"sudo true"}}"#)
        guard case let .input(request)? = await requests.next() else { return fail("input expected") }
        try await h.client.answer(request, value: "hunter2")
        try await h.client.answer(request, value: "")
        try await eventually("two answers") { socket.sent.count == 3 }
        #expect(socket.sent[1] == #"{"id":"srq-dddddddddddd","jsonrpc":"2.0","result":{"value":"hunter2"}}"# + "\n")
        #expect(socket.sent[2] == #"{"id":"srq-dddddddddddd","jsonrpc":"2.0","result":{"value":""}}"# + "\n")
        await h.client.stop()
    }

    // MARK: Every other request

    @Test("desktop-only bridges stay unsupported; pickers, beats and kinds nobody knows become cards")
    func otherRequests() {
        for method in ["terminal.read", "preview.read", "preview.act", "window.read", "tour", "theme.apply", "display.install.sudo"] {
            #expect(ServerRequestDecoder.decode(id: "srq-1", method: method, params: .object(["session_id": .string("rt")])) == nil, "\(method)")
        }
        let session = JSONValue.string("rt")
        func decode(_ id: String, _ method: String, _ key: String, _ value: String) -> ServerRequest? {
            ServerRequestDecoder.decode(id: id, method: method, params: .object(["session_id": session, key: .string(value)]))
        }
        #expect(decode("srq-2", "theme.pick", "picker", "accent")
            == .other(OtherRequest(id: "srq-2", sessionID: "rt", method: "theme.pick", kind: .themePick)))
        #expect(decode("srq-3", "setup_beat", "question", "Your name?")
            == .other(OtherRequest(id: "srq-3", sessionID: "rt", method: "setup_beat", kind: .setupBeat, text: "Your name?")))
        #expect(decode("srq-4", "mcp.future_consent", "message", "Allow it?")
            == .other(OtherRequest(id: "srq-4", sessionID: "rt", method: "mcp.future_consent", kind: .unknown, text: "Allow it?")))
    }

    @Test("answering another request: words, or a decline each kind understands")
    func otherAnswers() async throws {
        let h = GatewayClientTests.Harness()
        let socket = try await h.connect()
        let unknown = OtherRequest(id: "srq-u", sessionID: "rt", method: "future", kind: .unknown)
        let theme = OtherRequest(id: "srq-t", sessionID: "rt", method: "theme.pick", kind: .themePick)
        let beat = OtherRequest(id: "srq-b", sessionID: "rt", method: "setup_beat", kind: .setupBeat)
        try await h.client.answer(unknown, value: "yes")
        try await h.client.answer(unknown, value: nil)
        try await h.client.answer(theme, value: nil)
        try await h.client.answer(beat, value: nil)
        try await eventually("four answers") { socket.sent.count == 5 }
        #expect(socket.sent[1] == #"{"id":"srq-u","jsonrpc":"2.0","result":{"value":"yes"}}"# + "\n")
        #expect(socket.sent[2] == #"{"error":{"code":4404,"message":"not shown"},"id":"srq-u","jsonrpc":"2.0"}"# + "\n")
        #expect(socket.sent[3] == #"{"id":"srq-t","jsonrpc":"2.0","result":{"cancelled":true}}"# + "\n")
        #expect(socket.sent[4] == #"{"id":"srq-b","jsonrpc":"2.0","result":{}}"# + "\n")
        await h.client.stop()
    }
}
