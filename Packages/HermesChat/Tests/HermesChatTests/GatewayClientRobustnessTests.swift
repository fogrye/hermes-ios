import Foundation
import HermesCore
import Synchronization
import Testing
@testable import HermesGateway

@Suite("GatewayClient – robustness", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientRobustnessTests {
    typealias Harness = GatewayClientTests.Harness

    private func request(_ socket: FakeWebSocket, method: String) async throws -> (id: Int, params: JSONValue) {
        try await eventually("\(method) frame") { socket.sentFrame(method: method) != nil }
        let frame = try #require(socket.sentFrame(method: method))
        return (try #require(frame["id"]?.intValue), frame["params"] ?? .null)
    }

    // MARK: frames (#1)

    @Test("Unicode line separators inside JSON text do not split frames")
    func unicodeSeparators() throws {
        let line = "{\"jsonrpc\":\"2.0\",\"method\":\"event\",\"params\":{\"type\":\"message.delta\",\"session_id\":\"s\","
            + "\"payload\":{\"text\":\"a\u{2028}b\u{85}c\u{2029}d\",\"segment\":0,\"offset\":4},\"seq\":5}}"
        let message = line + "\n" + "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{}}"
        let frames = GatewayFrame.frames(in: message)
        #expect(frames.count == 2)
        guard case let .event(event)? = frames.first, case let .messageDelta(text, _, _) = event.kind else {
            return fail("delta expected")
        }
        #expect(text == "a\u{2028}b\u{85}c\u{2029}d")
        #expect(event.offset == 4)
        #expect(event.seq == 5)
    }

    // MARK: stop (#2)

    @Test("stop() during the handshake returns and closes the half-open socket")
    func stopDuringHandshake() async throws {
        let h = Harness()
        h.sockets.setAutoReady(false)
        await h.client.start()
        try await eventually("socket") { !h.sockets.sockets.isEmpty }
        await h.client.stop()
        #expect(h.sockets.sockets[0].isClosed)
        var states = h.client.connectionStates().makeAsyncIterator()
        #expect(await states.next() == .disconnected)
    }

    @Test("stop() right after the handshake completes never leaves a connection published")
    func stopAfterReady() async throws {
        let h = Harness()
        let socket = try await h.connect()
        await h.client.stop()
        #expect(socket.isClosed)
        var states = h.client.connectionStates().makeAsyncIterator()
        #expect(await states.next() == .disconnected)
        await #expect(throws: GatewayError.notConnected) { try await h.client.listBots() }
    }

    // MARK: open requests (#3)

    @Test("session.resume returns the server's open requests")
    func openRequestsOnResume() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let task = Task { [client = h.client] in try await client.resumeSession(storedID: "st", profile: nil) }
        let sent = try await request(socket, method: "session.resume")
        socket.push("""
        {"jsonrpc":"2.0","id":\(sent.id),"result":{"session_id":"rt","running":true,"open_requests":[\
        {"id":"srq-aaaaaaaaaaaa","method":"approval",\
        "params":{"session_id":"rt","request_id":"q1","command":"rm -rf x","description":"d","choices":["once","deny"]}},\
        {"id":"srq-bbbbbbbbbbbb","method":"clarify",\
        "params":{"session_id":"rt","questions":[{"qid":"a","question":"Which?","choices":["x"],"multi_select":false}]}},\
        {"id":"srq-cccccccccccc","method":"terminal.read","params":{"session_id":"rt"}}]}}
        """)
        let live = try await task.value
        #expect(live.running)
        #expect(live.openRequests.map(\.id) == ["srq-aaaaaaaaaaaa", "srq-bbbbbbbbbbbb"])
        guard case let .approval(approval)? = live.openRequests.first else { return fail("approval expected") }
        #expect(approval.approvalRequestID == "q1")
        #expect(approval.command == "rm -rf x")
        await h.client.stop()
    }

    @Test("a result without open_requests yields an empty list")
    func noOpenRequests() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let task = Task { [client = h.client] in try await client.createSession(profile: nil, title: nil, hidden: false) }
        let sent = try await request(socket, method: "session.create")
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"result":{"session_id":"rt"}}"#)
        #expect(try await task.value.openRequests.isEmpty)
        await h.client.stop()
    }

    // MARK: cancellation (#13)

    @Test("cancelling the caller fails the request immediately; a late response is ignored")
    func cancelledRequest() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let task = Task { [client = h.client] in try await client.submit(runtimeID: "rt", text: "hi") }
        let sent = try await request(socket, method: "prompt.submit")
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"result":{"status":"streaming"}}"#)
        // The connection is still healthy.
        let next = Task { [client = h.client] in try await client.interrupt(runtimeID: "rt") }
        try await eventually("interrupt frame") { socket.sentFrame(method: "session.interrupt") != nil }
        let interrupt = try #require(socket.sentFrame(method: "session.interrupt"))
        socket.push(#"{"jsonrpc":"2.0","id":\#(try #require(interrupt["id"]?.intValue)),"result":{}}"#)
        try await next.value
        await h.client.stop()
    }

    @Test("cancelling a request that waits for a reconnect ends the wait")
    func cancelledWaiter() async throws {
        let h = Harness()
        let first = try await h.connect()
        first.close()
        try await h.sleeper.waitForSleeper(.seconds(1))
        let task = Task { [client = h.client] in try await client.listBots() }
        try await h.sleeper.waitForSleeper(.seconds(8000))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await h.client.stop()
    }

    // MARK: terminal failure (#14)

    private func failingClient(urlError: (any Error)?) -> (GatewayClient, FakeSocketFactory, ManualSleeper, Counter) {
        let sockets = FakeSocketFactory()
        let sleeper = ManualSleeper()
        sleeper.setAutoRelease { $0 < .seconds(100) }
        let attempts = Counter()
        var timing = Harness.defaultTiming()
        timing.heartbeatInterval = nil
        let client = GatewayClient(
            connectionURL: {
                _ = attempts.next()
                if let urlError { throw urlError }
                return URL(string: "wss://host.example/api/ws")!
            },
            transportFactory: sockets.factory,
            timing: timing,
            sleep: { try await sleeper.sleep($0) },
            jitter: { 0 }
        )
        return (client, sockets, sleeper, attempts)
    }

    @Test("a refused ticket (AuthError.sessionExpired) is terminal: .failed, no retry loop")
    func ticketRefused() async throws {
        let (client, _, sleeper, attempts) = failingClient(urlError: AuthError.sessionExpired)
        var states = client.connectionStates().makeAsyncIterator()
        #expect(await states.next() == .disconnected)
        await client.start()
        #expect(await states.next() == .connecting)
        guard case .failed? = await states.next() else { return fail("failed expected") }
        #expect(attempts.count == 1)
        #expect(sleeper.recorded.isEmpty)
        await #expect(throws: GatewayError.notConnected) { try await client.listBots() }
    }

    @Test("transient URL errors keep retrying with backoff")
    func transientURLError() async throws {
        let (client, _, sleeper, attempts) = failingClient(urlError: URLError(.notConnectedToInternet))
        await client.start()
        try await eventually("three attempts") { attempts.count >= 3 }
        #expect(Array(sleeper.recorded.prefix(2)) == [.seconds(1), .seconds(2)])
        await client.stop()
    }

    @Test("close code 4401 / 4403 during the handshake is terminal; other codes reconnect")
    func closeCodes() async throws {
        for code in [4401, 4403] {
            let h = Harness()
            h.sockets.setAutoReady(false)
            var states = h.client.connectionStates().makeAsyncIterator()
            _ = await states.next()
            await h.client.start()
            try await eventually("socket") { !h.sockets.sockets.isEmpty }
            h.sockets.sockets[0].drop(code: code)
            var terminal: GatewayConnectionState?
            while let state = await states.next() {
                if case .failed = state { terminal = state; break }
            }
            #expect(terminal != nil, "code \(code)")
            #expect(h.sockets.sockets.count == 1)
        }

        let h = Harness()
        h.sleeper.setAutoRelease { $0 < .seconds(100) }
        let first = try await h.connect()
        first.drop(code: 1011)
        try await eventually("reconnected") { h.sockets.sockets.count == 2 }
        await h.client.stop()
    }

    @Test("start() after a terminal failure tries again")
    func restartAfterFailure() async throws {
        let allow = Mutex(false)
        let sockets = FakeSocketFactory()
        let client = GatewayClient(
            connectionURL: {
                if !allow.withLock({ $0 }) { throw AuthError.sessionExpired }
                return URL(string: "wss://host.example/api/ws")!
            },
            transportFactory: sockets.factory,
            timing: Harness.defaultTiming(),
            sleep: { _ in }
        )
        var states = client.connectionStates().makeAsyncIterator()
        _ = await states.next()
        await client.start()
        while let state = await states.next() { if case .failed = state { break } }
        allow.withLock { $0 = true }
        await client.start()
        while let state = await states.next() { if state == .connected { break } }
        await client.stop()
    }
}
