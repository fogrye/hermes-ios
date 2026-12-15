import Foundation
import HermesCore
import HermesNetworking
import Synchronization

/// Scripted transport: every request is recorded and answered by `handler`.
final class FakeHTTPTransport: HTTPTransport {
    struct Reply {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
        /// The URL the response claims to come from (a followed redirect ends somewhere else).
        var finalURL: URL?

        static func json(_ text: String, headers: [String: String] = [:]) -> Self {
            json(200, text, headers: headers)
        }

        static func json(_ status: Int, _ text: String, headers: [String: String] = [:]) -> Self {
            Self(status: status, headers: headers.merging(["Content-Type": "application/json"]) { $1 }, body: Data(text.utf8))
        }

        static func html(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Self {
            Self(
                status: status, headers: headers.merging(["Content-Type": "text/html"]) { $1 }, body: Data(text.utf8)
            )
        }

        static func empty(_ status: Int, headers: [String: String] = [:]) -> Self {
            Self(status: status, headers: headers)
        }
    }

    struct Recorded: Sendable {
        var request: URLRequest
        var followRedirects: Bool

        var method: String { request.httpMethod ?? "GET" }
        var path: String { request.url?.path ?? "" }
        var query: [String: String] {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        }
        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
        var json: JSONValue? { request.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
    }

    typealias Handler = @Sendable (Recorded) async throws -> Reply

    private let handler: Handler
    private let log = Mutex<[Recorded]>([])
    private let uploads = Mutex<[URL]>([])

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [Recorded] { log.withLock { $0 } }

    func requests(path: String) -> [Recorded] { requests.filter { $0.path == path } }

    /// The body file of every streamed upload, in order.
    var uploadBodyFiles: [URL] { uploads.withLock { $0 } }

    func upload(
        _ request: URLRequest, bodyFile: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        uploads.withLock { $0.append(bodyFile) }
        var request = request
        request.httpBody = try Data(contentsOf: bodyFile)
        let size = Int64(request.httpBody?.count ?? 0)
        let result = try await send(request, followRedirects: false)
        progress(TransferProgress(completed: size, total: size))
        return result
    }

    func send(_ request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        let recorded = Recorded(request: request, followRedirects: followRedirects)
        log.withLock { $0.append(recorded) }
        let reply = try await handler(recorded)
        let response = HTTPURLResponse(
            url: reply.finalURL ?? request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers
        )!
        return (reply.body, response)
    }
}

let testServer = ServerAddress(baseURL: URL(string: "http://127.0.0.1:9119")!)

/// Counting latch for ordering concurrent test steps without sleeping: `signal()` increments, `wait(for:)` suspends
/// until the count reaches `n`. A latch used as a gate is opened with `signal()` and awaited with `wait(for: 1)`.
actor Latch {
    private var count = 0
    private var waiters: [(needed: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func signal() {
        count += 1
        let ready = waiters.filter { $0.needed <= count }
        waiters.removeAll { $0.needed <= count }
        for waiter in ready { waiter.continuation.resume() }
    }

    func wait(for needed: Int = 1) async {
        if count >= needed { return }
        await withCheckedContinuation { waiters.append((needed, $0)) }
    }
}
