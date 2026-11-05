import Foundation

// Support for gateways that sit behind a sign-in proxy (Authelia, Cloudflare Access, oauth2-proxy, …): the proxy answers
// every unauthenticated request with a redirect to its own origin, so the app signs in there first and then replays the
// proxy's session cookies on every request it sends to the gateway.

/// One cookie issued by a sign-in proxy, as read from the web view that signed the user in. Persisted with the account.
///
/// The value is a credential: it is never part of a URL, a log line or `description`.
public struct ProxyCookie: Hashable, Codable, Sendable, CustomStringConvertible {
    public var name: String
    public var value: String
    /// As issued: a leading dot (`.example.com`) means "this domain and its subdomains", otherwise host-only.
    public var domain: String
    public var path: String
    public var isSecure: Bool
    /// `nil` for session cookies.
    public var expiresAt: Date?

    public init(name: String, value: String, domain: String, path: String = "/", isSecure: Bool = false, expiresAt: Date? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path.isEmpty ? "/" : path
        self.isSecure = isSecure
        self.expiresAt = expiresAt
    }

    public init(_ cookie: HTTPCookie) {
        self.init(
            name: cookie.name, value: cookie.value, domain: cookie.domain, path: cookie.path,
            isSecure: cookie.isSecure, expiresAt: cookie.expiresDate
        )
    }

    /// Names only: the value is a credential.
    public var description: String { "ProxyCookie(\(name) for \(domain))" }

    /// RFC 6265 matching: domain (host-only unless the domain starts with a dot), path prefix on a segment boundary,
    /// `Secure` only over https/wss, and not expired.
    public func applies(to url: URL, now: Date = Date()) -> Bool {
        if let expiresAt, expiresAt <= now { return false }
        guard let host = url.host?.lowercased(), coversHost(host) else { return false }
        let scheme = url.scheme?.lowercased()
        if isSecure, scheme != "https", scheme != "wss" { return false }

        let requestPath = url.path.isEmpty ? "/" : url.path
        if requestPath == path { return true }
        guard requestPath.hasPrefix(path) else { return false }
        return path.hasSuffix("/") || requestPath[requestPath.index(requestPath.startIndex, offsetBy: path.count)] == "/"
    }

    /// Domain scope only: host-only cookies match their host, dotted ones the domain and its subdomains.
    public func coversHost(_ host: String) -> Bool {
        let host = host.lowercased()
        let cookieDomain = domain.lowercased()
        guard cookieDomain.hasPrefix(".") else { return host == cookieDomain }
        return host == String(cookieDomain.dropFirst()) || host.hasSuffix(cookieDomain)
    }
}

extension Array where Element == ProxyCookie {
    /// The `Cookie` header value for a request to `url`, or `nil` when no cookie applies. Longer paths first, as RFC 6265 asks.
    public func headerValue(for url: URL, now: Date = Date()) -> String? {
        let matching = filter { $0.applies(to: url, now: now) }.sorted { $0.path.count > $1.path.count }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// Cookies whose domain scope covers `host` (host-only and parent-domain cookies both qualify).
    public func scoped(toHost host: String) -> [ProxyCookie] {
        filter { $0.coversHost(host) }
    }
}

extension URLRequest {
    /// Adds the proxy cookies that apply to this request's URL to its `Cookie` header, after any cookie already set.
    public mutating func attachProxyCookies(_ cookies: [ProxyCookie], now: Date = Date()) {
        guard let url, let proxy = cookies.headerValue(for: url, now: now) else { return }
        if let existing = value(forHTTPHeaderField: "Cookie"), !existing.isEmpty {
            setValue(existing + "; " + proxy, forHTTPHeaderField: "Cookie")
        } else {
            setValue(proxy, forHTTPHeaderField: "Cookie")
        }
    }
}

extension URL {
    /// Same scheme, host and port (default ports normalized). ws/wss count as http/https.
    public func isSameOrigin(as other: URL) -> Bool {
        func origin(_ url: URL) -> (String, String, Int)? {
            guard var scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
            if scheme == "ws" { scheme = "http" }
            if scheme == "wss" { scheme = "https" }
            return (scheme, host, url.port ?? (scheme == "https" ? 443 : 80))
        }
        guard let lhs = origin(self), let rhs = origin(other) else { return false }
        return lhs == rhs
    }
}

/// Signs the user in to a sign-in proxy in an isolated web view.
public protocol ProxyAuthPresenting: Sendable {
    /// Loads `url` (the gateway's base URL) in a web view with its own throw-away cookie store and lets the user sign in
    /// to whatever the proxy redirects to, second factor included. Returns once the web view lands back on `url`'s origin,
    /// with the cookies that apply to that host (including parent-domain cookies such as `.example.com`).
    /// Throws `AuthError.cancelled` when the user closes the sheet first.
    func signIn(at url: URL) async throws -> [ProxyCookie]
}

/// Whether the sign-in web view has finished: it is back on the gateway's own origin (the proxy let it through).
public enum ProxySignInProgress {
    public static func hasReturned(to gateway: URL, current: URL?) -> Bool {
        guard let current else { return false }
        return current.isSameOrigin(as: gateway)
    }
}
