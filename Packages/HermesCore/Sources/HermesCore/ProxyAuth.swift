import CryptoKit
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

/// Signs the user in to a sign-in proxy in a web view, and runs Hermes' own browser sign-in in that same web view.
///
/// Both calls share one persistent cookie store per gateway (`WKWebsiteDataStore(forIdentifier:)` on iOS): the proxy
/// remembers the device, and the browser sign-in that follows reaches the gateway through the proxy session the first
/// call established. (`BrowserAuthPresenting.authenticate` — the browser sign-in half — is inherited.)
public protocol ProxyAuthPresenting: BrowserAuthPresenting {
    /// Loads `url` (the gateway's base URL) and lets the user sign in to whatever the proxy redirects to, second factor
    /// (or passkey) included. Returns the cookies that apply to the gateway host (parent-domain ones such as
    /// `.example.com` included, Hermes' own session cookies excluded) as soon as either
    /// - `accepts` says the gateway answers with them (it is called with the web view's current cookies after pages
    ///   load; it must be cheap and must not throw), or
    /// - the web view is back on a gateway page outside `/auth` (`ProxySignInProgress.hasReturned`).
    /// Throws `AuthError.cancelled` when the user closes the sheet first.
    func signIn(at url: URL, accepts: @escaping @Sendable ([ProxyCookie]) async -> Bool) async throws -> [ProxyCookie]
}

/// Whether the sign-in web view has finished: it is back on the gateway's own origin and outside the `/auth` paths
/// (Hermes' own sign-in endpoints, `/auth/callback` among them, still have the session to set up and redirect from).
public enum ProxySignInProgress {
    public static func hasReturned(to gateway: URL, current: URL?) -> Bool {
        guard let current, current.isSameOrigin(as: gateway) else { return false }
        var prefix = gateway.path
        while prefix.hasSuffix("/") { prefix.removeLast() }
        let path = current.path.hasPrefix(prefix) ? String(current.path.dropFirst(prefix.count)) : current.path
        return path != "/auth" && !path.hasPrefix("/auth/")
    }
}

extension ProxyCookie {
    /// Hermes' own web-session cookies (`hermes_session`, `__Host-hermes_sso_attempt`, …): they belong to the gateway's
    /// cookie sign-in, not to the proxy, and the app authenticates to Hermes with bearer tokens instead.
    public var isHermesOwn: Bool {
        var bare = name.lowercased()
        for prefix in ["__host-", "__secure-"] where bare.hasPrefix(prefix) { bare = String(bare.dropFirst(prefix.count)) }
        return bare.hasPrefix("hermes")
    }
}

extension Array where Element == ProxyCookie {
    /// The proxy's cookies for `gatewayHost`: everything that covers the host except Hermes' own session cookies.
    public func proxyCookies(forGatewayHost host: String) -> [ProxyCookie] {
        scoped(toHost: host).filter { !$0.isHermesOwn }
    }
}

/// Which persistent web-view cookie store belongs to a gateway: one stable UUID per origin
/// (`WKWebsiteDataStore(forIdentifier:)`), so the proxy remembers the device and other gateways stay separate.
public enum ProxyDataStoreID {
    public static func identifier(for url: URL) -> UUID {
        let secure = ["https", "wss"].contains(url.scheme?.lowercased() ?? "https")
        let host = url.host?.lowercased() ?? ""
        let origin = "hermes-proxy-session:\(secure ? "https" : "http")://\(host):\(url.port ?? (secure ? 443 : 80))"
        var bytes = Array(SHA256.hash(data: Data(origin.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50  // version 5 (name-based)
        bytes[8] = (bytes[8] & 0x3F) | 0x80  // RFC 4122 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
