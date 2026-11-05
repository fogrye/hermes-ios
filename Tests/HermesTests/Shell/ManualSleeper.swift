import Foundation
import Synchronization
@testable import Hermes

/// A `Sleep` that never elapses by itself: sleepers park until the test calls `releaseAll()`.
/// Cancelled sleepers throw `CancellationError`, exactly like `Task.sleep`.
final class ManualSleeper: Sendable {
    private struct State {
        var nextID = 0
        var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
        var cancelled: Set<Int> = []
        var durations: [Duration] = []
    }

    private let state = Mutex(State())

    var sleep: Sleep {
        { [self] duration in try await wait(duration) }
    }

    /// Sleepers currently parked.
    var pendingCount: Int { state.withLock { $0.waiters.count } }

    /// Every duration ever requested, in order.
    var requestedDurations: [Duration] { state.withLock { $0.durations } }

    func releaseAll() {
        let waiters = state.withLock { state in
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume() }
    }

    private func wait(_ duration: Duration) async throws {
        let id = state.withLock { state in
            state.nextID += 1
            state.durations.append(duration)
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let alreadyCancelled = state.withLock { state in
                    if state.cancelled.contains(id) { return true }
                    state.waiters[id] = continuation
                    return false
                }
                if alreadyCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                state.cancelled.insert(id)
                return state.waiters.removeValue(forKey: id)
            }
            waiter?.resume(throwing: CancellationError())
        }
    }
}

/// A `Sleep` that returns immediately.
let noSleep: Sleep = { _ in }

/// Lets already-queued main-actor work (stream consumers) run. Use only to prove that something did NOT happen
/// after every scripted input was delivered; use `eventually` to wait for something that must happen.
@MainActor
func settle(_ iterations: Int = 200) async {
    for _ in 0..<iterations { await Task.yield() }
}
