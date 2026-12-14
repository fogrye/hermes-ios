import Synchronization

/// The way back from a worker queue (the audio core, the dictation recorder) to the main actor: the worker changes a
/// snapshot under a lock from any thread, and the main actor reads the newest one when it wakes. Any number of changes
/// between two main-actor turns cost one wake-up, so a worker ticking at 20 Hz or from a real-time thread never queues up
/// main-actor work.
public final class CoalescedState<Value: Sendable>: Sendable {
    /// One element per burst of changes; read the state with `snapshot()` after each.
    public let wakeups: AsyncStream<Void>
    private let wakeup: AsyncStream<Void>.Continuation
    private let state: Mutex<Value>

    public init(_ initial: Value) {
        state = Mutex(initial)
        (wakeups, wakeup) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    public func snapshot() -> Value { state.withLock { $0 } }

    /// Changes the state and wakes the reader.
    public func update(_ change: (inout Value) -> Void) {
        state.withLock { change(&$0) }
        wakeup.yield()
    }

    /// Ends `wakeups`.
    public func finish() {
        wakeup.finish()
    }
}
