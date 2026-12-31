import Foundation

/// Tells the server's plugin, under the phone's device id, that a message was said into the Watch: the Watch acts for the
/// phone, and without this the plugin takes the turn for another client's and alerts about it nowhere. One at a time and in
/// order; a failed report is tried again while the app lives.
@MainActor
final class WatchSentReporter {
    typealias Report = @MainActor (_ storedID: String) async throws -> Void

    private static let pauses: [Duration] = [.zero, .seconds(2), .seconds(10), .seconds(30)]
    private let report: Report
    private let sleep: @Sendable (Duration) async throws -> Void
    private var tail: Task<Void, Never>?

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }, report: @escaping Report) {
        self.sleep = sleep
        self.report = report
    }

    func sent(_ storedID: String) {
        let earlier = tail
        tail = Task { [report, sleep] in
            await earlier?.value
            for pause in Self.pauses {
                do {
                    if pause != .zero { try await sleep(pause) }
                    try await report(storedID)
                    return
                } catch is CancellationError {
                    return
                } catch {
                    continue
                }
            }
        }
    }
}
