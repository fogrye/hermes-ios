import Foundation
import HermesCore

/// One HTTP exchange. Abstracted so the sign-in flows and the dashboard client can be driven by a scripted fake in tests.
public protocol HTTPTransport: Sendable {
    /// Sends `request`. With `followRedirects == false` a 3xx response is returned as is (its `Location` and `Set-Cookie`
    /// headers are the point of the password broker flow).
    func send(_ request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse)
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
