import Foundation
import HermesCore

/// The presence calls of one server plugin, made one after the other so that the server gets them in order.
///
/// - **"Left" is the last word.** A "foreground" that has not gone out when the app leaves is dropped; one that is on its
///   way is cancelled, its request included, and "left" goes out after it ended.
/// - **A hung server holds nothing up.** "Left" waits for that cancelled call only `cancelWait`.
@MainActor
final class PresenceCalls {
    /// How long a cancelled call is waited for before what follows goes out anyway.
    nonisolated static let cancelWait: Duration = .seconds(1)

    /// The call made last: it ends after those before it did (or were given up on).
    private(set) var newest: Task<Void, Never>?
    private let sleep: Sleep

    init(sleep: @escaping Sleep) { self.sleep = sleep }

    /// `foreground`: what `request` tells the server. `isForeground` is asked again when its turn has come. Not cancelled
    /// with the task that asks for it (a lease renewal): a request that went out arrives anyway.
    func send(
        foreground: Bool, isForeground: @escaping @MainActor () -> Bool, request: @escaping @MainActor () async -> Void
    ) async {
        let earlier = newest
        let call = Task { [sleep] in
            if let earlier {
                if foreground {
                    await withTaskCancellationHandler { await earlier.value } onCancel: { earlier.cancel() }
                } else {
                    earlier.cancel()
                    await earlier.wait(upTo: Self.cancelWait, sleep: sleep)
                }
            }
            // A "foreground" that waited while the app left is no longer true.
            guard !Task.isCancelled, !foreground || isForeground() else { return }
            await request()
        }
        newest = call
        await call.value
    }

    /// Cancels what is on its way and waits briefly for it to end.
    func cancel() async {
        guard let newest else { return }
        newest.cancel()
        await newest.wait(upTo: Self.cancelWait, sleep: sleep)
    }
}

extension Task where Success == Void, Failure == Never {
    /// Returns when the task ended or `limit` passed, whichever is first; the task goes on. (A task group would wait for a
    /// request that does not heed its cancellation.) The limit holds in a cancelled caller too.
    @MainActor
    func wait(upTo limit: Duration, sleep: @escaping Sleep) async {
        let (ended, signal) = AsyncStream.makeStream(of: Void.self)
        Task<Void, Never> {
            await value
            signal.finish()
        }
        let timer = Task<Void, Never> {
            try? await sleep(limit)
            signal.finish()
        }
        // In a task of its own: iterating a stream ends at once in a cancelled one.
        await Task<Void, Never> { for await _ in ended {} }.value
        timer.cancel()
    }
}
