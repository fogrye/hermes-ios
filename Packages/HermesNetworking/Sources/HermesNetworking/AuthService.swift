import CryptoKit
import Foundation
import HermesCore

/// Sign-in flows against a Hermes dashboard (see the backend contract §1–§3).
public struct AuthService: AuthServicing {
    private let transport: any HTTPTransport

    /// Loopback redirect URI sent in the password flow. Nothing listens on it: the broker only echoes it back in `next`.
    private static let passwordFlowRedirect = "http://127.0.0.1:53111/callback"

    public init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    // MARK: Discovery

    public func discover(_ server: ServerAddress) async throws -> AuthDiscovery {
        try requireSecure(server)
        let (statusData, statusResponse) = try await transport.perform(.make(.get, server.url("/api/status")))
        guard (200..<300).contains(statusResponse.statusCode) else {
            throw DashboardError.http(status: statusResponse.statusCode, detail: errorDetail(in: statusData))
        }
        let status = try decodeJSON(ServerStatus.self, from: statusData)

        // A dashboard with the auth gate off protects even /api/auth/providers with the SPA session token (401 without it),
        // and there is nothing to choose anyway: the status document alone says "connect without signing in".
        var providers: [AuthProviderInfo] = []
        guard status.authRequired else { return AuthDiscovery(server: server, status: status, providers: providers) }

        let (providerData, providerResponse) = try await transport.perform(.make(.get, server.url("/api/auth/providers")))
        switch providerResponse.statusCode {
        case 200..<300:
            struct Envelope: Decodable { var providers: [AuthProviderInfo] }
            providers = try decodeJSON(Envelope.self, from: providerData).providers
        case 404, 503:
            break  // Provider registry unavailable or not offered: the status document still says what is required.
        default:
            throw DashboardError.http(status: providerResponse.statusCode, detail: errorDetail(in: providerData))
        }
        return AuthDiscovery(server: server, status: status, providers: providers)
    }

    // MARK: Password (native broker flow)

    public func signInWithPassword(server: ServerAddress, provider: String, username: String, password: String) async throws -> Account {
        try requireSecure(server)
        let pkce = PKCE.generate()
        let state = PKCE.randomState()

        let authorizeURL = server.url("/auth/native/authorize", query: [
            URLQueryItem(name: "provider", value: provider),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "redirect_uri", value: Self.passwordFlowRedirect),
            URLQueryItem(name: "state", value: state),
        ])
        let (authorizeData, authorizeResponse) = try await transport.perform(.make(.get, authorizeURL), followRedirects: false)
        guard authorizeResponse.statusCode < 400 else { throw Self.failure(authorizeResponse, authorizeData) }

        let cookieHeader = Self.cookieHeader(from: authorizeResponse, url: authorizeURL)
        guard !cookieHeader.isEmpty else {
            throw AuthError.unexpected("The server did not start a sign-in session.")
        }

        let loginRequest = URLRequest.make(
            .post, server.url("/auth/password-login"), headers: ["Cookie": cookieHeader],
            json: ["provider": provider, "username": username, "password": password, "next": ""]
        )
        let (loginData, loginResponse) = try await transport.perform(loginRequest)
        guard (200..<300).contains(loginResponse.statusCode) else { throw Self.failure(loginResponse, loginData) }

        struct LoginResult: Decodable { var next: String? }
        let login = try decodeJSON(LoginResult.self, from: loginData)
        guard let next = login.next, let code = try Self.authorizationCode(in: next, expectedState: state) else {
            throw AuthError.unexpected("The server did not return an authorization code.")
        }
        return try await finishBrokerSignIn(server: server, code: code, verifier: pkce.verifier)
    }

    // MARK: Browser (RFC 8252 loopback)

    public func signInWithBrowser(server: ServerAddress, provider: String?, presenter: any BrowserAuthPresenting) async throws -> Account {
        try requireSecure(server)
        let pkce = PKCE.generate()
        let state = PKCE.randomState()

        let listener = LoopbackRedirectListener()
        let redirectURI = try await listener.start()
        defer { listener.stop() }

        let authorizeURL = server.url("/auth/native/authorize", query: [
            URLQueryItem(name: "provider", value: provider),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "state", value: state),
        ])
        let callback = try await presenter.authenticate(at: authorizeURL) { try await listener.waitForCallback() }

        guard let code = try Self.authorizationCode(in: callback.absoluteString, expectedState: state) else {
            throw AuthError.unexpected("The server did not return an authorization code.")
        }
        return try await finishBrokerSignIn(server: server, code: code, verifier: pkce.verifier)
    }

    // MARK: Session token / no sign-in

    public func signInWithSessionToken(server: ServerAddress, token: String) async throws -> Account {
        try requireSecure(server)
        return try await validated(server: server, credential: .sessionToken(token))
    }

    public func connectWithoutSignIn(server: ServerAddress) async throws -> Account {
        try requireSecure(server)
        let request = URLRequest.make(.get, server.url("/"), headers: ["Accept": "text/html"])
        let (data, response) = try await transport.perform(request, followRedirects: true)
        guard (200..<300).contains(response.statusCode) else {
            throw DashboardError.http(status: response.statusCode, detail: errorDetail(in: data))
        }
        guard let html = String(data: data, encoding: .utf8), let token = Self.sessionToken(inHTML: html) else {
            throw AuthError.unexpected("The dashboard did not provide a session token.")
        }
        return try await validated(server: server, credential: .sessionToken(token))
    }

    // MARK: Pieces

    private func requireSecure(_ server: ServerAddress) throws {
        guard server.baseURL.scheme?.lowercased() == "http" else { return }
        guard let host = server.baseURL.host, ServerAddress.allowsPlainHTTP(host: host) else {
            throw AuthError.insecureServer
        }
    }

    private func finishBrokerSignIn(server: ServerAddress, code: String, verifier: String) async throws -> Account {
        let request = URLRequest.make(.post, server.url("/auth/native/token"), json: ["code": code, "code_verifier": verifier])
        let (data, response) = try await transport.perform(request)
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 400 || response.statusCode == 401 || response.statusCode == 404 {
                throw AuthError.unexpected(errorDetail(in: data) ?? "The sign-in code was rejected or expired.")
            }
            throw Self.failure(response, data)
        }
        let tokens = try decodeJSON(NativeTokenResponse.self, from: data).tokenSet()
        return try await validated(server: server, credential: .bearer(tokens))
    }

    /// `/api/auth/me` with the new credential; the account is only returned once the server accepts it.
    private func validated(server: ServerAddress, credential: Credential) async throws -> Account {
        let request = URLRequest.make(.get, server.url("/api/auth/me"), headers: credential.authorizationHeaders)
        let (data, response) = try await transport.perform(request)
        switch response.statusCode {
        case 200..<300:
            break
        case 401, 403:
            throw AuthError.invalidCredentials
        default:
            throw DashboardError.http(status: response.statusCode, detail: errorDetail(in: data))
        }
        let identity = try decodeJSON(UserIdentity.self, from: data)
        let name = identity.displayName?.nonEmpty ?? identity.email?.nonEmpty ?? identity.userID.nonEmpty
        return Account(server: server, credential: credential, displayName: name)
    }

    /// Maps a failed broker response (authorize / password-login) to the user-facing error.
    private static func failure(_ response: HTTPURLResponse, _ data: Data) -> any Error {
        let detail = errorDetail(in: data)
        switch response.statusCode {
        case 401: return AuthError.invalidCredentials
        case 429: return AuthError.rateLimited
        case 404: return AuthError.unknownProvider
        case 503: return AuthError.providerUnavailable(detail ?? "The sign-in provider is unreachable.")
        default: return AuthError.unexpected("HTTP \(response.statusCode)" + (detail.map { ": \($0)" } ?? ""))
        }
    }

    /// Every `Set-Cookie` of `response` as one `Cookie` header value. Cookie names vary with the scheme
    /// (`__Host-` / `__Secure-` prefixes over HTTPS), so all of them are replayed.
    private static func cookieHeader(from response: HTTPURLResponse, url: URL) -> String {
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { fields[key] = value }
        }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    /// The `code` of a callback / `next` URL after checking `state`. A provider `error` parameter becomes an `AuthError`.
    static func authorizationCode(in urlString: String, expectedState: String) throws -> String? {
        guard let items = URLComponents(string: urlString)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value?.nonEmpty }
        if let error = value("error") {
            if error == "access_denied" { throw AuthError.cancelled }
            throw AuthError.unexpected(value("error_description") ?? error)
        }
        guard value("state") == expectedState else { throw AuthError.stateMismatch }
        return value("code")
    }

    /// `window.__HERMES_SESSION_TOKEN__="…"` as injected into the SPA shell.
    static func sessionToken(inHTML html: String) -> String? {
        guard let match = html.firstMatch(of: /__HERMES_SESSION_TOKEN__\s*=\s*["']([^"']+)["']/) else { return nil }
        return String(match.1)
    }
}

/// PKCE (RFC 7636) verifier/challenge and `state` generation.
enum PKCE {
    struct Pair {
        var verifier: String
        var challenge: String
    }

    static func generate() -> Pair {
        let verifier = randomBase64URL(byteCount: 32)
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        return Pair(verifier: verifier, challenge: challenge)
    }

    static func randomState() -> String {
        randomBase64URL(byteCount: 16)
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
