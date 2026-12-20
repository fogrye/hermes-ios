import Foundation
import HermesCore
import Testing
@testable import HermesGateway

@Suite("GatewayClient – reconnectNow", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientReconnectTests {
    typealias Harness = GatewayClientTests.Harness

    private func pings(_ socket: FakeWebSocket) -> [[String: JSONValue]] {
        socket.sentObjects.filter { $0["method"]?.stringValue == "gateway.ping" }
    }

    @Test("not started: nothing happens")
    func notStarted() async {
        let h = Harness()
        await h.client.reconnectNow()
        #expect(h.sockets.sockets.isEmpty)
        #expect(h.sleeper.recorded.isEmpty)
    }

    @Test("while backing off it retries at once instead of waiting out the delay")
    func skipsTheBackoff() async throws {
        let h = Harness()
        let first = try await h.connect()
        first.close()
        try await h.sleeper.waitForSleeper(.seconds(1))

        await h.client.reconnectNow()
        try await eventually("second socket") { h.sockets.sockets.count == 2 }
        #expect(!h.sleeper.waiting(.seconds(1)))
        await h.client.stop()
    }

    @Test("connected and answering: the ping is sent, the socket stays")
    func answeredProbeKeepsTheSocket() async throws {
        let h = Harness()
        let socket = try await h.connect()

        await h.client.reconnectNow()
        try await eventually("ping") { pings(socket).count == 1 }
        let id = try #require(pings(socket)[0]["id"]?.stringValue)
        try await h.sleeper.waitForSleeper(.seconds(3))
        socket.push(#"{"jsonrpc":"2.0","id":"\#(id)","result":{"ok":true}}"#)
        // Frames are handled in order: once this round trip is done, the pong has been seen.
        let call = Task { [client = h.client] in try await client.interrupt(runtimeID: "rt") }
        try await eventually("interrupt frame") { socket.sentFrame(method: "session.interrupt") != nil }
        let interrupt = try #require(socket.sentFrame(method: "session.interrupt"))
        socket.push(#"{"jsonrpc":"2.0","id":\#(try #require(interrupt["id"]?.intValue)),"result":{}}"#)
        try await call.value
        h.sleeper.release(.seconds(3))
        await h.client.reconnectNow()  // a second probe goes out: the first one is settled
        try await eventually("second ping") { pings(socket).count == 2 }
        #expect(!socket.isClosed)
        #expect(h.sockets.sockets.count == 1)
        await h.client.stop()
    }

    @Test("connected and silent: the socket is dropped and reconnected without a backoff delay, reported as connecting, not reconnecting")
    func silentProbeReconnectsAtOnce() async throws {
        let h = Harness()
        var states = h.client.connectionStates().makeAsyncIterator()
        let first = try await h.connect()
        #expect(await states.next() == .disconnected)
        #expect(await states.next() == .connecting)
        #expect(await states.next() == .connected)

        await h.client.reconnectNow()
        try await h.sleeper.waitForSleeper(.seconds(3))
        h.sleeper.release(.seconds(3))
        try await eventually("second socket") { h.sockets.sockets.count == 2 }
        #expect(first.isClosed)
        #expect(!h.sleeper.waiting(.seconds(1)))
        #expect(h.sleeper.recorded.isEmpty)
        // No `reconnecting` (that one carries a delay): a screen that waits for it to learn the socket dropped never learns
        // of this drop, so `connecting` has to count as one (`ChatViewModel.consume(states)`).
        #expect(await states.next() == .connecting)
        #expect(await states.next() == .connected)
        await h.client.stop()
    }
}
