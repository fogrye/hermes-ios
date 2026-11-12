import Foundation
import HermesCore
import Synchronization

/// A one-way switch in front of every request of one `DashboardClient`. Once closed (the session ended) nothing reaches
/// the server any more: a task that was started before sign-out but only got to run afterwards (a hop onto the executor
/// that was still pending when the session was torn down) finds the gate shut and fails with `CancellationError`, whether
/// or not anybody cancelled it. The flag is read and written without suspending, so closing takes effect at once.
final class RequestGate: Sendable {
    private let closed = Mutex(false)

    var isClosed: Bool { closed.withLock { $0 } }

    func close() {
        closed.withLock { $0 = true }
    }

    /// Throws `CancellationError` once the gate is closed.
    func checkOpen() throws {
        if isClosed { throw CancellationError() }
    }
}

/// The client's transport behind its gate: every exchange, transfer and refresh passes `checkOpen` right before it is
/// handed to the base transport.
struct GatedTransport: HTTPTransport {
    let base: any HTTPTransport
    let gate: RequestGate

    func send(_ request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        try gate.checkOpen()
        return try await base.send(request, followRedirects: followRedirects)
    }

    func download(
        _ request: URLRequest, to destination: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        try gate.checkOpen()
        return try await base.download(request, to: destination, progress: progress)
    }

    func upload(
        _ request: URLRequest, bodyFile: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        try gate.checkOpen()
        return try await base.upload(request, bodyFile: bodyFile, progress: progress)
    }
}
