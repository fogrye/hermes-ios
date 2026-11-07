import Foundation
import HermesCore

/// One HTTP exchange. Abstracted so the sign-in flows and the dashboard client can be driven by a scripted fake in tests.
public protocol HTTPTransport: Sendable {
    /// Sends `request`. With `followRedirects == false` a 3xx response is returned as is (its `Location` and `Set-Cookie`
    /// headers are the point of the password broker flow).
    func send(_ request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse)

    /// Sends `request` and writes a successful (2xx) body to `destination` as it arrives, never holding it in memory;
    /// `progress` reports bytes received. Any other status returns its (small) body as `Data` and leaves `destination`
    /// untouched. Cancelling the calling task stops the transfer. Redirects are not followed.
    func download(
        _ request: URLRequest, to destination: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse)

    /// Sends `request` with the file at `bodyFile` as its body, read from disk as it goes; `progress` reports bytes sent.
    /// Cancelling the calling task stops the transfer. Redirects are not followed.
    func upload(
        _ request: URLRequest, bodyFile: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse)
}

extension HTTPTransport {
    /// The transports that only know `send` (scripted fakes) move the body through memory.
    public func download(
        _ request: URLRequest, to destination: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await send(request, followRedirects: false)
        guard (200..<300).contains(response.statusCode) else { return (data, response) }
        try data.write(to: destination)
        progress(TransferProgress(completed: Int64(data.count), total: Int64(data.count)))
        return (Data(), response)
    }

    public func upload(
        _ request: URLRequest, bodyFile: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.httpBody = try Data(contentsOf: bodyFile)
        let size = Int64(request.httpBody?.count ?? 0)
        let result = try await send(request, followRedirects: false)
        progress(TransferProgress(completed: size, total: size))
        return result
    }
}

/// `URLSession` transport without any ambient state: no cookie jar, no URL cache, no credential storage.
/// Cookies are replayed by hand where a flow needs them (the PKCE broker cookie).
public struct URLSessionHTTPTransport: HTTPTransport {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let configuration = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: RedirectPolicy(follow: followRedirects))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    public func download(
        _ request: URLRequest, to destination: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        let (file, response) = try await session.download(for: request, delegate: TransferDelegate(progress: progress))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            defer { try? FileManager.default.removeItem(at: file) }
            // An error body is a few bytes of JSON; never read more than a page of a misbehaving server's answer.
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return (try handle.read(upToCount: 16 * 1024) ?? Data(), http)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
        return (Data(), http)
    }

    public func upload(
        _ request: URLRequest, bodyFile: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.upload(for: request, fromFile: bodyFile, delegate: TransferDelegate(progress: progress))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// Per-task delegate deciding whether a redirect is followed. Returning `nil` completes the task with the 3xx response.
/// A followed redirect to another origin (a sign-in proxy, an identity provider) never carries cookies or tokens along.
private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    private let follow: Bool

    init(follow: Bool) {
        self.follow = follow
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard follow else { return nil }
        guard let from = response.url, let to = request.url, !to.isSameOrigin(as: from) else { return request }
        var stripped = request
        for name in URLRequest.credentialHeaders { stripped.setValue(nil, forHTTPHeaderField: name) }
        return stripped
    }
}

/// Per-task delegate of a file transfer: reports bytes sent (uploads) or received (downloads) and never follows a redirect.
private final class TransferDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable { // guarded by: set once in didCreateTask
    private let progress: @Sendable (TransferProgress) -> Void
    /// Held for the life of the task: dropping a key-value observation stops it.
    private var observations: [NSKeyValueObservation] = []

    init(progress: @escaping @Sendable (TransferProgress) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = progress
        observations = [
            task.observe(\.countOfBytesReceived, options: [.new]) { task, _ in
                report(TransferProgress(
                    completed: task.countOfBytesReceived,
                    total: task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : nil
                ))
            },
        ]
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        progress(TransferProgress(completed: totalBytesSent, total: totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : nil))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
