import Foundation

/// The base URL of a Hermes dashboard, normalized (scheme + host + optional port + optional path prefix, no trailing slash).
public struct ServerAddress: Hashable, Codable, Sendable, CustomStringConvertible {
    public let baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }

    public var description: String { baseURL.absoluteString }

    /// `baseURL` + `path` (absolute path such as `/api/status`) + optional query items.
    public func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let prefix = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = prefix + path
        let items = query.filter { $0.value != nil }
        components.percentEncodedQueryItems = items.isEmpty ? nil : items.map {
            URLQueryItem(name: $0.name, value: $0.value?.addingPercentEncoding(withAllowedCharacters: .queryValueAllowed))
        }
        return components.url!
    }

    /// The `ws`/`wss` URL for `path`.
    public func webSocketURL(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: url(path, query: query), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        return components.url!
    }
}

public enum ServerAddressError: Error, Equatable, Sendable {
    case empty
    case invalid
    case insecureRemote(host: String)
}

extension ServerAddress {
    /// Parses user input such as `hermes.example.com`, `192.168.1.5:9119` or `https://host/prefix/`.
    ///
    /// Without a scheme, local hosts get `http://` and everything else `https://`.
    /// Plain `http` is only allowed for hosts that never leave a private network (see `allowsPlainHTTP`).
    public static func parse(_ input: String) throws(ServerAddressError) -> ServerAddress {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty }

        let hasScheme = trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
        var candidate = trimmed
        if !hasScheme {
            let hostPart = String(trimmed.split(separator: "/", maxSplits: 1).first ?? "")
            let host = hostOnly(fromAuthority: hostPart)
            candidate = (allowsPlainHTTP(host: host) ? "http://" : "https://") + trimmed
        }

        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { throw .invalid }

        if scheme == "http", !allowsPlainHTTP(host: host) {
            throw .insecureRemote(host: host)
        }

        components.scheme = scheme
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        while components.path.hasSuffix("/") { components.path.removeLast() }
        guard let url = components.url else { throw .invalid }
        return ServerAddress(baseURL: url)
    }

    /// Loopback, RFC 1918, link-local, CGNAT/Tailscale (100.64.0.0/10), `*.local`, `*.ts.net`, single-label hosts.
    public static func allowsPlainHTTP(host rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
        if !host.contains(".") && !host.contains(":") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = labels.compactMap { UInt8($0) }.map(Int.init)
        guard labels.count == 4, octets.count == 4 else {
            guard host.contains(":") else { return false }
            return host.hasPrefix("fe80:") || host.hasPrefix("fd") || host.hasPrefix("fc")
        }
        switch (octets[0], octets[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    private static func hostOnly(fromAuthority authority: String) -> String {
        if authority.hasPrefix("["), let end = authority.firstIndex(of: "]") {
            return String(authority[authority.index(after: authority.startIndex)..<end])
        }
        return String(authority.split(separator: ":").first ?? "")
    }
}

extension CharacterSet {
    /// RFC 3986 query value characters minus `&`, `=`, `+` so values round-trip through form decoders.
    static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+;")
        return set
    }()
}
