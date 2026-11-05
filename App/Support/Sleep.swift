import Foundation

/// Injectable delay. View models take one so tests control debounce windows without wall-clock sleeps.
typealias Sleep = @Sendable (Duration) async throws -> Void

enum Sleeper {
    /// Suspends for real; throws `CancellationError` when the surrounding task is cancelled.
    nonisolated static let real: Sleep = { duration in
        try await Task.sleep(for: duration)
    }
}
