import Foundation
import HermesCore
import os

/// Authenticated REST client for one signed-in account (backend contract §4).
///
/// Token handling: bearer tokens are refreshed proactively when `TokenSet.needsRefresh` and reactively on a 401
/// (request is retried once). Concurrent callers share one refresh. When the account can no longer authenticate,
/// `onSessionExpired` runs exactly once and calls throw `AuthError.sessionExpired`.
public actor DashboardClient: DashboardServicing, CronServicing, MemoryServicing {
    public private(set) var account: Account

    private let store: (any AccountStoring)?
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    private let onSessionExpired: @Sendable () -> Void
    private var refreshTask: Task<Void, any Error>?
    private var didExpire = false

    private static let defaultTimeout: TimeInterval = 30
    private static let transcribeTimeout: TimeInterval = 120
    private static let messagePageSize = 500
    private static let maxMessagePages = 200

    public init(
        account: Account,
        store: (any AccountStoring)?,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        now: @escaping @Sendable () -> Date = Date.init,
        onSessionExpired: @escaping @Sendable () -> Void
    ) {
        self.account = account
        self.store = store
        self.transport = transport
        self.now = now
        self.onSessionExpired = onSessionExpired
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
            sessions page offset=\(offset) profile=\(profile ?? "-", privacy: .public) rows=\(envelope.sessions.count) \
            pinned=\(envelope.sessions.filter(\.pinned).count) total=\(envelope.total ?? -1)
            """)
        return SessionPage(sessions: envelope.sessions, total: envelope.total ?? envelope.sessions.count)
    }

    public func searchSessions(query: String, profile: String?, limit: Int) async throws -> [SessionSummary] {
        struct Envelope: Decodable { var results: [SessionSummary] }
        let envelope: Envelope = try await getJSON("/api/sessions/search", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: String(limit)),
            Self.excludeCronItem,
            profileItem(profile),
        ])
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

    private static func pathComponent(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? name
    }

    // MARK: Media, transcription, gateway

    public func media(path: String) async throws -> Data {
        struct Envelope: Decodable {
            var dataURL: String
            enum CodingKeys: String, CodingKey { case dataURL = "data_url" }
        }
        let envelope: Envelope = try await getJSON("/api/media", query: [URLQueryItem(name: "path", value: path)])
        guard let comma = envelope.dataURL.firstIndex(of: ","),
              envelope.dataURL[..<comma].hasSuffix(";base64"),
              let data = Data(base64Encoded: String(envelope.dataURL[envelope.dataURL.index(after: comma)...]))
        else { throw DashboardError.decoding("/api/media returned a malformed data URL") }
        return data
    }

    public func transcribe(audio: Data, mimeType: String, profile: String?) async throws -> String {
        struct Envelope: Decodable { var transcript: String? }
        let body = serializeJSON([
            "data_url": "data:\(mimeType);base64,\(audio.base64EncodedString())",
            "mime_type": mimeType,
        ])
        let call = Call(
            method: .post, path: "/api/audio/transcribe", query: [profileItem(profile)], body: body,
            timeout: Self.transcribeTimeout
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
        let server = account.server
        switch account.credential {
        case .none:
            return server.webSocketURL("/api/ws")
        case let .sessionToken(token):
            return server.webSocketURL("/api/ws", query: [URLQueryItem(name: "token", value: token)])
        case .bearer:
            struct Ticket: Decodable { var ticket: String }
            let ticket: Ticket = try await decoded(Call(method: .post, path: "/api/auth/ws-ticket"))
            return server.webSocketURL("/api/ws", query: [URLQueryItem(name: "ticket", value: ticket.ticket)])
        }
    }

    /// `gatewayConnectionURL()` as a request for the WebSocket upgrade, carrying the account's proxy cookies.
    public func gatewayConnectionRequest() async throws -> URLRequest {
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

    private static func json(_ object: [String: JSONValue]) throws -> Data {
        try JSONEncoder().encode(object)
    }

    // MARK: Memory

    public func memoryEntries(profile: String?) async throws -> [MemoryEntry] {
        let graph: MemoryGraph = try await getJSON("/api/learning/graph", query: [profileItem(profile)])
        return graph.entries
    }

    public func memoryEntryText(id: String, profile: String?) async throws -> String {
        struct Envelope: Decodable { var content: String? }
        let (data, response) = try await send(Call(
            method: .get, path: "/api/learning/node", query: [URLQueryItem(name: "id", value: id), profileItem(profile)]
        ))
        try Self.ensureMemorySuccess(data, response)
        return try decodeJSON(Envelope.self, from: data).content ?? ""
    }

    public func updateMemoryEntry(id: String, text: String, profile: String?) async throws {
        let body = try Self.json(["id": .string(id), "content": .string(text)])
        let (data, response) = try await send(Call(method: .put, path: "/api/learning/node", query: [profileItem(profile)], body: body))
        try Self.ensureMemorySuccess(data, response)
    }

    public func deleteMemoryEntry(id: String, profile: String?) async throws {
        let body = try Self.json(["id": .string(id)])
        let (data, response) = try await send(Call(method: .delete, path: "/api/learning/node", query: [profileItem(profile)], body: body))
        try Self.ensureMemorySuccess(data, response)
    }

    public func memorySettings(profile: String?) async throws -> MemorySettings {
        try await getJSON("/api/config", query: [profileItem(profile)])
    }

    public func setMemoryFile(_ file: MemoryFile, enabled: Bool, profile: String?) async throws {
        let body = try Self.json(MemorySettings.configBody(file: file, enabled: enabled))
        let (data, response) = try await send(Call(method: .put, path: "/api/config", query: [profileItem(profile)], body: body))
        try Self.ensureSuccess(data, response)
    }

    public func memoryStatus(profile: String?) async throws -> MemoryStatus {
        try await getJSON("/api/memory", query: [profileItem(profile)])
    }

    public func selectMemoryProvider(_ name: String, profile: String?) async throws {
        let body = try Self.json(["provider": .string(name)])
        let (data, response) = try await send(Call(method: .put, path: "/api/memory/provider", query: [profileItem(profile)], body: body))
        try Self.ensureSuccess(data, response)
    }

    public func memoryProviderConfig(name: String, profile: String?) async throws -> MemoryProviderConfig {
        try await getJSON(Self.memoryProviderPath(name), query: [profileItem(profile)])
    }

    public func saveMemoryProviderConfig(name: String, values: [String: JSONValue], profile: String?) async throws {
        let body = try Self.json(["values": .object(values)])
        let (data, response) = try await send(Call(
            method: .put, path: Self.memoryProviderPath(name), query: [profileItem(profile)], body: body
        ))
        try Self.ensureSuccess(data, response)
    }

    public func resetMemory(_ target: MemoryResetTarget, profile: String?) async throws -> [String] {
        struct Reply: Decodable { var deleted: [String]? }
        let body = try Self.json(["target": .string(target.rawValue)])
        let reply: Reply = try await decoded(Call(method: .post, path: "/api/memory/reset", query: [profileItem(profile)], body: body))
        return reply.deleted ?? []
    }

    private static func memoryProviderPath(_ name: String) -> String { "/api/memory/providers/\(pathComponent(name))/config" }

    /// The learning-node routes answer a refused change with 400/404 and a `detail`: an entry whose text changed (or that
    /// is gone) is "stale", an edit the store will not take (over budget, empty) is `rejected`.
    private static func ensureMemorySuccess(_ data: Data, _ response: HTTPURLResponse) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let detail = errorDetail(in: data)
        switch (response.statusCode, detail) {
        case (400, let detail?) where detail.contains("stale") || detail.contains("out of range"),
             (404, let detail?) where detail.contains("stale") || detail.contains("out of range") || detail.hasSuffix("not found"):
            throw MemoryError.entryChanged
        case (400, let detail?):
            throw MemoryError.rejected(detail)
        default:
            try ensureSuccess(data, response)
        }
    }

    // MARK: Request pipeline

    private struct Call {
        var method: HTTPMethod
        var path: String
        var query: [URLQueryItem] = []
        var body: Data?
        var timeout: TimeInterval = DashboardClient.defaultTimeout
    }

    private func profileItem(_ profile: String?) -> URLQueryItem {
        URLQueryItem(name: "profile", value: profile?.nonEmpty)
    }

    private func getJSON<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await decoded(Call(method: .get, path: path, query: query))
    }

    private func decoded<T: Decodable>(_ call: Call) async throws -> T {
        let (data, response) = try await send(call)
        try Self.ensureSuccess(data, response)
        return try decodeJSON(T.self, from: data)
    }

    private static let log = Logger(subsystem: "xyz.kuvshynov.hermes", category: "dashboard")

    private static func ensureSuccess(_ data: Data, _ response: HTTPURLResponse) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let detail = errorDetail(in: data)
        log.error("""
            HTTP \(response.statusCode) \(response.url?.path ?? "?", privacy: .public): \(detail ?? "-", privacy: .private)
            """)
        switch response.statusCode {
        case 404: throw DashboardError.notFound
        case 409: throw DashboardError.conflict(detail ?? "Conflict")
        default: throw DashboardError.http(status: response.statusCode, detail: detail)
        }
    }

    private func urlRequest(for call: Call) -> URLRequest {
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
    private func send(_ call: Call) async throws -> (Data, HTTPURLResponse) {
        if didExpire { throw AuthError.sessionExpired }

        if case let .bearer(tokens) = account.credential, tokens.needsRefresh(now: now()) {
            do {
                try await refresh(replacing: tokens.accessToken)
            } catch AuthError.sessionExpired {
                throw AuthError.sessionExpired
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Could not reach the refresh endpoint: the access token may still be good for this request.
            }
        }

        let credentialUsed = account.credential
        let first = try await deliver(urlRequest(for: call))
        guard first.1.statusCode == 401 else { return first }

        guard case let .bearer(tokens) = credentialUsed, tokens.refreshToken != nil else { throw expire() }
        try await refresh(replacing: tokens.accessToken)
        let second = try await deliver(urlRequest(for: call))
        if second.1.statusCode == 401 { throw expire() }
        return second
    }

    /// Sends `request` with the account's proxy cookies. A sign-in proxy answering instead of the gateway (redirect to
    /// another origin, HTML where JSON belongs) means the proxy session is gone: the account has expired. The redirect is
    /// never followed, so no credential leaves the gateway's origin.
    private func deliver(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.attachProxyCookies(account.proxyCookies, now: now())
        let (data, response) = try await transport.perform(request)
        if let url = request.url,
           ProxyChallenge.detect(response, data: data, requestURL: url, htmlSuccessIsChallenge: account.isBehindSignInProxy) != nil {
            throw expire()
        }
        return (data, response)
    }

    /// Single-flight refresh. `staleAccessToken` is the token that just failed (or is about to expire): when the
    /// account already holds a different one, another caller refreshed in the meantime.
    private func refresh(replacing staleAccessToken: String) async throws {
        guard case let .bearer(current) = account.credential else { throw expire() }
        guard current.accessToken == staleAccessToken else { return }
        if let inFlight = refreshTask {
            try await inFlight.value
            return
        }
        guard let refreshToken = current.refreshToken else { throw expire() }
        let task = Task { try await self.performRefresh(current: current, refreshToken: refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh(current: TokenSet, refreshToken: String) async throws {
        var body: [String: Any] = ["refresh_token": refreshToken]
        if let provider = current.provider { body["provider"] = provider }
        let request = URLRequest.make(.post, account.server.url("/auth/native/refresh"), json: body)
        let (data, response) = try await deliver(request)
        switch response.statusCode {
        case 200..<300:
            let tokens = try decodeJSON(NativeTokenResponse.self, from: data).tokenSet(fallback: current)
            account.credential = .bearer(tokens)
            persistIfStillSignedIn(replacing: current)
        case 400, 401, 403:
            throw expire()
        default:
            throw DashboardError.http(status: response.statusCode, detail: errorDetail(in: data))
        }
    }

    /// Writes the rotated tokens only while the store still holds the credential they replace. A refresh that was in
    /// flight during sign-out (store cleared) or an account switch must not resurrect the old account; the new tokens
    /// then live in memory only. The check is load-then-save, so a clear racing in between the two calls could still
    /// lose; the `AccountStoring` contract has no atomic compare-and-set.
    private func persistIfStillSignedIn(replacing replaced: TokenSet) {
        guard let store else { return }
        let stored: Account?
        do {
            stored = try store.load()
        } catch {
            Self.log.error("could not read the stored account to persist rotated tokens: \(String(describing: error), privacy: .public)")
            return
        }
        guard let stored, stored.server == account.server,
              case let .bearer(storedTokens) = stored.credential, storedTokens.accessToken == replaced.accessToken
        else { return }
        // A failed Keychain write must not break the live session; the next launch would sign in again.
        do {
            try store.save(account)
        } catch {
            Self.log.error("could not persist rotated tokens: \(String(describing: error), privacy: .public)")
        }
    }

    private func expire() -> AuthError {
        if !didExpire {
            didExpire = true
            onSessionExpired()
        }
        return .sessionExpired
    }
}
