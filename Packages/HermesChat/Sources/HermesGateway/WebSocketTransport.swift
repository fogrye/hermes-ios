import Foundation
import HermesCore

/// One open WebSocket. Text frames only. Abstracted so tests can drive frames with a fake.
public protocol WebSocketTransport: Sendable {
    /// Sends one text message.
    func send(_ text: String) async throws
    /// Next inbound text message. Throws `GatewayError.closed` (or any error) once the socket is gone.
    func receive() async throws -> String
    /// Closes the socket; pending `receive()` calls fail.
    func close()
}

/// Opens a connection to `url`, returning once the socket object exists (the HTTP upgrade may still be in flight;
/// a failed upgrade surfaces from the first `receive()`).
public typealias WebSocketTransportFactory = @Sendable (URL) async throws -> any WebSocketTransport

/// Like `WebSocketTransportFactory`, for connections that need request headers (a sign-in proxy's `Cookie`).
public typealias WebSocketRequestTransportFactory = @Sendable (URLRequest) async throws -> any WebSocketTransport

public final class URLSessionWebSocketTransport: WebSocketTransport {
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    /// Default factory: a new ephemeral `URLSession` per connection (no shared cookies; invalidated on close).
    public static let factory: WebSocketTransportFactory = { url in URLSessionWebSocketTransport(url: url) }
    /// Default request factory: the same, sending the request's headers with the upgrade.
    public static let requestFactory: WebSocketRequestTransportFactory = { request in URLSessionWebSocketTransport(request: request) }

    public convenience init(url: URL) {
        self.init(request: URLRequest(url: url))
    }

    /// `request`'s headers (notably `Cookie`) go out with the HTTP upgrade. The session keeps no cookie jar of its own,
    /// so nothing is added to or taken from the header behind the caller's back.
    public init(request: URLRequest) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 20
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
        task = session.webSocketTask(with: request)
        // Server frames (transcripts, avatars) can exceed the 1 MiB default.
        task.maximumMessageSize = 32 * 1024 * 1024
        task.resume()
    }

    public func send(_ text: String) async throws {
        do {
            try await task.send(.string(text))
        } catch {
            throw GatewayError.closed(code: closeCode)
        }
    }

    public func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case let .string(text): return text
            case let .data(data):
                // swiftlint:disable:next optional_data_string_conversion - lossy decode is intended; a bad byte must not fail the frame
                return String(decoding: data, as: UTF8.self)
            @unknown default: throw GatewayError.decoding("unknown WebSocket message")
            }
        } catch let error as GatewayError {
            throw error
        } catch {
            throw GatewayError.closed(code: closeCode)
        }
    }

    public func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }

    /// The WebSocket close code, or the equivalent 4401 / 4403 when the HTTP upgrade itself was refused with 401 / 403
    /// (the server closes before `accept()` for a bad ticket, which the HTTP layer reports as 403).
    private var closeCode: Int? {
        if let http = task.response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            return 4400 + http.statusCode - 400
        }
        let code = task.closeCode
        return code == .invalid ? nil : code.rawValue
    }
}
