import Foundation
import HermesCore
import os

/// Authenticated REST client for one signed-in account (backend contract §4).
///
/// Token handling: bearer tokens are refreshed proactively when `TokenSet.needsRefresh` and reactively on a 401
/// (request is retried once). Concurrent callers share one refresh. When the account can no longer authenticate,
/// `onSessionExpired` runs exactly once and calls throw `AuthError.sessionExpired`.
///
/// What ends the account: only the core API. A 401 that survives the refresh on a core call, or a refresh the server
/// rejects, signs the account out. A *side* request (media, file transfers, the file browser, transcription, the WebSocket
/// ticket) that is refused or answered by a sign-in proxy is first checked against `/api/auth/me`: when that still answers,
/// only the request fails (`DashboardError.http`), and when the proxy answers it too the proxy session has lapsed
/// (`AuthError.proxySessionExpired`, `onProxySessionChange(true)`): the account stays and the user signs in to the proxy again.
///
/// One sign-in has one refresh grant and the server rotates it on every use, so exactly one holder may refresh it: a second
/// holder's refresh with the already-rotated token reads as theft and the server revokes the whole grant. A holder that is not
/// that one (the Watch: the iPhone owns the grant) is given `renewTokens` and no refresh token; it asks the owner for a fresh
/// access token and never calls `/auth/native/refresh`.
///
/// A refresh that fails for a reason that says nothing about the grant (a 5xx, a 429, no network) is not repeated by every
/// request: the next attempt waits (2 s, doubling, at most 5 min, or what `Retry-After` asks), and callers in the meantime get
/// the last failure without a request being made. 400, 401 and 403 still end the account.
public actor DashboardClient: DashboardServicing, CronServicing, MemoryServicing, ProxySessionRenewing {
    /// Asks the owner of the sign-in for an access token to replace `stale`; whatever it returns is used without a refresh token.
    public typealias TokenRenewal = @Sendable (_ stale: TokenSet) async throws -> TokenSet

    public internal(set) var account: Account

    let store: (any AccountStoring)?
    let transport: any HTTPTransport
    /// Shut by `close()`; the transport and the request entry points check it.
    nonisolated let gate: RequestGate
    let now: @Sendable () -> Date
    private let onSessionExpired: @Sendable () -> Void
    let onProxySessionChange: @Sendable (_ lapsed: Bool) -> Void
    nonisolated let renewal: TokenRenewal?
    var refreshTask: Task<Void, any Error>?
    /// Refreshes in a row that failed for a reason other than the grant, and when the next one may go out.
    var refreshFailures = 0
    var refreshBlock: (until: Date, error: any Error)?
    var retryAfterHint: TimeInterval?
    static let refreshBackoffBase: TimeInterval = 2
    static let refreshBackoffCap: TimeInterval = 300
    var didExpire = false
    /// The proxy answered the core API in place of the gateway; cleared by the next answer from the gateway itself.
    var proxyLapsed = false
    /// The running core check and the cookie generation it started with (see `coreCheck`).
    var coreCheckTask: (generation: Int, task: Task<CoreCheck, Never>)?
    /// Counts replacements of the proxy cookies; a core check's verdict counts only for the generation it started with.
    var proxyCookieGeneration = 0

    private static let defaultTimeout: TimeInterval = 30
    private static let transcribeTimeout: TimeInterval = 120
    /// A search the user is waiting on while they type: a server that does not answer in this time has failed it.
    private static let searchTimeout: TimeInterval = 12
    private static let messagePageSize = 500
    private static let maxMessagePages = 200

    public init(
        account: Account,
        store: (any AccountStoring)?,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        now: @escaping @Sendable () -> Date = Date.init,
        onProxySessionChange: @escaping @Sendable (_ lapsed: Bool) -> Void = { _ in },
        renewTokens: TokenRenewal? = nil,
        onSessionExpired: @escaping @Sendable () -> Void
    ) {
        self.renewal = renewTokens
        self.account = account
        self.store = store
        let gate = RequestGate()
        self.gate = gate
        self.transport = GatedTransport(base: transport, gate: gate)
        self.now = now
        self.onProxySessionChange = onProxySessionChange
        self.onSessionExpired = onSessionExpired
    }

    nonisolated public func close() {
        gate.close()
    }

    // MARK: Read endpoints

    public func status() async throws -> ServerStatus {
        try await getJSON("/api/status")
    }

    public func me() async throws -> UserIdentity {
        try await getJSON("/api/auth/me")
    }

    public func modelInfo(profile: String?) async throws -> ModelInfo {
        try await getJSON("/api/model/info", query: [profileItem(profile)])
    }

    public func modelOptions(profile: String?) async throws -> ModelOptions {
        try await getJSON("/api/model/options", query: [profileItem(profile)])
    }

    public func listSessions(profile: String?, limit: Int, offset: Int) async throws -> SessionPage {
        struct Envelope: Decodable {
            var sessions: [SessionSummary]
            var total: Int?
        }
        let everyProfile = profile == ProfileScope.all
        let query = [
            URLQueryItem(name: "limit", value: String(everyProfile ? min(limit, 500) : limit)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "order", value: "recent"),
            URLQueryItem(name: "archived", value: "exclude"),
            Self.excludeCronItem,
            profileItem(profile),
        ]
        let envelope: Envelope
        if everyProfile {
            // One merged list across every profile; a host without the endpoint only has its own sessions.
            do {
                envelope = try await getJSON("/api/profiles/sessions", query: query)
            } catch DashboardError.notFound {
                envelope = try await getJSON("/api/sessions", query: Array(query.dropLast()))
            }
        } else {
            envelope = try await getJSON("/api/sessions", query: query)
        }
        // The server back-fills pinned rows beyond `limit`; they are kept on purpose.
        Self.log.debug("""
            sessions page offset=\(offset) profile=\(profile ?? "-", privacy: .private) rows=\(envelope.sessions.count) \
            pinned=\(envelope.sessions.filter(\.pinned).count) total=\(envelope.total ?? -1)
            """)
        return SessionPage(sessions: envelope.sessions, total: envelope.total ?? envelope.sessions.count)
    }

    public func searchSessions(query: String, profile: String?, limit: Int) async throws -> [SessionSummary] {
        struct Envelope: Decodable { var results: [SessionSummary] }
        let envelope: Envelope = try await decoded(Call(
            method: .get, path: "/api/sessions/search",
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "limit", value: String(limit)),
                Self.excludeCronItem,
                profileItem(profile),
            ],
            timeout: Self.searchTimeout
        ))
        return envelope.results
    }

    public func messages(sessionID: String, profile: String?) async throws -> [RawMessage] {
        struct Envelope: Decodable {
            struct Pagination: Decodable {
                var limit: Int?
                var returned: Int?
            }

            var messages: [RawMessage]
            var pagination: Pagination?
        }
        var collected: [RawMessage] = []
        var offset = 0
        for _ in 0..<Self.maxMessagePages {
            var query = [
                profileItem(profile),
                URLQueryItem(name: "limit", value: String(Self.messagePageSize)),
                URLQueryItem(name: "order", value: "oldest"),
            ]
            if offset > 0 { query.append(URLQueryItem(name: "offset", value: String(offset))) }
            let page: Envelope = try await getJSON("/api/sessions/\(sessionID)/messages", query: query)
            collected += page.messages
            // A full page (by the server's own page size) means there may be more.
            let pageSize = page.pagination?.limit ?? Self.messagePageSize
            guard !page.messages.isEmpty, page.messages.count >= pageSize else { return collected }
            offset += page.messages.count
        }
        // Returning a silently truncated transcript would show a wrong history; refuse instead.
        throw DashboardError.decoding("transcript too large: more than \(Self.maxMessagePages * Self.messagePageSize) messages")
    }

    public func recentMessages(sessionID: String, profile: String?, limit: Int) async throws -> [RawMessage] {
        struct Envelope: Decodable { var messages: [RawMessage] }
        let envelope: Envelope = try await getJSON("/api/sessions/\(sessionID)/messages", query: [
            profileItem(profile),
            URLQueryItem(name: "limit", value: String(max(1, min(limit, Self.messagePageSize)))),
            URLQueryItem(name: "order", value: "latest"),
        ])
        return envelope.messages
    }

    // MARK: Fenced mutations

    public func setPinned(_ pinned: Bool, sessionID: String, profile: String?) async throws {
        try await patch(sessionID: sessionID, profile: profile, fields: ["pinned": pinned])
    }

    public func setArchived(_ archived: Bool, sessionID: String, profile: String?) async throws {
        // Archiving also unpins, as Desktop does.
        let fields: [String: Any] = archived ? ["archived": true, "pinned": false] : ["archived": false]
        try await patch(sessionID: sessionID, profile: profile, fields: fields)
    }

    public func setUnread(_ unread: Bool, sessionID: String, profile: String?) async throws {
        try await patch(sessionID: sessionID, profile: profile, fields: ["unread": unread])
    }

    public func rename(sessionID: String, title: String?, profile: String?) async throws {
        try await patch(sessionID: sessionID, profile: profile, fields: ["title": title ?? ""])
    }

    public func deleteSession(sessionID: String, profile: String?) async throws {
        do {
            try await fenced(sessionID: sessionID, profile: profile) { snapshot, requestID in
                var query = [
                    profileItem(profile),
                    URLQueryItem(name: "request_id", value: requestID),
                    URLQueryItem(name: "expected_revision", value: String(snapshot.runtimeRevision)),
                    URLQueryItem(name: "expected_generation", value: String(snapshot.runtimeGeneration)),
                ]
                query.removeAll { $0.value == nil }
                return Call(method: .delete, path: "/api/sessions/\(sessionID)", query: query)
            }
        } catch DashboardError.notFound {
            return  // Already gone: deleting is idempotent.
        }
    }

    private func patch(sessionID: String, profile: String?, fields: [String: Any]) async throws {
        try await fenced(sessionID: sessionID, profile: profile) { snapshot, requestID in
            var body = fields
            if let profile { body["profile"] = profile }
            body["request_id"] = requestID
            body["expected_revision"] = snapshot.runtimeRevision
            body["expected_generation"] = snapshot.runtimeGeneration
            return Call(method: .patch, path: "/api/sessions/\(sessionID)", body: serializeJSON(body))
        }
    }

    /// snapshot → write carrying the snapshot's fence. A 409 that is not "identity required" means the session moved
    /// between snapshot and write: take a fresh snapshot and retry once.
    private func fenced(
        sessionID: String, profile: String?, build: (MutationSnapshot, String) -> Call
    ) async throws {
        var retried = false
        while true {
            let snapshot: MutationSnapshot = try await getJSON(
                "/api/sessions/\(sessionID)/mutation-snapshot", query: [profileItem(profile)]
            )
            guard snapshot.exists else { throw DashboardError.notFound }
            let call = build(snapshot, UUID().uuidString.lowercased())
            let (data, response) = try await send(call)
            if response.statusCode == 409, !retried, !Self.requiresIdentity(data) {
                retried = true
                continue
            }
            try Self.ensureSuccess(data, response)
            return
        }
    }

    private static func requiresIdentity(_ data: Data) -> Bool {
        String(data: data, encoding: .utf8)?.contains("mutation_identity_required") == true
    }

    // MARK: Agents (profiles)

    public func skills(profile: String?) async throws -> [SkillInfo] {
        try await getJSON("/api/skills", query: [profileItem(profile)])
    }

    public func soul(profile: String) async throws -> String {
        struct Envelope: Decodable { var content: String? }
        let envelope: Envelope = try await getJSON("/api/profiles/\(Self.pathComponent(profile))/soul")
        return envelope.content ?? ""
    }

    public func deleteProfile(name: String) async throws -> ProfileDeletion {
        struct Reply: Decodable {
            var settlementPending: Bool?
            enum CodingKeys: String, CodingKey { case settlementPending = "settlement_pending" }
        }
        do {
            let reply: Reply = try await decoded(Call(method: .delete, path: "/api/profiles/\(Self.pathComponent(name))"))
            return ProfileDeletion(settlementPending: reply.settlementPending ?? false)
        } catch DashboardError.notFound {
            return ProfileDeletion()  // Already gone: deleting is idempotent.
        }
    }

    public func setAgentReasoning(name: String, effort: ReasoningEffort) async throws {
        let body = try Self.json(["config": .object(["agent": .object(["reasoning_effort": .string(effort.rawValue)])])])
        let (data, response) = try await send(Call(method: .put, path: "/api/config", query: [profileItem(name)], body: body))
        try Self.ensureSuccess(data, response)
    }

    static func pathComponent(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? name
    }

    // MARK: Media, transcription, gateway

    public func transcribe(audio: Data, mimeType: String, profile: String?) async throws -> String {
        struct Envelope: Decodable { var transcript: String? }
        let body = serializeJSON([
            "data_url": "data:\(mimeType);base64,\(audio.base64EncodedString())",
            "mime_type": mimeType,
        ])
        let call = Call(
            method: .post, path: "/api/audio/transcribe", query: [profileItem(profile)], body: body,
            timeout: Self.transcribeTimeout, scope: .side
        )
        let (data, response) = try await send(call)
        if response.statusCode == 400, let detail = errorDetail(in: data), detail.hasPrefix("No STT provider") {
            throw DashboardError.transcriptionUnavailable(detail)
        }
        try Self.ensureSuccess(data, response)
        return try decodeJSON(Envelope.self, from: data).transcript ?? ""
    }

    /// A fresh `/api/ws` URL for one connection attempt: `?ticket=` minted via `/api/auth/ws-ticket` for bearer
    /// credentials, `?token=` for session tokens (the server mints tickets only for OAuth sessions), no query for
    /// loopback dashboards. Tickets are single use.
    func gatewayConnectionURL() async throws -> URL {
        try await socketURL(path: "/api/ws")
    }

    /// `gatewayConnectionURL()` for any authenticated socket path of the dashboard (`/api/ws`, the audio streams).
    func socketURL(path: String, extra: [URLQueryItem] = []) async throws -> URL {
        let server = account.server
        switch account.credential {
        case .none:
            return server.webSocketURL(path, query: extra)
        case let .sessionToken(token):
            return server.webSocketURL(path, query: [URLQueryItem(name: "token", value: token)] + extra)
        case .bearer:
            struct Ticket: Decodable { var ticket: String }
            let ticket: Ticket = try await decoded(Call(method: .post, path: "/api/auth/ws-ticket", scope: .side))
            return server.webSocketURL(path, query: [URLQueryItem(name: "ticket", value: ticket.ticket)] + extra)
        }
    }

    /// `gatewayConnectionURL()` as a request for the WebSocket upgrade, carrying the account's proxy cookies.
    public func gatewayConnectionRequest() async throws -> URLRequest {
        try gate.checkOpen()
        var request = URLRequest(url: try await gatewayConnectionURL())
        request.attachProxyCookies(account.proxyCookies, now: now())
        return request
    }

    // MARK: Scheduled jobs

    private static let triggerTimeout: TimeInterval = 24 * 60 * 60
    private static let cronRunLimits = 1...100

    /// Cron-produced sessions belong to their job's run history, not to the chat lists (Desktop's `recents` slice).
    private static let excludeCronItem = URLQueryItem(name: "exclude_sources", value: CronSource.excludedFromChats.joined(separator: ","))

    public func cronJobs() async throws -> [CronJob] {
        try await getJSON("/api/cron/jobs", query: [URLQueryItem(name: "profile", value: ProfileScope.all)])
    }

    public func cronJob(id: String, profile: String?) async throws -> CronJob {
        try await getJSON(Self.cronPath(id), query: [profileItem(profile)])
    }

    public func cronRuns(jobID: String, profile: String?, limit: Int) async throws -> [CronRun] {
        struct Envelope: Decodable { var runs: [CronRun] }
        let query = [
            profileItem(profile),
            URLQueryItem(name: "limit", value: String(min(max(limit, Self.cronRunLimits.lowerBound), Self.cronRunLimits.upperBound))),
        ]
        do {
            let envelope: Envelope = try await getJSON(Self.cronPath(jobID) + "/runs", query: query)
            return envelope.runs
        } catch DashboardError.http(status: 503, _) {
            return []  // The agent's session store does not exist until its first session: no runs yet.
        }
    }

    public func createCronJob(body: [String: JSONValue], profile: String?) async throws -> CronJob {
        try await decoded(Call(method: .post, path: "/api/cron/jobs", query: [profileItem(profile)], body: try Self.json(body)))
    }

    public func updateCronJob(id: String, updates: [String: JSONValue], profile: String?) async throws -> CronJob {
        try await decoded(Call(
            method: .put, path: Self.cronPath(id), query: [profileItem(profile)],
            body: try Self.json(["updates": .object(updates)])
        ))
    }

    public func pauseCronJob(id: String, profile: String?) async throws -> CronJob {
        try await decoded(Call(method: .post, path: Self.cronPath(id) + "/pause", query: [profileItem(profile)]))
    }

    public func resumeCronJob(id: String, profile: String?) async throws -> CronJob {
        try await decoded(Call(method: .post, path: Self.cronPath(id) + "/resume", query: [profileItem(profile)]))
    }

    public func triggerCronJob(id: String, profile: String?) async throws -> CronJob {
        try await decoded(Call(
            method: .post, path: Self.cronPath(id) + "/trigger", query: [profileItem(profile)], timeout: Self.triggerTimeout
        ))
    }

    public func cancelCronRun(id: String, profile: String?) async throws -> CronCancelResult {
        try await decoded(Call(method: .post, path: Self.cronPath(id) + "/cancel", query: [profileItem(profile)]))
    }

    public func deleteCronJob(id: String, profile: String?) async throws {
        do {
            let (data, response) = try await send(Call(method: .delete, path: Self.cronPath(id), query: [profileItem(profile)]))
            try Self.ensureSuccess(data, response)
        } catch DashboardError.notFound {
            return  // Already gone: deleting is idempotent.
        }
    }

    public func cronDeliveryTargets(profile: String?) async throws -> [CronDeliveryTarget] {
        struct Envelope: Decodable { var targets: [CronDeliveryTarget] }
        let envelope: Envelope = try await getJSON("/api/cron/delivery-targets", query: [profileItem(profile)])
        return envelope.targets
    }

    public func cronBlueprints(profile: String?) async throws -> [CronBlueprint] {
        struct Envelope: Decodable { var blueprints: [CronBlueprint] }
        let envelope: Envelope = try await getJSON("/api/cron/blueprints", query: [profileItem(profile)])
        return envelope.blueprints
    }

    public func instantiateCronBlueprint(key: String, values: [String: String], profile: String?) async throws -> CronJob {
        let body = try Self.json(["blueprint": .string(key), "values": .object(values.mapValues(JSONValue.string))])
        return try await decoded(Call(
            method: .post, path: "/api/cron/blueprints/instantiate", query: [profileItem(profile)],
            body: body
        ))
    }

    private static func cronPath(_ id: String) -> String { "/api/cron/jobs/\(pathComponent(id))" }

    static func json(_ object: [String: JSONValue]) throws -> Data {
        try JSONEncoder().encode(object)
    }

    // MARK: Request pipeline

    /// What a request says about the account. A refusal of a `.core` request is a verdict on the account; a refusal of a
    /// `.side` request (a download, a picture, a file listing, a transcription, the WebSocket ticket) is checked against the
    /// core API before anything is concluded.
    enum Scope: Sendable {
        case core
        case side
    }

    struct Call {
        var method: HTTPMethod
        var path: String
        var query: [URLQueryItem] = []
        var body: Data?
        var timeout: TimeInterval = DashboardClient.defaultTimeout
        var scope: Scope = .core
    }

    /// A sign-in proxy answered in place of the gateway (`ProxyChallenge`). Never leaves the client: `authenticated` turns it
    /// into a request failure or a proxy lapse.
    struct ProxyAnswered: Error {
        var status: Int
    }

    func profileItem(_ profile: String?) -> URLQueryItem {
        URLQueryItem(name: "profile", value: profile?.nonEmpty)
    }

    func getJSON<T: Decodable>(_ path: String, query: [URLQueryItem] = [], scope: Scope = .core) async throws -> T {
        try await decoded(Call(method: .get, path: path, query: query, scope: scope))
    }

    func decoded<T: Decodable>(_ call: Call) async throws -> T {
        let (data, response) = try await send(call)
        try Self.ensureSuccess(data, response)
        return try decodeJSON(T.self, from: data)
    }

    static let log = Logger(subsystem: "xyz.kuvshynov.hermes", category: "dashboard")

    static func ensureSuccess(_ data: Data, _ response: HTTPURLResponse) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let detail = errorDetail(in: data)
        log.error("""
            HTTP \(response.statusCode) \(response.url?.path ?? "?", privacy: .private): \(detail ?? "-", privacy: .private)
            """)
        switch response.statusCode {
        case 404: throw DashboardError.notFound
        case 409: throw DashboardError.conflict(detail ?? "Conflict")
        default: throw DashboardError.http(status: response.statusCode, detail: detail)
        }
    }

    func urlRequest(for call: Call) -> URLRequest {
        var request = URLRequest.make(
            call.method, account.server.url(call.path, query: call.query), headers: account.credential.authorizationHeaders,
            timeout: call.timeout
        )
        if let body = call.body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Sends `call` with the current credential: refresh first when the access token is about to expire, and once more
    /// after a 401. Returns the raw response for the caller to interpret.
    func send(_ call: Call) async throws -> (Data, HTTPURLResponse) {
        try await authenticated({ urlRequest(for: call) }, scope: call.scope, deliver: { try await deliver($0) })
    }

    /// Sends `request` with the account's proxy cookies. A sign-in proxy answering instead of the gateway (redirect to
    /// another origin, HTML where JSON belongs) throws `ProxyAnswered`. The redirect is never followed, so no credential
    /// leaves the gateway's origin.
    func deliver(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.attachProxyCookies(account.proxyCookies, now: now())
        let (data, response) = try await transport.perform(request)
        return try gatewayAnswered(request, data, response, htmlSuccessIsChallenge: account.isBehindSignInProxy)
    }

    func performRefresh(current: TokenSet) async throws {
        if let renewal {
            try await renew(current, through: renewal)
            return
        }
        guard let refreshToken = current.refreshToken else { throw expire() }
        var body: [String: Any] = ["refresh_token": refreshToken]
        if let provider = current.provider { body["provider"] = provider }
        let request = URLRequest.make(.post, account.server.url("/auth/native/refresh"), json: body)
        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await deliver(request)
        } catch let answered as ProxyAnswered {
            throw await settle(answered)
        }
        switch response.statusCode {
        case 200..<300:
            let tokens = try decodeJSON(NativeTokenResponse.self, from: data).tokenSet(fallback: current)
            account.credential = .bearer(tokens)
            persistIfStillSignedIn(replacing: current)
        case 400, 401, 403:
            throw expire()
        default:
            retryAfterHint = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw DashboardError.http(status: response.statusCode, detail: errorDetail(in: data))
        }
    }

    /// Writes the rotated tokens only while the store still holds the credential they replace. A refresh that was in
    /// flight during sign-out (store cleared) or an account switch must not resurrect the old account; the new tokens
    /// then live in memory only. The check is load-then-save, so a clear racing in between the two calls could still
    /// lose; the `AccountStoring` contract has no atomic compare-and-set.
    func persistIfStillSignedIn(replacing replaced: TokenSet) {
        guard let store else { return }
        let stored: Account?
        do {
            stored = try store.load()
        } catch {
            Self.log.error("could not read the stored account to persist rotated tokens: \(String(describing: error), privacy: .private)")
            return
        }
        guard let stored, stored.server == account.server,
              case let .bearer(storedTokens) = stored.credential, storedTokens.accessToken == replaced.accessToken
        else { return }
        // A failed Keychain write must not break the live session; the next launch would sign in again.
        do {
            try store.save(account)
        } catch {
            Self.log.error("could not persist rotated tokens: \(String(describing: error), privacy: .private)")
        }
    }

    func expire() -> AuthError {
        if !didExpire {
            didExpire = true
            onSessionExpired()
        }
        return .sessionExpired
    }
}
