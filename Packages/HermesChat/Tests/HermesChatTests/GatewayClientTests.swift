import Foundation
import HermesCore
import Synchronization
import Testing
@testable import HermesGateway

/// GatewayClient against a scripted fake socket; delays are driven by `ManualSleeper`.
@Suite("GatewayClient", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientTests {
    final class Harness: Sendable {
        let sockets = FakeSocketFactory()
        let sleeper = ManualSleeper()
        let clock = TestClock()
        let urls = Counter()
        let client: GatewayClient

        init(timing: GatewayClient.Timing = Harness.defaultTiming(), jitter: Double = 0) {
            let sockets = sockets
            let sleeper = sleeper
            let clock = clock
            let urls = urls
            client = GatewayClient(
                connectionURL: { URL(string: "wss://host.example/api/ws?ticket=t\(urls.next())")! },
                transportFactory: sockets.factory,
                timing: timing,
                now: { clock.now },
                sleep: { try await sleeper.sleep($0) },
                jitter: { jitter }
            )
        }

        /// Distinct durations so a test can tell which sleeper is which; no heartbeat unless a test opts in.
        static func defaultTiming() -> GatewayClient.Timing {
            var timing = GatewayClient.Timing()
            timing.requestTimeout = .seconds(7000)
            timing.connectWait = .seconds(8000)
            timing.readyTimeout = .seconds(9000)
            timing.heartbeatInterval = nil
            return timing
        }

        /// Starts the client and waits for the handshake to finish; returns the first socket.
        func connect() async throws -> FakeWebSocket {
            await client.start()
            try await eventually("first socket") { !self.sockets.sockets.isEmpty }
            let socket = sockets.sockets[0]
            try await eventually("capabilities frame") { !socket.sent.isEmpty }
            return socket
        }
    }

    private func request(_ socket: FakeWebSocket, method: String) async throws -> (id: Int, params: JSONValue) {
        try await eventually("\(method) frame") { socket.sentFrame(method: method) != nil }
        let frame = try #require(socket.sentFrame(method: method))
        return (try #require(frame["id"]?.intValue), frame["params"] ?? .null)
    }

    private func reply(_ socket: FakeWebSocket, id: Int, result: String) {
        socket.push(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#)
    }

    // MARK: handshake

    @Test("handshake: waits for gateway.ready, then sends client.capabilities first")
    func handshake() async throws {
        let h = Harness()
        h.sockets.setAutoReady(false)
        await h.client.start()
        try await eventually("socket") { !h.sockets.sockets.isEmpty }
        let socket = h.sockets.sockets[0]
        #expect(socket.url.absoluteString == "wss://host.example/api/ws?ticket=t1")
        // Nothing is sent before the server says ready.
        #expect(socket.sent.isEmpty)
        socket.pushReady()
        try await eventually("capabilities") { !socket.sent.isEmpty }
        #expect(socket.sent == [#"{"id":1,"jsonrpc":"2.0","method":"client.capabilities","params":{"server_requests":true}}"# + "\n"])
        await h.client.stop()
    }

    @Test("connection states replay the current state and report the lifecycle")
    func states() async throws {
        let h = Harness()
        var iterator = h.client.connectionStates().makeAsyncIterator()
        #expect(await iterator.next() == .disconnected)
        _ = try await h.connect()
        #expect(await iterator.next() == .connecting)
        #expect(await iterator.next() == .connected)

        // A late subscriber sees the current state first.
        var late = h.client.connectionStates().makeAsyncIterator()
        #expect(await late.next() == .connected)
        await h.client.stop()
        #expect(await iterator.next() == .disconnected)
    }

    @Test("ready timeout closes the socket and schedules a reconnect")
    func readyTimeout() async throws {
        let h = Harness()
        h.sockets.setAutoReady(false)
        await h.client.start()
        try await h.sleeper.waitForSleeper(.seconds(9000))
        h.sleeper.release(.seconds(9000))
        try await h.sleeper.waitForSleeper(.seconds(1))
        #expect(h.sockets.sockets[0].isClosed)
        await h.client.stop()
    }

    // MARK: requests

    @Test("responses are correlated by id even when they arrive out of order")
    func outOfOrderResponses() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let session = h.client.createSession(profile: "default", title: nil, hidden: false)
        async let bots = h.client.listBots()
        let create = try await request(socket, method: "session.create")
        let list = try await request(socket, method: "profiles.list")
        #expect(create.id != list.id)

        reply(socket, id: list.id, result: #"{"profiles":[{"name":"default","display_name":"","is_default":true,"has_avatar":false}]}"#)
        reply(socket, id: create.id, result: #"{"session_id":"rt1","stored_session_id":"20261105_x","info":{"model":"m"}}"#)

        let live = try await session
        #expect(live == LiveSession(runtimeID: "rt1", storedID: "20261105_x", running: false, model: "m"))
        let profiles = try await bots
        #expect(profiles.map(\.name) == ["default"])
        #expect(profiles[0].title == "Hermes")
        await h.client.stop()
    }

    @Test("an error response becomes GatewayError.rpc")
    func rpcError() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let result = Task { [client = h.client] in try await client.interrupt(runtimeID: "nope") }
        let sent = try await request(socket, method: "session.interrupt")
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"error":{"code":4001,"message":"session not found"}}"#)
        await #expect(throws: GatewayError.rpc(code: 4001, message: "session not found")) { try await result.value }
        await h.client.stop()
    }

    @Test("a request that gets no response times out after the request timeout")
    func timeout() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let result = Task { [client = h.client] in try await client.submit(runtimeID: "rt", text: "hi") }
        _ = try await request(socket, method: "prompt.submit")
        try await h.sleeper.waitForSleeper(.seconds(7000))
        h.sleeper.release(.seconds(7000))
        await #expect(throws: GatewayError.timeout(method: "prompt.submit")) { try await result.value }
        await h.client.stop()
    }

    @Test("late response after a timeout is ignored")
    func lateResponse() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let result = Task { [client = h.client] in try await client.submit(runtimeID: "rt", text: "hi") }
        let sent = try await request(socket, method: "prompt.submit")
        try await h.sleeper.waitForSleeper(.seconds(7000))
        h.sleeper.release(.seconds(7000))
        _ = try? await result.value
        reply(socket, id: sent.id, result: #"{"status":"streaming"}"#)
        // The connection stays healthy: a following request still works.
        async let next: SubmitReceipt = h.client.submit(runtimeID: "rt", text: "again")
        try await eventually("second submit") { socket.sentObjects.filter { $0["method"]?.stringValue == "prompt.submit" }.count == 2 }
        let second = socket.sentObjects.last { $0["method"]?.stringValue == "prompt.submit" }
        reply(socket, id: try #require(second?["id"]?.intValue), result: #"{"status":"queued","user_row_id":9}"#)
        #expect(try await next == SubmitReceipt(status: .queued, userRowID: 9))
        await h.client.stop()
    }

    @Test("method params match the backend contract")
    func methodParams() async throws {
        let h = Harness()
        let socket = try await h.connect()

        async let hidden = h.client.createSession(profile: "bot", title: "Bot Chat", hidden: true)
        var sent = try await request(socket, method: "session.create")
        #expect(sent.params == .object([
            "source": .string("gui"), "profile": .string("bot"), "title": .string("Bot Chat"),
            "hidden": .bool(true), "follow_profile_config": .bool(true),
        ]))
        reply(socket, id: sent.id, result: #"{"session_id":"rt","stored_session_id":"st"}"#)
        _ = try await hidden

        async let plain = h.client.createSession(profile: nil, title: nil, hidden: false)
        try await eventually("second create") { socket.sentObjects.filter { $0["method"]?.stringValue == "session.create" }.count == 2 }
        let second = try #require(socket.sentObjects.last { $0["method"]?.stringValue == "session.create" })
        #expect(second["params"] == .object(["source": .string("gui")]))
        reply(socket, id: try #require(second["id"]?.intValue), result: #"{"session_id":"rt2"}"#)
        #expect(try await plain.storedID == "rt2")   // falls back to the runtime id when no stored id is reported

        async let resumed = h.client.resumeSession(storedID: "stored-1", profile: "p")
        sent = try await request(socket, method: "session.resume")
        #expect(sent.params == .object(["session_id": .string("stored-1"), "profile": .string("p")]))
        reply(socket, id: sent.id, result: #"{"session_id":"rt3","running":true,"info":{"model":"x"}}"#)
        #expect(try await resumed == LiveSession(runtimeID: "rt3", storedID: "stored-1", running: true, model: "x"))

        async let attached = h.client.attachImage(runtimeID: "rt3", data: Data([1, 2, 3]), filename: "a.jpg")
        sent = try await request(socket, method: "image.attach_bytes")
        #expect(sent.params == .object([
            "session_id": .string("rt3"), "content_base64": .string("AQID"), "filename": .string("a.jpg"),
        ]))
        reply(socket, id: sent.id, result: #"{"attached":true,"path":"/h/images/upload_1.png","name":"upload_1.png"}"#)
        #expect(try await attached == AttachedImage(path: "/h/images/upload_1.png", name: "upload_1.png"))

        async let file = h.client.attachFile(runtimeID: "rt3", data: Data("hi".utf8), mimeType: "text/plain", filename: "n.txt")
        sent = try await request(socket, method: "file.attach")
        #expect(sent.params == .object([
            "session_id": .string("rt3"), "data_url": .string("data:text/plain;base64,aGk="), "name": .string("n.txt"),
        ]))
        reply(socket, id: sent.id, result: #"{"attached":true,"name":"n.txt","path":"/h/a/n.txt","ref_text":"@file:/h/a/n.txt"}"#)
        #expect(try await file == AttachedFile(path: "/h/a/n.txt", name: "n.txt", refText: "@file:/h/a/n.txt"))

        async let detach: Void = h.client.detachImage(runtimeID: "rt3", path: "/h/images/upload_1.png")
        sent = try await request(socket, method: "image.detach")
        #expect(sent.params == .object(["session_id": .string("rt3"), "path": .string("/h/images/upload_1.png")]))
        reply(socket, id: sent.id, result: "{}")
        try await detach
        await h.client.stop()
    }

    @Test("botAvatar decodes the data URL, or returns nil when not found")
    func avatars() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let found = h.client.botAvatar(profile: "bot")
        var sent = try await request(socket, method: "profiles.get_asset")
        #expect(sent.params == .object(["name": .string("bot"), "asset": .string("avatar")]))
        reply(socket, id: sent.id, result: #"{"found":true,"mime":"image/png","data":"data:image/png;base64,AQID"}"#)
        #expect(try await found == Data([1, 2, 3]))

        async let missing = h.client.botAvatar(profile: "other")
        try await eventually("second asset request") {
            socket.sentObjects.filter { $0["method"]?.stringValue == "profiles.get_asset" }.count == 2
        }
        sent = (try #require(socket.sentObjects.last { $0["method"]?.stringValue == "profiles.get_asset" }?["id"]?.intValue), .null)
        reply(socket, id: sent.id, result: #"{"found":false}"#)
        #expect(try await missing == nil)
        await h.client.stop()
    }

    @Test("requests before start() fail with notConnected")
    func notStarted() async {
        let h = Harness()
        await #expect(throws: GatewayError.notConnected) { try await h.client.listBots() }
    }

    @Test("stop() fails in-flight requests and reports disconnected")
    func stopFailsPending() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let result = Task { [client = h.client] in try await client.listBots() }
        _ = try await request(socket, method: "profiles.list")
        await h.client.stop()
        await #expect(throws: GatewayError.notConnected) { try await result.value }
        #expect(socket.isClosed)
    }

    // MARK: events and server requests

    @Test("events are multicast to independent subscribers; one WS message may carry several frames")
    func multicast() async throws {
        let h = Harness()
        var first = h.client.events().makeAsyncIterator()
        let secondStream = h.client.events()
        var second = secondStream.makeAsyncIterator()
        let socket = try await h.connect()
        #expect(await first.next()?.kind == .gatewayReady)
        #expect(await second.next()?.kind == .gatewayReady)

        socket.push("""
        {"jsonrpc":"2.0","method":"event","params":{"type":"message.start","session_id":"s","payload":{"turn_id":"t"},"seq":1}}
        {"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"s","payload":{"text":"hi","segment":0},"seq":2}}
        """)
        for iterator in [0, 1] {
            var events: [GatewayEvent] = []
            for _ in 0..<2 {
                let event = iterator == 0 ? await first.next() : await second.next()
                events.append(try #require(event))
            }
            #expect(events.map(\.seq) == [1, 2])
            #expect(events[1].kind == .messageDelta(text: "hi", segment: 0, turnID: nil))
        }
        await h.client.stop()
    }

    @Test("terminated subscribers are removed")
    func subscriberCleanup() async throws {
        let hub = Broadcaster<Int>()
        let first = Task { for await _ in hub.stream() {} }
        let second = Task { for await _ in hub.stream() {} }
        try await eventually("two subscribers") { hub.subscriberCount == 2 }
        first.cancel()
        try await eventually("one subscriber left") { hub.subscriberCount == 1 }
        second.cancel()
        try await eventually("no subscribers left") { hub.subscriberCount == 0 }
    }

    @Test("approval: server request is surfaced and the answer is the exact JSON-RPC result")
    func approvalAnswer() async throws {
        let h = Harness()
        var requests = h.client.serverRequests().makeAsyncIterator()
        let socket = try await h.connect()
        socket.push(
            #"{"jsonrpc":"2.0","id":"srq-aaaaaaaaaaaa","method":"approval","params":{"session_id":"rt","#
                + #""request_id":"r1","command":"rm -rf x","description":"delete","choices":["once","deny"]}}"#
        )
        guard case let .approval(request)? = await requests.next() else { return fail("approval expected") }
        #expect(request.id == "srq-aaaaaaaaaaaa")
        #expect(request.command == "rm -rf x")
        #expect(request.sessionID == "rt")

        try await h.client.answer(request, choice: .always)
        try await eventually("answer frame") { socket.sent.count == 2 }
        #expect(socket.sent[1] == #"{"id":"srq-aaaaaaaaaaaa","jsonrpc":"2.0","result":{"choice":"always"}}"# + "\n")
        await h.client.stop()
    }

    @Test("clarify: answers frame, and an empty result cancels")
    func clarifyAnswer() async throws {
        let h = Harness()
        var requests = h.client.serverRequests().makeAsyncIterator()
        let socket = try await h.connect()
        socket.push(
            #"{"jsonrpc":"2.0","id":"srq-bbbbbbbbbbbb","method":"clarify","params":{"session_id":"rt","#
                + #""questions":[{"qid":"q1","question":"Which?","choices":["a","b"],"multi_select":false}]}}"#
        )
        guard case let .clarify(request)? = await requests.next() else { return fail("clarify expected") }
        #expect(request.questions == [ClarifyQuestion(id: "q1", question: "Which?", choices: ["a", "b"], multiSelect: false)])

        try await h.client.answer(request, answers: ["q1": "a"])
        try await h.client.answer(request, answers: nil)
        try await eventually("two answers") { socket.sent.count == 3 }
        #expect(socket.sent[1] == #"{"id":"srq-bbbbbbbbbbbb","jsonrpc":"2.0","result":{"answers":{"q1":"a"}}}"# + "\n")
        #expect(socket.sent[2] == #"{"id":"srq-bbbbbbbbbbbb","jsonrpc":"2.0","result":{}}"# + "\n")
        await h.client.stop()
    }

    @Test("unsupported server-request methods are answered with -32601 right away")
    func unsupportedServerRequest() async throws {
        let h = Harness()
        let socket = try await h.connect()
        socket.push(#"{"jsonrpc":"2.0","id":"srq-cccccccccccc","method":"terminal.read","params":{"session_id":"rt"}}"#)
        try await eventually("error reply") { socket.sent.count == 2 }
        #expect(socket.sent[1] == #"{"error":{"code":-32601,"message":"unsupported"},"id":"srq-cccccccccccc","jsonrpc":"2.0"}"# + "\n")
        await h.client.stop()
    }

    @Test("answering while disconnected throws notConnected")
    func answerOffline() async {
        let h = Harness()
        let request = ApprovalRequest(id: "srq-x", sessionID: nil, command: "", description: "", choices: [.once], toolName: nil)
        await #expect(throws: GatewayError.notConnected) { try await h.client.answer(request, choice: .once) }
    }

    // MARK: reconnect

    @Test("socket loss: backoff 1,2,4… with a fresh URL per attempt, pending requests fail, state is reported")
    func reconnect() async throws {
        let h = Harness()
        h.sleeper.setAutoRelease { $0 < .seconds(100) }
        var states = h.client.connectionStates().makeAsyncIterator()
        #expect(await states.next() == .disconnected)
        let first = try await h.connect()
        #expect(await states.next() == .connecting)
        #expect(await states.next() == .connected)

        let doomed = Task { [client = h.client] in try await client.listBots() }
        _ = try await request(first, method: "profiles.list")

        h.sockets.failNext(2)   // the next two connection attempts fail outright
        first.close()
        await #expect(throws: GatewayError.closed(code: 1006)) { try await doomed.value }

        #expect(await states.next() == .reconnecting(attempt: 1, retryIn: 1))
        #expect(await states.next() == .reconnecting(attempt: 2, retryIn: 2))
        #expect(await states.next() == .reconnecting(attempt: 3, retryIn: 4))
        #expect(await states.next() == .connected)

        #expect(h.sleeper.recorded == [.seconds(1), .seconds(2), .seconds(4)])
        try await eventually("second socket") { h.sockets.sockets.count == 2 }
        let urls = h.sockets.sockets.map(\.url.absoluteString)
        #expect(urls == ["wss://host.example/api/ws?ticket=t1", "wss://host.example/api/ws?ticket=t4"])
        let second = h.sockets.sockets[1]
        try await eventually("capabilities again") { second.sentFrame(method: "client.capabilities") != nil }
        await h.client.stop()
    }

    @Test("connectionRequest: the upgrade request, proxy Cookie header included, reaches the socket factory on every attempt")
    func upgradeRequestCarriesHeaders() async throws {
        let sockets = FakeSocketFactory()
        let sleeper = ManualSleeper()
        sleeper.setAutoRelease { $0 < .seconds(100) }
        var timing = Harness.defaultTiming()
        timing.heartbeatInterval = nil
        let client = GatewayClient(
            connectionRequest: {
                var request = URLRequest(url: URL(string: "wss://hermes.example.com/api/ws?ticket=T")!)
                request.setValue("authelia_session=abc", forHTTPHeaderField: "Cookie")
                return request
            },
            requestTransportFactory: sockets.requestFactory,
            timing: timing,
            sleep: { try await sleeper.sleep($0) },
            jitter: { 0 }
        )
        await client.start()
        try await eventually("first socket") { sockets.sockets.count == 1 }
        sockets.sockets[0].close()
        try await eventually("second socket") { sockets.sockets.count == 2 }

        #expect(sockets.requests.map { $0.value(forHTTPHeaderField: "Cookie") } == ["authelia_session=abc", "authelia_session=abc"])
        #expect(sockets.requests.allSatisfy { $0.url?.absoluteString == "wss://hermes.example.com/api/ws?ticket=T" })
        await client.stop()
    }

    @Test("backoff doubles, adds jitter and caps at 10 s; a successful handshake resets it")
    func backoffSchedule() async throws {
        let h = Harness(jitter: 0.5)
        h.sleeper.setAutoRelease { $0 < .seconds(100) }
        h.sockets.failNext(7)
        await h.client.start()
        try await eventually("connected") { h.sockets.sockets.count == 1 }
        try await eventually("all delays recorded") { h.sleeper.recorded.count == 7 }
        let expectedDelays: [Duration] = [
            .seconds(1.5), .seconds(2.5), .seconds(4.5), .seconds(8.5), .seconds(10), .seconds(10), .seconds(10),
        ]
        #expect(h.sleeper.recorded == expectedDelays)

        // Drop after a good handshake: the schedule starts over at 1 s.
        h.sockets.sockets[0].close()
        try await eventually("reset delay") { h.sleeper.recorded.count == 8 }
        #expect(h.sleeper.recorded.last == .seconds(1.5))
        await h.client.stop()
    }

    @Test("requests issued while reconnecting wait for the new connection")
    func requestWaitsForReconnect() async throws {
        let h = Harness()
        let first = try await h.connect()
        first.close()
        try await h.sleeper.waitForSleeper(.seconds(1))   // reconnect delay pending: no socket
        async let receipt: SubmitReceipt = h.client.submit(runtimeID: "rt", text: "hello", origin: .typed, submissionID: "m-1")
        try await h.sleeper.waitForSleeper(.seconds(8000))   // the request is waiting for a connection
        h.sleeper.release(.seconds(1))

        try await eventually("second socket") { h.sockets.sockets.count == 2 }
        let second = h.sockets.sockets[1]
        let sent = try await request(second, method: "prompt.submit")
        #expect(sent.params == .object(["session_id": .string("rt"), "text": .string("hello"), "submission_id": .string("m-1")]))
        reply(second, id: sent.id, result: #"{"status":"streaming","user_row_id":3}"#)
        #expect(try await receipt == SubmitReceipt(status: .streaming, userRowID: 3))
        await h.client.stop()
    }

    @Test("a request waiting for a connection gives up after the bounded wait")
    func requestWaitTimesOut() async throws {
        let h = Harness()
        let first = try await h.connect()
        first.close()
        try await h.sleeper.waitForSleeper(.seconds(1))
        let result = Task { [client = h.client] in try await client.listBots() }
        try await h.sleeper.waitForSleeper(.seconds(8000))
        h.sleeper.release(.seconds(8000))
        await #expect(throws: GatewayError.notConnected) { try await result.value }
        await h.client.stop()
    }

    // MARK: heartbeat

    @Test("heartbeat: periodic gateway.ping; responses keep the socket, silence beyond the deadline drops it")
    func heartbeat() async throws {
        var timing = Harness.defaultTiming()
        timing.heartbeatInterval = .seconds(15)
        timing.heartbeatDeadline = 45
        let h = Harness(timing: timing)
        let socket = try await h.connect()

        @Sendable func pings() -> [[String: JSONValue]] { socket.sentObjects.filter { $0["method"]?.stringValue == "gateway.ping" } }

        try await h.sleeper.waitForSleeper(.seconds(15))
        h.sleeper.release(.seconds(15))
        try await eventually("first ping") { pings().count == 1 }
        #expect(pings()[0]["id"]?.stringValue == "heartbeat-1")

        // The server answers: still alive, next ping goes out.
        h.clock.advance(by: 15)
        socket.push(#"{"jsonrpc":"2.0","id":"heartbeat-1","result":{"ok":true}}"#)
        try await h.sleeper.waitForSleeper(.seconds(15))
        h.sleeper.release(.seconds(15))
        try await eventually("second ping") { pings().count == 2 }
        #expect(!socket.isClosed)

        // No answer: ticks keep pinging until the deadline passes, then the socket is dropped.
        h.clock.advance(by: 30)
        try await h.sleeper.waitForSleeper(.seconds(15))
        h.sleeper.release(.seconds(15))
        try await eventually("third ping") { pings().count == 3 }
        #expect(!socket.isClosed)
        h.clock.advance(by: 30)
        try await h.sleeper.waitForSleeper(.seconds(15))
        h.sleeper.release(.seconds(15))
        try await eventually("socket dropped") { socket.isClosed }
        await h.client.stop()
    }
}

extension GatewayClientTests {
    // MARK: uploads

    /// A phone on a weak uplink needs minutes for a picture. The request's time grows with its size, and the ping that waits
    /// behind the frame is not taken for a dead socket.
    @Test("an upload gets time for its size and keeps the socket while it goes out")
    func largeUploadOnASlowLink() async throws {
        var timing = Harness.defaultTiming()
        timing.requestTimeout = .seconds(30)
        timing.heartbeatInterval = .seconds(15)
        timing.heartbeatDeadline = 45
        let h = Harness(timing: timing)
        let socket = try await h.connect()
        let picture = Data(repeating: 0xAB, count: 900_000) // 1.2 MB on the wire

        let upload = Task { [client = h.client] in try await client.attachImage(runtimeID: "rt", data: picture, filename: "a.jpg") }
        let sent = try await request(socket, method: "image.attach_bytes")
        let size = try #require(socket.sent.first { $0.contains("image.attach_bytes") }).utf8.count
        try await h.sleeper.waitForSleeper(.seconds(30 + size / 8_000))

        // Two ticks past the heartbeat deadline with the upload still unanswered: the socket stays.
        for count in 1...2 {
            try await h.sleeper.waitForSleeper(.seconds(15))
            h.sleeper.release(.seconds(15))
            try await eventually("ping \(count)") {
                socket.sentObjects.filter { $0["method"]?.stringValue == "gateway.ping" }.count == count
            }
            h.clock.advance(by: 60)
        }
        #expect(!socket.isClosed)

        reply(socket, id: sent.id, result: #"{"attached":true,"path":"/h/cache/images/a.jpg","name":"a.jpg"}"#)
        #expect(try await upload.value == AttachedImage(path: "/h/cache/images/a.jpg", name: "a.jpg"))
        await h.client.stop()
    }

    /// Coming back to the app pings at once; during an upload that ping waits behind the frame and must not count as silence.
    @Test("returning to the app while an upload goes out keeps the socket")
    func returningMidUploadKeepsTheSocket() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let upload = Task { [client = h.client] in
            try await client.attachImage(runtimeID: "rt", data: Data(repeating: 1, count: 100_000), filename: "a.jpg")
        }
        let sent = try await request(socket, method: "image.attach_bytes")

        await h.client.reconnectNow()
        let deadline = Harness.defaultTiming().probeDeadline
        try await h.sleeper.waitForSleeper(deadline)
        h.sleeper.release(deadline)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!socket.isClosed)

        reply(socket, id: sent.id, result: #"{"attached":true,"path":"/h/a.jpg","name":"a.jpg"}"#)
        #expect(try await upload.value == AttachedImage(path: "/h/a.jpg", name: "a.jpg"))
        await h.client.stop()
    }

    /// The server says why it refused a picture in `error.data`; "permission_denied" alone tells the user nothing.
    @Test("a refused picture names the field and detail the server gave")
    func refusedUploadNamesTheReason() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let upload = Task { [client = h.client] in try await client.attachImage(runtimeID: "rt", data: Data([1]), filename: "a.jpg") }
        let sent = try await request(socket, method: "image.attach_bytes")
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"error":{"code":4001,"message":"permission_denied","data":{"reason":"permission_denied","field":"subscription","detail":"resume required"}}}"#)
        await #expect(throws: GatewayError.rpc(code: 4001, message: "permission_denied (subscription: resume required)")) {
            try await upload.value
        }
        await h.client.stop()
    }
}
