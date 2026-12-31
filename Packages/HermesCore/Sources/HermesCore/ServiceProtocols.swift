import Foundation

/// What a dashboard offers before sign-in.
public struct AuthDiscovery: Hashable, Sendable {
    public var server: ServerAddress
    public var status: ServerStatus
    public var providers: [AuthProviderInfo]
    /// Set when the gateway answered `/api/status` with a redirect to another origin (or HTML instead of JSON): a
    /// sign-in proxy in front of it wants the user signed in first. `status` and `providers` are then placeholders.
    /// The value is the proxy's redirect target when it gave one.
    public var proxyLoginURL: URL?
    public var isBehindSignInProxy: Bool

    public init(
        server: ServerAddress,
        status: ServerStatus,
        providers: [AuthProviderInfo],
        proxyLoginURL: URL? = nil,
        isBehindSignInProxy: Bool = false
    ) {
        self.server = server
        self.status = status
        self.providers = providers
        self.proxyLoginURL = proxyLoginURL
        self.isBehindSignInProxy = isBehindSignInProxy || proxyLoginURL != nil
    }

    /// A gateway that only a sign-in proxy answered. Nothing is known about Hermes' own authentication yet.
    public static func behindProxy(server: ServerAddress, loginURL: URL?) -> Self {
        Self(
            server: server,
            status: ServerStatus(version: nil, authRequired: false, authProviders: [], authFlows: [], gatewayRunning: nil),
            providers: [],
            proxyLoginURL: loginURL,
            isBehindSignInProxy: true
        )
    }

    /// Loopback dashboard with the auth gate off: connect without credentials.
    public var requiresSignIn: Bool { status.authRequired }
    public var passwordProviders: [AuthProviderInfo] { providers.filter(\.supportsPassword) }
    public var browserProviders: [AuthProviderInfo] { providers.filter { !$0.supportsPassword } }
}

/// Presents a URL in a system browser sheet (ASWebAuthenticationSession) for the duration of `until`.
public protocol BrowserAuthPresenting: Sendable {
    /// Shows `url` and runs `until` concurrently. Returns `until`'s value and dismisses the sheet.
    /// Throws `AuthError.cancelled` when the user closes the sheet first.
    func authenticate<T: Sendable>(at url: URL, until: @escaping @Sendable () async throws -> T) async throws -> T
}

/// Sign-in flows. Every successful call returns a ready-to-use `Account` (already validated with `/api/auth/me`).
/// Behind a sign-in proxy: `signInThroughProxy` first, then `behindProxy(_:)` for the rest, which sends the proxy cookies on
/// every request and stores them in the returned `Account`.
public protocol AuthServicing: Sendable {
    func discover(_ server: ServerAddress) async throws -> AuthDiscovery
    /// Presents the proxy's sign-in page, then verifies the cookies it issued with `/api/status` (must answer JSON).
    /// Throws `AuthError.proxySignInFailed` when the proxy still redirects, `AuthError.cancelled` when the user gives up.
    func signInThroughProxy(server: ServerAddress, presenter: any ProxyAuthPresenting) async throws -> [ProxyCookie]
    /// The same service with `cookies` sent on every request; an empty list returns an unchanged service.
    func behindProxy(_ cookies: [ProxyCookie]) -> any AuthServicing
    /// Native broker flow: `/auth/native/authorize` → `/auth/password-login` → `/auth/native/token`.
    func signInWithPassword(server: ServerAddress, provider: String, username: String, password: String) async throws -> Account
    /// RFC 8252 loopback flow through the system browser (OIDC / OAuth providers). `provider == nil` lets the server choose.
    func signInWithBrowser(server: ServerAddress, provider: String?, presenter: any BrowserAuthPresenting) async throws -> Account
    /// Deployment session token used as a bearer.
    func signInWithSessionToken(server: ServerAddress, token: String) async throws -> Account
    /// Loopback dashboards (`auth_required == false`).
    func connectWithoutSignIn(server: ServerAddress) async throws -> Account
}

/// Keychain persistence of the signed-in account.
public protocol AccountStoring: Sendable {
    func load() throws -> Account?
    func save(_ account: Account) throws
    func clear() throws
}

/// Authenticated dashboard REST API for one account. Refreshes tokens transparently (401 → refresh → retry once);
/// throws `AuthError.sessionExpired` when the account can no longer authenticate.
public protocol DashboardServicing: Sendable {
    func status() async throws -> ServerStatus
    func me() async throws -> UserIdentity
    func modelInfo(profile: String?) async throws -> ModelInfo
    /// `GET /api/model/options`: the providers and models the host offers, with their capabilities.
    func modelOptions(profile: String?) async throws -> ModelOptions
    /// `order=recent`, `archived=exclude`; pinned rows the server back-fills beyond `limit` are kept.
    /// `profile: ProfileScope.all` merges every profile's sessions (rows carry their `profile`; the default profile's is `nil`).
    func listSessions(profile: String?, limit: Int, offset: Int) async throws -> SessionPage
    func searchSessions(query: String, profile: String?, limit: Int) async throws -> [SessionSummary]
    /// Full stored transcript, oldest first.
    func messages(sessionID: String, profile: String?) async throws -> [RawMessage]
    /// The newest `limit` stored rows, oldest first (`order=latest`): a cheap look at the end of a long transcript, to see
    /// what another client added to a chat that is open here.
    func recentMessages(sessionID: String, profile: String?, limit: Int) async throws -> [RawMessage]

    // Fenced mutations (mutation-snapshot → PATCH/DELETE with request_id + expected_revision/generation).
    func setPinned(_ pinned: Bool, sessionID: String, profile: String?) async throws
    func setArchived(_ archived: Bool, sessionID: String, profile: String?) async throws
    func setUnread(_ unread: Bool, sessionID: String, profile: String?) async throws
    /// `nil` or empty clears the title.
    func rename(sessionID: String, title: String?, profile: String?) async throws
    /// Idempotent: an already-deleted session succeeds.
    func deleteSession(sessionID: String, profile: String?) async throws

    // MARK: Agents (profiles)

    /// `GET /api/skills?profile=`: the profile's installed skills with category, description and on/off state.
    func skills(profile: String?) async throws -> [SkillInfo]
    /// `GET /api/profiles/{name}/soul`: the agent's instructions (SOUL.md); empty when it has none.
    func soul(profile: String) async throws -> String
    /// `DELETE /api/profiles/{name}`. Idempotent: an agent that is already gone succeeds. The default profile cannot be deleted.
    func deleteProfile(name: String) async throws -> ProfileDeletion
    /// `PUT /api/config?profile=` with `agent.reasoning_effort`: the agent's default reasoning level. The route of a server with
    /// session authority, whose `config.set` writes a global level only through a session.
    func setAgentReasoning(name: String, effort: ReasoningEffort) async throws

    /// Image bytes for a host path referenced as `@image:<path>` (`/api/media`).
    func media(path: String) async throws -> Data
    /// `POST /api/chat/image-upload?profile=`: puts a picture into the agent's upload folder, the only one a submit's
    /// `attachments` may name. An HTTP body has no keepalive to miss, so it takes as long as the link needs; `progress`
    /// reports bytes sent. `nil`: this server has no such route.
    func uploadImage(
        _ data: Data,
        mimeType: String,
        filename: String,
        profile: String?,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> HostImage?
    /// The bytes of any file on the host (`GET /api/files/read`: JSON with a base64 `data_url`, up to 100 MB): documents,
    /// PDFs, Office files, archives. For previews of attachments and `MEDIA:` files; images use `media(path:)`.
    func fileData(path: String) async throws -> Data
    /// Server-side speech-to-text. Throws `DashboardError.transcriptionUnavailable` when the host has no STT provider.
    func transcribe(audio: Data, mimeType: String, profile: String?) async throws -> String

    /// Closes the client for good (the session ended): every call afterwards, on any service this client implements,
    /// throws `CancellationError` without reaching the server, including calls from tasks that were started earlier but
    /// only run now. Takes effect at once and is not undone.
    func close()
}

/// An account whose proxy cookies can be replaced without signing the account out.
public protocol ProxySessionRenewing: Sendable {
    /// Replaces the account's proxy cookies after the user signed in to the proxy again, persists them and lets requests
    /// through again.
    func renewProxyCookies(_ cookies: [ProxyCookie]) async
}

/// Scheduled jobs (`/api/cron/*`). Every call about one job carries the job's `profile` (`nil` = the default agent):
/// the server resolves the owner again, but the hint spares it a search.
public protocol CronServicing: Sendable {
    /// Every agent's jobs (`profile=all`).
    func cronJobs() async throws -> [CronJob]
    func cronJob(id: String, profile: String?) async throws -> CronJob
    /// Newest first; `limit` 1–100. A profile whose session store does not exist yet has no runs.
    func cronRuns(jobID: String, profile: String?, limit: Int) async throws -> [CronRun]
    func createCronJob(body: [String: JSONValue], profile: String?) async throws -> CronJob
    func updateCronJob(id: String, updates: [String: JSONValue], profile: String?) async throws -> CronJob
    func pauseCronJob(id: String, profile: String?) async throws -> CronJob
    func resumeCronJob(id: String, profile: String?) async throws -> CronJob
    /// Runs the job now. The server answers when the run has finished, so this call takes as long as the run (up to a day);
    /// a job that is already running answers `DashboardError.conflict`.
    func triggerCronJob(id: String, profile: String?) async throws -> CronJob
    /// Asks the running attempt to stop; it settles within a few seconds (poll the job).
    func cancelCronRun(id: String, profile: String?) async throws -> CronCancelResult
    /// Idempotent: a job that is already gone succeeds.
    func deleteCronJob(id: String, profile: String?) async throws
    func cronDeliveryTargets(profile: String?) async throws -> [CronDeliveryTarget]
    func cronBlueprints(profile: String?) async throws -> [CronBlueprint]
    func instantiateCronBlueprint(key: String, values: [String: String], profile: String?) async throws -> CronJob
}

public enum AuthError: Error, Equatable, Sendable {
    case invalidCredentials
    case rateLimited
    case providerUnavailable(String)
    case unknownProvider
    case cancelled
    case stateMismatch
    case insecureServer
    /// The Hermes session ended: the core API rejects the credential and it cannot be refreshed.
    case sessionExpired
    /// The sign-in proxy in front of the gateway stopped accepting the account's cookies (confirmed by a second, silent check
    /// of the core API). The account is kept: the user signs in to the proxy again (`ProxySessionRenewing`).
    case proxySessionExpired
    /// The web view finished the proxy sign-in but the gateway still does not answer JSON with those cookies.
    case proxySignInFailed
    case unexpected(String)
}

public enum DashboardError: Error, Equatable, Sendable {
    case unreachable(String)
    case http(status: Int, detail: String?)
    case decoding(String)
    case transcriptionUnavailable(String)
    case notFound
    case conflict(String)
}
