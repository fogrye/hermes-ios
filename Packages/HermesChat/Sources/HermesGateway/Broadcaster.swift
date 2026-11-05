import Foundation
import Synchronization

/// Multicasts values to independent `AsyncStream` subscribers. Subscribers are removed when their stream terminates.
/// Lock-protected so `GatewayServicing`'s synchronous `events()`-style accessors can register from any context.
final class Broadcaster<Element: Sendable>: Sendable {
    private struct State {
        var subscribers: [UInt64: AsyncStream<Element>.Continuation] = [:]
        var nextToken: UInt64 = 0
        var latest: Element?
    }

    private let state: Mutex<State>

    /// - Parameter initial: when set, every new subscriber first receives the latest value (state replay).
    init(initial: Element? = nil) {
        state = Mutex(State(latest: initial))
    }

    var latest: Element? { state.withLock { $0.latest } }

    func stream() -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream<Element>.makeStream()
        let token = state.withLock { state -> UInt64 in
            let token = state.nextToken
            state.nextToken += 1
            state.subscribers[token] = continuation
            if let latest = state.latest { continuation.yield(latest) }
            return token
        }
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.subscribers[token] = nil }
        }
        return stream
    }

    /// - Parameter remember: store the value so later subscribers get it first (connection state).
    func yield(_ value: Element, remember: Bool = false) {
        state.withLock { state in
            if remember { state.latest = value }
            for continuation in state.subscribers.values { continuation.yield(value) }
        }
    }

    var subscriberCount: Int { state.withLock { $0.subscribers.count } }
}
