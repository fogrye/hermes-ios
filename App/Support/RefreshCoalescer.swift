import Foundation

/// Collapses bursts of "something changed" signals into as few refreshes as possible.
///
/// The first `request()` starts a window of `interval`; every request inside the window (or while the refresh
/// itself is running) marks the data dirty, and the refresh runs again only if something arrived after it began.
@MainActor
final class RefreshCoalescer {
    private let interval: Duration
    private let sleep: Sleep
    private let action: @MainActor () async -> Void
    private var task: Task<Void, Never>?
    private var generation = 0
    private var isDirty = false

    init(interval: Duration, sleep: @escaping Sleep, action: @escaping @MainActor () async -> Void) {
        self.interval = interval
        self.sleep = sleep
        self.action = action
    }

    func request() {
        isDirty = true
        guard task == nil else { return }
        generation += 1
        let mine = generation
        task = Task { [weak self] in
            guard let self else { return }
            defer { if generation == mine { task = nil } }
            do { try await sleep(interval) } catch { return }
            while isDirty, !Task.isCancelled {
                isDirty = false
                await action()
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isDirty = false
    }
}
