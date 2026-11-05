import Foundation

/// Bearer tokens issued by `/auth/native/token` or `/auth/native/refresh`.
public struct TokenSet: Hashable, Codable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var provider: String?
    public var userID: String?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?, provider: String?, userID: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.provider = provider
        self.userID = userID
    }

    /// True when the access token expires within `margin` of `now`.
    public func needsRefresh(now: Date, margin: TimeInterval = 60) -> Bool {
        guard let expiresAt, refreshToken != nil else { return false }
        return expiresAt.timeIntervalSince(now) <= margin
    }
}

/// How requests to one dashboard authenticate.
public enum Credential: Hashable, Codable, Sendable {
    /// Loopback dashboard with the auth gate off.
    case none
    /// Native sign-in (password broker or browser/OIDC); refreshable.
    case bearer(TokenSet)
    /// Deployment session token (`HERMES_DASHBOARD_SESSION_TOKEN`); sent as a bearer, never refreshed.
    case sessionToken(String)
}

/// A signed-in dashboard. Persisted in the Keychain.
public struct Account: Hashable, Codable, Sendable {
    public var server: ServerAddress
    public var credential: Credential
    /// Shown in Settings; from `/api/auth/me`.
    public var displayName: String?
    /// Session cookies of the sign-in proxy in front of the gateway (empty when there is none). Sent as a `Cookie`
    /// header on every request to the gateway, WebSocket upgrade included.
    public var proxyCookies: [ProxyCookie]

    public init(server: ServerAddress, credential: Credential, displayName: String? = nil, proxyCookies: [ProxyCookie] = []) {
        self.server = server
        self.credential = credential
        self.displayName = displayName
        self.proxyCookies = proxyCookies
    }

    enum CodingKeys: String, CodingKey {
        case server, credential, displayName, proxyCookies
    }

    /// Accounts stored before proxy support have no `proxyCookies` key.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        server = try container.decode(ServerAddress.self, forKey: .server)
        credential = try container.decode(Credential.self, forKey: .credential)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        proxyCookies = try container.decodeIfPresent([ProxyCookie].self, forKey: .proxyCookies) ?? []
    }

    public var isBehindSignInProxy: Bool { !proxyCookies.isEmpty }
}
