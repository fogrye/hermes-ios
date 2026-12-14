import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// Chat control over the socket: encoding of each request and decoding of answers captured from a live Hermes 0.22.7
/// dashboard (`Fixtures/chatpower-*.json`).
@Suite("GatewayClient – chat control", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientChatControlTests {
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

    private func replyError(_ socket: FakeWebSocket, id: Int, code: Int, message: String) {
        socket.push(#"{"jsonrpc":"2.0","id":\#(id),"error":{"code":\#(code),"message":"\#(message)"}}"#)
    }

    /// The captured answer as one line (a frame is one line on the wire; the fixtures are pretty-printed).
    private func fixture(_ name: String) throws -> String {
        let value = try JSONDecoder().decode(JSONValue.self, from: Fixture.data("chatpower-\(name).json"))
        return try #require(String(data: JSONEncoder().encode(value), encoding: .utf8))
    }

    // MARK: Steering

    @Test("steer carries session id and text and decodes queued / rejected")
    func steering() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let steer = h.client.steer(runtimeID: "rt1", text: "mention apples")
        let one = try await nextFrame(socket, method: "session.steer")
        #expect(one.params == .object(["session_id": .string("rt1"), "text": .string("mention apples")]))
        reply(socket, id: one.id, result: #"{"status":"queued","text":"mention apples"}"#)
        #expect(try await steer == .queued)

        async let idle = h.client.steer(runtimeID: "rt1", text: "idle")
        let two = try await nextFrame(socket, method: "session.steer", number: 2)
        reply(socket, id: two.id, result: #"{"status":"rejected","text":"idle"}"#)
        #expect(try await idle == .rejected)
        await h.client.stop()
    }

    // MARK: Rewind

    @Test("a truncating submit sends the row id, confirm_truncate and confirm_empty_truncate, and reads the survivors")
    func truncatingSubmit() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let receipt = h.client.submit(runtimeID: "rt1", text: "three", truncating: Truncation(rowID: 36), submissionID: "s-36")
        let sent = try await nextFrame(socket, method: "prompt.submit")
        #expect(sent.params == .object([
            "session_id": .string("rt1"), "text": .string("three"), "submission_id": .string("s-36"),
            "truncate_before_row_id": .number(36), "confirm_truncate": .bool(true), "confirm_empty_truncate": .bool(true),
        ]))
        reply(socket, id: sent.id, result: try fixture("submit-truncate"))
        let result = try await receipt
        #expect(result.status == .streaming)
        #expect(result.userRowID == 38)
        #expect(result.survivorUserRowIDs == [32, 34])
        await h.client.stop()
    }

    @Test("a confirmed deep cut adds confirm_deep_truncate; a server that rejects the field gets it without")
    func deepCut() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let receipt = h.client.submit(
            runtimeID: "rt1", text: "TWO", truncating: Truncation(rowID: 34, confirmedDeep: true), submissionID: "s-34"
        )
        let first = try await nextFrame(socket, method: "prompt.submit")
        #expect(first.params["confirm_deep_truncate"] == .bool(true))
        replyError(socket, id: first.id, code: 4000, message: "invalid params for prompt.submit: confirm_deep_truncate: extra")
        let second = try await nextFrame(socket, method: "prompt.submit", number: 2)
        #expect(second.params["confirm_deep_truncate"] == nil)
        #expect(second.params["submission_id"] == .string("s-34"))
        #expect(second.params["truncate_before_row_id"] == .number(34))
        reply(socket, id: second.id, result: #"{"status":"streaming","user_row_id":40,"survivor_user_row_ids":[32,null]}"#)
        #expect(try await receipt.survivorUserRowIDs == [32, nil])
        await h.client.stop()
    }

    @Test("voice origins add their prompt.submit params")
    func voiceOrigins() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let typed = h.client.submit(runtimeID: "rt1", text: "a", origin: .typed, submissionID: "t1")
        let first = try await nextFrame(socket, method: "prompt.submit")
        #expect(first.params == .object(["session_id": .string("rt1"), "text": .string("a"), "submission_id": .string("t1")]))
        reply(socket, id: first.id, result: #"{"status":"streaming"}"#)
        _ = try await typed

        async let spoken = h.client.submit(runtimeID: "rt1", text: "b", origin: .voice(interrupted: true))
        let second = try await nextFrame(socket, method: "prompt.submit", number: 2)
        #expect(second.params["voice_turn"] == .bool(true))
        #expect(second.params["interrupted"] == .bool(true))
        reply(socket, id: second.id, result: #"{"status":"streaming"}"#)
        _ = try await spoken

        async let plainVoice = h.client.submit(runtimeID: "rt1", text: "c", origin: .voice(interrupted: false))
        let third = try await nextFrame(socket, method: "prompt.submit", number: 3)
        #expect(third.params["voice_turn"] == .bool(true))
        #expect(third.params["interrupted"] == nil)
        reply(socket, id: third.id, result: #"{"status":"streaming"}"#)
        _ = try await plainVoice

        let context = String(repeating: "x", count: 7000)
        async let live = h.client.submit(runtimeID: "rt1", text: "d", origin: .voiceLive(context: context))
        let fourth = try await nextFrame(socket, method: "prompt.submit", number: 4)
        #expect(fourth.params["surface"] == .string("voice-live"))
        #expect(fourth.params["voice_context"] == .string(String(repeating: "x", count: 6000)))
        #expect(fourth.params["voice_turn"] == nil)
        reply(socket, id: fourth.id, result: #"{"status":"streaming"}"#)
        _ = try await live
        await h.client.stop()
    }

    @Test("a server that rejects the voice params gets the turn as typed")
    func voiceRetry() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let receipt = h.client.submit(runtimeID: "rt1", text: "hi", origin: .voice(interrupted: false), submissionID: "v1")
        let first = try await nextFrame(socket, method: "prompt.submit")
        replyError(socket, id: first.id, code: 4000, message: "invalid params for prompt.submit: voice_turn: extra")
        let second = try await nextFrame(socket, method: "prompt.submit", number: 2)
        #expect(second.params == .object(["session_id": .string("rt1"), "text": .string("hi"), "submission_id": .string("v1")]))
        reply(socket, id: second.id, result: #"{"status":"streaming","user_row_id":5}"#)
        #expect(try await receipt.userRowID == 5)
        await h.client.stop()
    }

    @Test("a stale row id surfaces the server's 4018")
    func staleRow() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let receipt = h.client.submit(runtimeID: "rt1", text: "x", truncating: Truncation(rowID: 1), submissionID: "s-1")
        let sent = try await nextFrame(socket, method: "prompt.submit")
        replyError(socket, id: sent.id, code: 4018, message: "target user message is no longer in session history")
        do {
            _ = try await receipt
            fail("the stale row must fail")
        } catch {
            #expect(error as? GatewayError == .rpc(code: 4018, message: "target user message is no longer in session history"))
        }
        await h.client.stop()
    }

    @Test("undo is session.undo and reports how many messages went")
    func undo() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let removed = h.client.undo(runtimeID: "rt1")
        let sent = try await nextFrame(socket, method: "session.undo")
        #expect(sent.params == .object(["session_id": .string("rt1"), "intent": .string("undo")]))
        reply(socket, id: sent.id, result: #"{"removed":2}"#)
        #expect(try await removed == 2)
        await h.client.stop()
    }

    // MARK: Compression and branches

    @Test("compress sends the focus topic and decodes the summary of a no-op run")
    func compress() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.compress(runtimeID: "rt1", focus: "the build")
        let sent = try await nextFrame(socket, method: "session.compress")
        #expect(sent.params == .object(["session_id": .string("rt1"), "focus_topic": .string("the build")]))
        reply(socket, id: sent.id, result: try fixture("compress-noop"))
        let compression = try await result
        #expect(compression.noop)
        #expect(!compression.changedTranscript)
        #expect(compression.headline == "No changes from compression: 6 messages")
        #expect(compression.beforeTokens == 12071 && compression.afterTokens == 12071)
        #expect(compression.summary.contains("Approx request size"))
        await h.client.stop()
    }

    @Test("compress without a focus sends only the session id")
    func compressWithoutFocus() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.compress(runtimeID: "rt1", focus: "")
        let sent = try await nextFrame(socket, method: "session.compress")
        #expect(sent.params == .object(["session_id": .string("rt1")]))
        let answer = #"{"status":"compressed","removed":4,"before_messages":10,"after_messages":6,"#
            + #""summary":{"headline":"Compressed: 10 → 6 messages","token_line":"~9,000 → ~5,000 tokens"}}"#
        reply(socket, id: sent.id, result: answer)
        let compression = try await result
        #expect(compression.changedTranscript)
        #expect(compression.removedMessages == 4)
        #expect(compression.afterMessages == 6)
        await h.client.stop()
    }

    @Test("branch of the whole chat is session.branch_whole; a prefix is session.branch with count")
    func branch() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let whole = h.client.branch(runtimeID: "rt1", messageCount: nil)
        let one = try await nextFrame(socket, method: "session.branch_whole")
        #expect(one.params == .object(["session_id": .string("rt1")]))
        reply(socket, id: one.id, result: try fixture("branch"))
        let child = try await whole
        #expect(child.runtimeID == "d1584133")
        #expect(child.storedID == "20261106_010332_656826")
        #expect(child.parentID == "20261106_010330_4d0bc4")
        #expect(child.messageCount == 2)

        async let prefix = h.client.branch(runtimeID: "rt1", messageCount: 2)
        let two = try await nextFrame(socket, method: "session.branch")
        #expect(two.params == .object(["session_id": .string("rt1"), "count": .number(2)]))
        reply(socket, id: two.id, result: try fixture("branch"))
        #expect(try await prefix.messageCount == 2)
        await h.client.stop()
    }

    // MARK: Context usage

    @Test("usage and the context breakdown decode into a meter")
    func contextMeter() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let usage = h.client.usage(runtimeID: "rt1")
        let one = try await nextFrame(socket, method: "session.usage")
        reply(socket, id: one.id, result: try fixture("session-usage"))
        let counters = try await usage
        #expect(counters.calls == 3)
        #expect(counters.meter == nil, "the mock provider reports no window")

        async let breakdown = h.client.contextBreakdown(runtimeID: "rt1")
        let two = try await nextFrame(socket, method: "session.context_breakdown")
        reply(socket, id: two.id, result: try fixture("context-breakdown"))
        let split = try await breakdown
        #expect(split.categories.map(\.id) == ["system_prompt", "tool_definitions", "subagent_definitions", "conversation"])
        #expect(split.categories.first?.tokens == 2498)
        let meter = try #require(split.meter)
        #expect(meter.tokensLabel == "~13K / 256K")
        #expect(meter.percent == 5)
        await h.client.stop()
    }

    // MARK: Slash commands

    @Test("the catalog decodes categories, skills, aliases and the desktop dispositions")
    func catalog() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let catalog = h.client.commandCatalog(runtimeID: "rt1", profile: nil)
        let sent = try await nextFrame(socket, method: "commands.catalog")
        #expect(sent.params == .object(["session_id": .string("rt1")]))
        reply(socket, id: sent.id, result: try fixture("commands-catalog"))
        let loaded = try await catalog
        let entries = loaded.entries
        #expect(loaded.entry(forCommand: "/reset")?.command == "/new", "an alias in `canon` resolves to its command")
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.command, $0) })
        #expect(byName["/retry"]?.category == "Session")
        #expect(byName["/retry"]?.kind == .command)
        #expect(byName["/reset"] == nil, "the catalog lists /new once; its aliases only appear in `canon`")
        #expect(byName["/new"]?.isAlias == false)
        #expect(byName["/clear"]?.desktopDisposition == "terminal")
        #expect(byName["/reasoning"]?.argumentMode == .options)
        let skill = try #require(byName["/apple-notes"])
        #expect(skill.kind == .skill && skill.usage == 7 && skill.origin == "bundled")
        #expect(skill.category == nil)
        await h.client.stop()
    }

    @Test("a chat without a session asks for the profile's catalog and completions")
    func profileScope() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let catalog = h.client.commandCatalog(runtimeID: nil, profile: "scout")
        let one = try await nextFrame(socket, method: "commands.catalog")
        #expect(one.params == .object(["profile": .string("scout")]))
        reply(socket, id: one.id, result: #"{"pairs":[],"categories":[]}"#)
        #expect(try await catalog.entries.isEmpty)

        async let completions = h.client.completeSlash(text: "/re", runtimeID: nil, profile: "scout", cwd: nil)
        let two = try await nextFrame(socket, method: "complete.slash")
        #expect(two.params == .object(["profile": .string("scout"), "text": .string("/re")]))
        reply(socket, id: two.id, result: try fixture("complete-slash-re"))
        let result = try await completions
        #expect(result.replaceFrom == 1)
        #expect(result.items.first { $0.text == "retry" }?.display == "/retry")
        #expect(result.items.allSatisfy { $0.kind == .command })
        await h.client.stop()
    }

    @Test("argument completions come back as options with the column they replace from")
    func argumentCompletions() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let completions = h.client.completeSlash(text: "/reasoning h", runtimeID: "rt1", profile: nil, cwd: nil)
        let sent = try await nextFrame(socket, method: "complete.slash")
        #expect(sent.params == .object(["session_id": .string("rt1"), "text": .string("/reasoning h")]))
        reply(socket, id: sent.id, result: try fixture("complete-slash-args"))
        let result = try await completions
        #expect(result.replaceFrom == 11)
        #expect(result.items.map(\.text) == ["high", "hide"])
        #expect(result.items.allSatisfy { $0.kind == .option })
        await h.client.stop()
    }

    @Test("@ completions decode files, folders and starters")
    func pathCompletions() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let starters = h.client.completePath(word: "@", runtimeID: "rt1", profile: nil, cwd: nil)
        let one = try await nextFrame(socket, method: "complete.path")
        #expect(one.params == .object(["session_id": .string("rt1"), "word": .string("@")]))
        reply(socket, id: one.id, result: try fixture("complete-path-root"))
        let root = try await starters
        #expect(root.map(\.text).prefix(4) == ["@diff", "@staged", "@file:", "@folder:"])
        #expect(root.first { $0.text == "@file:" }?.isIncomplete == true)

        async let files = h.client.completePath(word: "@file:hermes-ios/READ", runtimeID: "rt1", profile: nil, cwd: nil)
        let two = try await nextFrame(socket, method: "complete.path", number: 2)
        reply(socket, id: two.id, result: try fixture("complete-path-file"))
        let found = try await files
        #expect(found.map(\.text) == ["@file:hermes-ios/README.md"])
        #expect(found.first?.isFolder == false)
        #expect(PathSuggestion(text: "@folder:Sources/", display: "Sources/").isFolder)
        await h.client.stop()
    }

    @Test("a new chat names its folder (deliberate: cwd_explicit), a started chat names only its session")
    func completionsCarryTheFolder() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let fresh = h.client.completePath(word: "@file:", runtimeID: nil, profile: "scout", cwd: "/work/beacon")
        let one = try await nextFrame(socket, method: "complete.path")
        #expect(
            one.params == .object([
                "profile": .string("scout"), "cwd": .string("/work/beacon"), "cwd_explicit": .bool(true), "word": .string("@file:"),
            ])
        )
        reply(socket, id: one.id, result: #"{"items":[]}"#)
        _ = try await fresh

        async let started = h.client.completePath(word: "@file:", runtimeID: "rt1", profile: "scout", cwd: "/work/beacon")
        let two = try await nextFrame(socket, method: "complete.path", number: 2)
        #expect(two.params == .object(["session_id": .string("rt1"), "word": .string("@file:")]))
        reply(socket, id: two.id, result: #"{"items":[]}"#)
        _ = try await started

        async let slash = h.client.completeSlash(text: "/re", runtimeID: nil, profile: nil, cwd: "/work/beacon")
        let three = try await nextFrame(socket, method: "complete.slash")
        #expect(three.params == .object(["cwd": .string("/work/beacon"), "cwd_explicit": .bool(true), "text": .string("/re")]))
        reply(socket, id: three.id, result: try fixture("complete-slash-re"))
        _ = try await slash
        await h.client.stop()
    }

    @Test("slash.exec output, send and prefill directives decode")
    func slashExec() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let status = h.client.runSlash(runtimeID: "rt1", name: "status", argument: "")
        let one = try await nextFrame(socket, method: "slash.exec")
        #expect(one.params == .object(["session_id": .string("rt1"), "command": .string("status")]))
        reply(socket, id: one.id, result: try fixture("slash-exec-output"))
        guard case let .output(text) = try await status else { return fail("output expected") }
        #expect(text.hasPrefix("Hermes TUI Status"))

        async let retry = h.client.runSlash(runtimeID: "rt1", name: "retry", argument: "")
        let two = try await nextFrame(socket, method: "slash.exec", number: 2)
        reply(socket, id: two.id, result: try fixture("slash-exec-send"))
        #expect(try await retry == .send(message: "gamma", notice: nil))

        async let undo = h.client.runSlash(runtimeID: "rt1", name: "undo", argument: "")
        let three = try await nextFrame(socket, method: "slash.exec", number: 3)
        reply(socket, id: three.id, result: try fixture("slash-exec-prefill"))
        guard case let .prefill(message, notice) = try await undo else { return fail("prefill expected") }
        #expect(message == "beta")
        #expect(notice?.hasPrefix("↶ Undid 1 turn") == true)
        await h.client.stop()
    }

    @Test("a skill is not the slash worker's: slash.exec fails, command.dispatch answers with the skill")
    func skillFallback() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let outcome = h.client.runSlash(runtimeID: "rt1", name: "apple-notes", argument: "list my notes")
        let exec = try await nextFrame(socket, method: "slash.exec")
        #expect(exec.params["command"] == .string("apple-notes list my notes"))
        replyError(socket, id: exec.id, code: 4018, message: "skill command: use command.dispatch for /apple-notes")
        let dispatch = try await nextFrame(socket, method: "command.dispatch")
        #expect(dispatch.params == .object([
            "session_id": .string("rt1"), "name": .string("apple-notes"), "arg": .string("list my notes"),
        ]))
        reply(socket, id: dispatch.id, result: try fixture("dispatch-skill"))
        guard case let .skill(message, display, name) = try await outcome else { return fail("skill expected") }
        #expect(message.hasPrefix("[IMPORTANT: The user has invoked the \"apple-notes\" skill"))
        #expect(display == "/apple-notes list my notes")
        #expect(name == "apple-notes")
        await h.client.stop()
    }

    @Test("an unknown command keeps the worker's error when dispatch only says it is not a command")
    func unknownCommand() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let outcome = h.client.runSlash(runtimeID: "rt1", name: "nosuch", argument: "")
        let exec = try await nextFrame(socket, method: "slash.exec")
        replyError(socket, id: exec.id, code: 5030, message: "slash worker timed out")
        let dispatch = try await nextFrame(socket, method: "command.dispatch")
        replyError(socket, id: dispatch.id, code: 4018, message: "not a quick/plugin/bundle/skill command: nosuch")
        do {
            _ = try await outcome
            fail("the worker's failure must surface")
        } catch {
            #expect(error as? GatewayError == .rpc(code: 5030, message: "slash worker timed out"))
        }
        await h.client.stop()
    }

    @Test("a host image is re-queued with image.attach and its path")
    func attachHostImage() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let done: Void = h.client.attachHostImage(runtimeID: "rt1", path: "/home/.hermes/images/upload_x.png")
        let sent = try await nextFrame(socket, method: "image.attach")
        #expect(sent.params == .object(["session_id": .string("rt1"), "path": .string("/home/.hermes/images/upload_x.png")]))
        reply(socket, id: sent.id, result: #"{"attached":true,"path":"/home/.hermes/images/upload_x.png"}"#)
        try await done
        await h.client.stop()
    }
}
