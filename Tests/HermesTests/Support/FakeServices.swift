import Foundation
import HermesCore
import Synchronization

/// A gate a test opens explicitly: `wait()` suspends until `open()` (and returns at once afterwards).
final class AsyncGate: Sendable {
    private let state = Mutex((isOpen: false, waiters: [CheckedContinuation<Void, Never>]()))

    /// How many callers are suspended at the gate right now.
    var waiterCount: Int { state.withLock { $0.waiters.count } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let passThrough = state.withLock { state -> Bool in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if passThrough { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// Scriptable `DashboardServicing` for view-model tests. Every call is recorded in `calls`.
final class FakeDashboard: DashboardServicing, ProxySessionRenewing {
    struct State {
        var calls: [String] = []
        var sessionsResult: Result<SessionPage, any Error> = .success(SessionPage(sessions: [], total: 0))
        /// Per-offset override of `sessionsResult` (pagination tests).
        var sessionsByOffset: [Int: Result<SessionPage, any Error>] = [:]
        /// `limit` of every `listSessions` call, in order.
        var sessionLimits: [Int] = []
        var searchResult: Result<[SessionSummary], any Error> = .success([])
        /// Per-profile override of `searchResult` (`""` = the default profile).
        var searchByProfile: [String: Result<[SessionSummary], any Error>] = [:]
        /// Per-profile gate (`""` = the default profile): that profile's search suspends (after recording the call) until it opens.
        var searchGates: [String: AsyncGate] = [:]
        /// `profile` of every `listSessions` / `searchSessions` call, in order.
        var listProfiles: [String?] = []
        var searchProfiles: [String?] = []
        var messagesResult: Result<[RawMessage], any Error> = .success([])
        /// While set, `messages` suspends (after recording the call) until the gate opens.
        var messagesGate: AsyncGate?
        /// What `recentMessages` answers (the tail another client's message shows in); the full transcript when unset.
        var recentMessagesResult: Result<[RawMessage], any Error>?
        /// While set, `recentMessages` suspends (after recording the call) until the gate opens.
        var recentMessagesGate: AsyncGate?
        var mutationError: (any Error)?
        var transcribeResult: Result<String, any Error> = .success("")
        var mediaResult: Result<Data, any Error> = .success(Data())
        /// The answers of the HTTP image route, one per call; empty: the server has no such route.
        var imageUploads: [Result<HostImage, any Error>] = []
        var imageUploadGate: AsyncGate?
        var statusResult: Result<ServerStatus, any Error> = .success(
            ServerStatus(version: "0.22.7", authRequired: true, authProviders: ["basic"], authFlows: ["native_pkce"], gatewayRunning: true)
        )
        var meResult: Result<UserIdentity, any Error> = .success(
            UserIdentity(userID: "tester", email: nil, displayName: "Tester", provider: "basic")
        )
        var modelInfoResult: Result<ModelInfo, any Error> = .success(
            ModelInfo(model: "anthropic/claude-opus-4.6", provider: "auto", effectiveContextLength: 1_000_000)
        )
        var modelOptionsResult: Result<ModelOptions, any Error> = .success(FakeDashboard.sampleModelOptions)
        /// Held (after the call was recorded) until the gate opens.
        var modelOptionsGate: AsyncGate?
        /// `profile` of every `modelOptions` call, in order.
        var modelOptionsProfiles: [String?] = []
        var skillsResult: Result<[SkillInfo], any Error> = .success([])
        var soulResult: Result<String, any Error> = .success("")
        var deleteProfileResult: Result<ProfileDeletion, any Error> = .success(ProfileDeletion())
        /// Held before `deleteSession` / `setPinned` is recorded, until the gate opens (races with in-flight edits).
        var deleteGate: AsyncGate?
        var pinGate: AsyncGate?
        /// The next `listSessions` call is answered late: it reads the result when issued, then waits for the gate.
        var staleListGate: AsyncGate?
        /// Cookies handed over by a proxy re-sign-in (`ProxySessionRenewing`), in order.
        var proxyRenewals: [[ProxyCookie]] = []
        /// `close()` was called (the session ended).
        var isClosed = false
        /// Runs when `me` fails with `sessionExpired`, as the live client's hook does.
        var onSessionExpired: (@Sendable () -> Void)?
    }

    let state = Mutex(State())
    /// What the file browser's routes (`FilesServicing`, see `SessionEndTests`) answer from.
    let files = FakeFiles()

    var calls: [String] { state.withLock { $0.calls } }

    /// Like the live client: closed for good, every later call throws `CancellationError` and is not recorded.
    func close() {
        state.withLock { $0.isClosed = true }
    }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    /// The gate to wait at, if one is set. `once` consumes it, so only the next call is held.
    private func takeGate(_ gate: WritableKeyPath<State, AsyncGate?>, once: Bool = false) -> AsyncGate? {
        state.withLock { state in
            let held = state[keyPath: gate]
            if once { state[keyPath: gate] = nil }
            return held
        }
    }

    private func record<T>(_ call: String, _ result: (State) -> Result<T, any Error>) throws -> T {
        try state.withLock { state in
            guard !state.isClosed else { throw CancellationError() }
            state.calls.append(call)
            return try result(state).get()
        }
    }

    private func recordMutation(_ call: String) throws {
        try state.withLock { state in
            guard !state.isClosed else { throw CancellationError() }
            state.calls.append(call)
            if let error = state.mutationError { throw error }
        }
    }

    func renewProxyCookies(_ cookies: [ProxyCookie]) async {
        state.withLock { $0.proxyRenewals.append(cookies) }
    }

    func status() async throws -> ServerStatus { try record("status") { $0.statusResult } }
    func me() async throws -> UserIdentity {
        do {
            return try record("me") { $0.meResult }
        } catch AuthError.sessionExpired {
            state.withLock { $0.onSessionExpired }?()
            throw AuthError.sessionExpired
        }
    }
    func modelInfo(profile: String?) async throws -> ModelInfo { try record("modelInfo") { $0.modelInfoResult } }

    /// Like the live host (a free tier with one reasoning model, Anthropic with a fast-capable model) plus one provider
    /// the account has no credentials for.
    static let sampleModelOptions = ModelOptions(
        providers: [
            ModelProviderOption(
                slug: "nous", name: "Nous · free tier", models: ["nous/welcome"],
                capabilities: ["nous/welcome": ModelCapabilities(reasoning: true, canDisableReasoning: true)]
            ),
            ModelProviderOption(
                slug: "anthropic", name: "Anthropic", models: ["claude-opus-5", "claude-sonnet-4-6"],
                capabilities: [
                    "claude-opus-5": ModelCapabilities(fast: true, reasoning: true),
                    "claude-sonnet-4-6": ModelCapabilities(reasoning: true),
                ]
            ),
            ModelProviderOption(slug: "openrouter", name: "OpenRouter", models: ["x/y"], authenticated: false),
        ],
        model: "anthropic/claude-opus-4.6", provider: "auto"
    )

    func modelOptions(profile: String?) async throws -> ModelOptions {
        let (gate, outcome) = try state.withLock { state -> (AsyncGate?, Result<ModelOptions, any Error>) in
            guard !state.isClosed else { throw CancellationError() }
            state.calls.append("modelOptions")
            state.modelOptionsProfiles.append(profile)
            return (state.modelOptionsGate, state.modelOptionsResult)
        }
        await gate?.wait()
        return try outcome.get()
    }

    func listSessions(profile: String?, limit: Int, offset: Int) async throws -> SessionPage {
        state.withLock { $0.sessionLimits.append(limit); $0.listProfiles.append(profile) }
        let page = try record("listSessions(offset:\(offset))") { $0.sessionsByOffset[offset] ?? $0.sessionsResult }
        // A held call answers with what the server said when it was *issued*, after the gate opens: stale data.
        await takeGate(\.staleListGate, once: true)?.wait()
        return page
    }

    func searchSessions(query: String, profile: String?, limit: Int) async throws -> [SessionSummary] {
        state.withLock { $0.searchProfiles.append(profile) }
        let answer = try record("search(\(query))") { $0.searchByProfile[profile ?? ""] ?? $0.searchResult }
        await state.withLock { $0.searchGates[profile ?? ""] }?.wait()
        return answer
    }

    func messages(sessionID: String, profile: String?) async throws -> [RawMessage] {
        let (gate, outcome) = try state.withLock { state -> (AsyncGate?, Result<[RawMessage], any Error>) in
            guard !state.isClosed else { throw CancellationError() }
            state.calls.append("messages(\(sessionID))")
            return (state.messagesGate, state.messagesResult)
        }
        await gate?.wait()
        return try outcome.get()
    }

    func recentMessages(sessionID: String, profile: String?, limit: Int) async throws -> [RawMessage] {
        let (gate, outcome) = try state.withLock { state -> (AsyncGate?, Result<[RawMessage], any Error>) in
            guard !state.isClosed else { throw CancellationError() }
            state.calls.append("recentMessages(\(sessionID))")
            return (state.recentMessagesGate, state.recentMessagesResult ?? state.messagesResult)
        }
        await gate?.wait()
        return try outcome.get()
    }

    func setPinned(_ pinned: Bool, sessionID: String, profile: String?) async throws {
        await takeGate(\.pinGate)?.wait()
        try recordMutation("setPinned(\(pinned),\(sessionID))")
    }

    func setArchived(_ archived: Bool, sessionID: String, profile: String?) async throws {
        try recordMutation("setArchived(\(archived),\(sessionID))")
    }

    func setUnread(_ unread: Bool, sessionID: String, profile: String?) async throws {
        try recordMutation("setUnread(\(unread),\(sessionID))")
    }

    func rename(sessionID: String, title: String?, profile: String?) async throws {
        try recordMutation("rename(\(sessionID),\(title ?? "nil"))")
    }

    func deleteSession(sessionID: String, profile: String?) async throws {
        await takeGate(\.deleteGate)?.wait()
        try recordMutation("delete(\(sessionID))")
    }

    func media(path: String) async throws -> Data { try record("media(\(path))") { $0.mediaResult } }
    /// By default the server has no HTTP image route: pictures go over the socket (`attachImage`).
    func uploadImage(
        _ data: Data,
        mimeType: String,
        filename: String,
        profile: String?,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> HostImage? {
        let (result, gate) = state.withLock { state in
            state.calls.append("uploadImage(\(filename),\(profile ?? "-"))")
            let next = state.imageUploads.isEmpty ? nil : state.imageUploads.removeFirst()
            return (next, state.imageUploadGate)
        }
        guard let result else { return nil }
        progress(TransferProgress(completed: Int64(data.count), total: Int64(data.count) * 2))
        await gate?.wait()
        return try result.get()
    }
    func fileData(path: String) async throws -> Data { try record("fileData(\(path))") { $0.mediaResult } }

    func skills(profile: String?) async throws -> [SkillInfo] { try record("skills(\(profile ?? "nil"))") { $0.skillsResult } }
    func soul(profile: String) async throws -> String { try record("soul(\(profile))") { $0.soulResult } }
    func deleteProfile(name: String) async throws -> ProfileDeletion { try record("deleteProfile(\(name))") { $0.deleteProfileResult } }
    func setAgentReasoning(name: String, effort: ReasoningEffort) async throws {
        try recordMutation("setAgentReasoning(\(name),\(effort.rawValue))")
    }

    func transcribe(audio: Data, mimeType: String, profile: String?) async throws -> String {
        try record("transcribe") { $0.transcribeResult }
    }
}

/// Scriptable `GatewayServicing`. Tests push events/requests with `emit`/`request` and read `calls`.
final class FakeGateway: GatewayServicing {
    struct State {
        var calls: [String] = []
        var eventContinuations: [UUID: AsyncStream<GatewayEvent>.Continuation] = [:]
        var requestContinuations: [UUID: AsyncStream<ServerRequest>.Continuation] = [:]
        var stateContinuations: [UUID: AsyncStream<GatewayConnectionState>.Continuation] = [:]
        /// How many times each event subscriber asked for its next event (see `handledEventCount`).
        var eventPulls: [UUID: Int] = [:]
        var connectionState: GatewayConnectionState = .connected
        var nextRuntimeID = 1
        var resumeRunning = false
        /// `turn_started_at` of the resumed session's running turn (`session.resume`); `nil` is a gateway that does not send it.
        var resumeTurnStartedAt: Date?
        var resumeOpenRequests: [ServerRequest] = []
        /// While set, `resumeSession` suspends (after recording the call) until the gate opens.
        var resumeGate: AsyncGate?
        var resumeError: (any Error)?
        var submitResult: Result<SubmitReceipt, any Error> = .success(SubmitReceipt(status: .streaming, userRowID: 1))
        var submitOrigins: [PromptOrigin] = []
        /// The `submission_id` of every `submit` (and truncating submit), in order: a resend of one message repeats its id.
        var submitIDs: [String] = []
        /// While set, `submit` suspends (after recording the call) until the gate opens: the delivery stays in flight.
        var submitGate: AsyncGate?
        var bots: [BotProfile] = []
        /// Answers of the next `listBots` calls, consumed in order; `bots` answers once the queue is empty.
        var botsQueue: [[BotProfile]] = []
        var avatars: [String: Data] = [:]
        /// Makes `listBots` throw.
        var listBotsError: (any Error)?
        /// Holds the next `listBots` call (after it captured its answer) until the gate opens.
        var listBotsGate: AsyncGate?
        var approvalAnswers: [(id: String, choice: ApprovalChoice)] = []
        var clarifyAnswers: [(id: String, answers: [String: String]?)] = []
        var connectionAnswers: [(id: String, answer: ConnectionAnswer)] = []
        var inputAnswers: [(id: String, value: String)] = []
        var otherAnswers: [(id: String, value: String?)] = []
        /// Makes the connection, input and other-request answers throw (after recording the call).
        var answerError: (any Error)?
        /// Makes `attachImage` throw (after recording the call).
        var attachImageError: (any Error)?
        /// Overrides of every `createSession` call.
        var createOverrides: [SessionOverrides] = []
        /// What `resumeSession` reports about the session's model (default "test-model"), provider, reasoning level and speed.
        var resumeModel: String?
        var resumeProvider: String?
        var resumeReasoning: String?
        var resumeFast: Bool?
        /// Scripted answers of `setSessionModel`, consumed in order; the last one repeats.
        var setModelResults: [Result<ModelSwitchResult, any Error>] = [.success(.applied(model: nil, deferred: false))]
        /// Held (after the call was recorded) until the gate opens.
        var setModelGate: AsyncGate?
        /// Makes `setSessionReasoning` / `setSessionFast` throw.
        var settingError: (any Error)?
        /// `profiles.describe` answers by profile name.
        var descriptions: [String: ProfileDescription] = [:]
        var describeError: (any Error)?
        /// Scripted answers of `configureProfile`, consumed in order; the last one repeats.
        var configureResults: [Result<ProfileConfigureResult, any Error>] = [
            .success(ProfileConfigureResult(ok: true, applied: .init()))
        ]
        /// Name and changes of every `configureProfile` call.
        var configureRequests: [(name: String, changes: ProfileChanges)] = []
        /// Held (after the call was recorded) until the gate opens.
        var configureGate: AsyncGate?
        var createResults: [Result<ProfileCreation, any Error>] = []
        var createRequests: [NewProfile] = []
        var avatarRequests: [(name: String, bytes: Int?)] = []
        var avatarError: (any Error)?
        var profileReasoning: [String: ReasoningEffort] = [:]
        var reasoningError: (any Error)?
        var activeSessions: [ActiveSession] = []
        var activeSessionsError: (any Error)?
    }

    let state = Mutex(State())
    /// Scripted answers of the chat-control calls (see `FakeGateway+ChatControl.swift`).
    let chat = FakeChatControl()

    var calls: [String] { state.withLock { $0.calls } }

    /// Only `start` / `stop` (the session's own warm-up requests, like `listBots`, are not part of the lifecycle).
    var lifecycleCalls: [String] { calls.filter { $0 == "start" || $0 == "stop" } }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    func emit(_ event: GatewayEvent) {
        let continuations = state.withLock { Array($0.eventContinuations.values) }
        for continuation in continuations { continuation.yield(event) }
    }

    func request(_ request: ServerRequest) {
        let continuations = state.withLock { Array($0.requestContinuations.values) }
        for continuation in continuations { continuation.yield(request) }
    }

    func setConnectionState(_ newState: GatewayConnectionState) {
        let continuations = state.withLock { state in
            state.connectionState = newState
            return Array(state.stateContinuations.values)
        }
        for continuation in continuations { continuation.yield(newState) }
    }

    private func record(_ call: String) {
        state.withLock { $0.calls.append(call) }
    }

    func start() async { record("start") }
    func stop() async { record("stop") }
    func reconnectNow() async { record("reconnectNow") }

    func connectionStates() -> AsyncStream<GatewayConnectionState> {
        let (stream, continuation) = AsyncStream.makeStream(of: GatewayConnectionState.self)
        let id = UUID()
        let current = state.withLock { state in
            state.stateContinuations[id] = continuation
            return state.connectionState
        }
        continuation.yield(current)
        continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.stateContinuations.removeValue(forKey: id) } }
        return stream
    }

    func events() -> AsyncStream<GatewayEvent> {
        let (inner, continuation) = AsyncStream.makeStream(of: GatewayEvent.self)
        let id = UUID()
        state.withLock { $0.eventContinuations[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.eventContinuations.removeValue(forKey: id) } }
        // The consumer's own task pulls through this closure, so counting its pulls adds no hop to the delivery.
        let source = EventSource(inner, continuation)
        return AsyncStream(unfolding: { [weak self] in
            self?.state.withLock { $0.eventPulls[id, default: 0] += 1 }
            return await source.next()
        })
    }

    /// The events the subscribers have finished handling: a subscriber that handles each event before it asks for the next
    /// (every `for await` loop does) has handled n events once it asked n + 1 times. Tests wait on this instead of draining
    /// the main actor N times and hoping the burst they emitted has been consumed.
    var handledEventCount: Int { state.withLock { $0.eventPulls.values.reduce(0) { $0 + max($1 - 1, 0) } } }

    func serverRequests() -> AsyncStream<ServerRequest> {
        let (stream, continuation) = AsyncStream.makeStream(of: ServerRequest.self)
        let id = UUID()
        state.withLock { $0.requestContinuations[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.requestContinuations.removeValue(forKey: id) } }
        return stream
    }

    /// True once a view model has subscribed to events (lets tests wait for subscription instead of sleeping).
    var hasEventSubscribers: Bool { state.withLock { !$0.eventContinuations.isEmpty } }

    func createSession(profile: String?, title: String?, hidden: Bool, overrides: SessionOverrides) async throws -> LiveSession {
        state.withLock { state in
            state.calls.append("create(\(profile ?? "nil"),\(title ?? "nil"),\(hidden))")
            state.createOverrides.append(overrides)
            defer { state.nextRuntimeID += 1 }
            return LiveSession(
                runtimeID: "rt\(state.nextRuntimeID)", storedID: "stored\(state.nextRuntimeID)", running: false,
                model: overrides.model?.model ?? "test-model", provider: overrides.model?.provider ?? "test-provider",
                reasoningEffort: overrides.reasoning?.rawValue, fast: overrides.fast
            )
        }
    }

    func setSessionModel(
        runtimeID: String, provider: String, model: String, confirmExpensive: Bool
    ) async throws -> ModelSwitchResult {
        let (gate, outcome) = state.withLock { state -> (AsyncGate?, Result<ModelSwitchResult, any Error>) in
            state.calls.append("setModel(\(runtimeID),\(provider),\(model),\(confirmExpensive))")
            let result = state.setModelResults.count > 1 ? state.setModelResults.removeFirst() : state.setModelResults[0]
            return (state.setModelGate, result)
        }
        await gate?.wait()
        return try outcome.get()
    }

    func setSessionReasoning(runtimeID: String, effort: ReasoningEffort) async throws {
        try state.withLock { state in
            state.calls.append("setReasoning(\(runtimeID),\(effort.rawValue))")
            if let error = state.settingError { throw error }
        }
    }

    func setSessionFast(runtimeID: String, enabled: Bool) async throws {
        try state.withLock { state in
            state.calls.append("setFast(\(runtimeID),\(enabled))")
            if let error = state.settingError { throw error }
        }
    }

    func resumeSession(storedID: String, profile: String?) async throws -> LiveSession {
        let (gate, outcome) = state.withLock { state -> (AsyncGate?, Result<LiveSession, any Error>) in
            state.calls.append("resume(\(storedID))")
            if let error = state.resumeError { return (state.resumeGate, .failure(error)) }
            let live = LiveSession(
                runtimeID: "rt-\(storedID)", storedID: storedID, running: state.resumeRunning, model: state.resumeModel ?? "test-model",
                provider: state.resumeProvider, reasoningEffort: state.resumeReasoning, fast: state.resumeFast,
                openRequests: state.resumeOpenRequests, turnStartedAt: state.resumeRunning ? state.resumeTurnStartedAt : nil
            )
            return (state.resumeGate, .success(live))
        }
        await gate?.wait()
        return try outcome.get()
    }

    func submit(runtimeID: String, text: String, origin: PromptOrigin, submissionID: String) async throws -> SubmitReceipt {
        let (gate, outcome) = state.withLock { state -> (AsyncGate?, Result<SubmitReceipt, any Error>) in
            let suffix: String
            switch origin {
            case .typed: suffix = ""
            case let .voice(interrupted): suffix = interrupted ? ",voice-interrupted" : ",voice"
            case .voiceLive: suffix = ",voice-live"
            }
            state.calls.append("submit(\(runtimeID),\(text)\(suffix))")
            state.submitOrigins.append(origin)
            state.submitIDs.append(submissionID)
            return (state.submitGate, state.submitResult)
        }
        await gate?.wait()
        return try outcome.get()
    }

    func interrupt(runtimeID: String) async throws { record("interrupt(\(runtimeID))") }

    func activeSessions() async throws -> [ActiveSession] {
        try state.withLock { state in
            state.calls.append("activeSessions")
            if let error = state.activeSessionsError { throw error }
            return state.activeSessions
        }
    }

    func attachUploadedImage(runtimeID: String, path: String, mime: String) async throws {
        record("attachUploadedImage(\(runtimeID),\(path),\(mime))")
    }

    func attachImage(runtimeID: String, data: Data, filename: String) async throws -> AttachedImage {
        record("attachImage(\(runtimeID),\(filename))")
        if let error = state.withLock({ $0.attachImageError }) { throw error }
        return AttachedImage(path: "/host/images/\(filename)", name: filename)
    }

    func detachImage(runtimeID: String, path: String) async throws { record("detachImage(\(path))") }

    func attachFile(runtimeID: String, data: Data, mimeType: String, filename: String) async throws -> AttachedFile {
        record("attachFile(\(runtimeID),\(filename))")
        return AttachedFile(path: "/host/attachments/\(filename)", name: filename, refText: "@file:/host/attachments/\(filename)")
    }

    func answer(_ request: ApprovalRequest, choice: ApprovalChoice) async throws {
        state.withLock { state in
            state.calls.append("approval(\(request.id),\(choice.rawValue))")
            state.approvalAnswers.append((request.id, choice))
        }
    }

    func answer(_ request: ClarifyRequest, answers: [String: String]?) async throws {
        state.withLock { state in
            state.calls.append("clarify(\(request.id))")
            state.clarifyAnswers.append((request.id, answers))
        }
    }

    func answer(_ request: ConnectionRequest, with answer: ConnectionAnswer) async throws {
        try state.withLock { state in
            state.calls.append("connection(\(request.id))")
            if let error = state.answerError { throw error }
            state.connectionAnswers.append((request.id, answer))
        }
    }

    func answer(_ request: InputRequest, value: String) async throws {
        try state.withLock { state in
            state.calls.append("input(\(request.id))")
            if let error = state.answerError { throw error }
            state.inputAnswers.append((request.id, value))
        }
    }

    func answer(_ request: OtherRequest, value: String?) async throws {
        try state.withLock { state in
            state.calls.append("other(\(request.id))")
            if let error = state.answerError { throw error }
            state.otherAnswers.append((request.id, value))
        }
    }

    func listBots() async throws -> [BotProfile] {
        let (gate, outcome) = state.withLock { state -> (AsyncGate?, Result<[BotProfile], any Error>) in
            state.calls.append("listBots")
            defer { state.listBotsGate = nil }  // only the next call is held
            if let error = state.listBotsError { return (state.listBotsGate, .failure(error)) }
            if !state.botsQueue.isEmpty { return (state.listBotsGate, .success(state.botsQueue.removeFirst())) }
            return (state.listBotsGate, .success(state.bots))
        }
        await gate?.wait()
        return try outcome.get()
    }

    func botAvatar(profile: String) async throws -> Data? {
        state.withLock { state in
            state.calls.append("botAvatar(\(profile))")
            return state.avatars[profile]
        }
    }

    func describeProfile(name: String) async throws -> ProfileDescription {
        try state.withLock { state in
            state.calls.append("describe(\(name))")
            if let error = state.describeError { throw error }
            return state.descriptions[name] ?? ProfileDescription(name: name)
        }
    }

    func configureProfile(name: String, changes: ProfileChanges) async throws -> ProfileConfigureResult {
        let (gate, outcome) = state.withLock { state -> (AsyncGate?, Result<ProfileConfigureResult, any Error>) in
            state.calls.append("configure(\(name))")
            state.configureRequests.append((name, changes))
            let result = state.configureResults.count > 1 ? state.configureResults.removeFirst() : state.configureResults[0]
            // What the server holds once a `hermes-bots` write landed, so the reload that follows a write shows it.
            if case let .success(done) = result, done.applied.uiMeta == true,
               let look = changes.uiMeta?["hermes-bots"], let index = state.bots.firstIndex(where: { $0.name == name }) {
                state.bots[index].rawMeta = look
                state.bots[index].meta = (try? JSONEncoder().encode(look)).flatMap { try? JSONDecoder().decode(BotMeta.self, from: $0) }
                state.bots[index].metaRevision = (state.bots[index].metaRevision ?? 0) + 1
            }
            return (state.configureGate, result)
        }
        await gate?.wait()
        return try outcome.get()
    }

    func createProfile(_ profile: NewProfile) async throws -> ProfileCreation {
        try state.withLock { state in
            state.calls.append("create-profile(\(profile.name))")
            state.createRequests.append(profile)
            if state.createResults.isEmpty { return ProfileCreation(name: profile.name, soulWritten: profile.soul != nil) }
            let result = state.createResults.count > 1 ? state.createResults.removeFirst() : state.createResults[0]
            return try result.get()
        }
    }

    func setProfileAvatar(name: String, imageData: Data, mimeType: String) async throws {
        try state.withLock { state in
            state.calls.append("avatar(\(name))")
            state.avatarRequests.append((name, imageData.count))
            if let error = state.avatarError { throw error }
        }
    }

    func clearProfileAvatar(name: String) async throws {
        try state.withLock { state in
            state.calls.append("clear-avatar(\(name))")
            state.avatarRequests.append((name, nil))
            if let error = state.avatarError { throw error }
        }
    }

    func profileReasoning(name: String) async throws -> ReasoningEffort {
        try state.withLock { state in
            state.calls.append("reasoning(\(name))")
            if let error = state.reasoningError { throw error }
            return state.profileReasoning[name] ?? .medium
        }
    }

    func setProfileReasoning(name: String, effort: ReasoningEffort) async throws {
        try state.withLock { state in
            state.calls.append("set-reasoning(\(name),\(effort.rawValue))")
            if let error = state.reasoningError { throw error }
            state.profileReasoning[name] = effort
        }
    }
}

/// Scriptable recorder for composer tests.
@MainActor
final class FakeVoiceRecorder: VoiceRecording {
    var isRecording = false
    let levels = VoiceLevels()
    var elapsed: TimeInterval = 0
    var startError: DictationError?
    var stopResult: Result<RecordedAudio, DictationError> = .success(
        RecordedAudio(url: URL(fileURLWithPath: "/tmp/voice.m4a"), duration: 2, mimeType: "audio/mp4")
    )
    private(set) var cancelCount = 0

    func start() async throws {
        if let startError { throw startError }
        isRecording = true
    }

    func stop() async throws -> RecordedAudio {
        isRecording = false
        return try stopResult.get()
    }

    func cancel() {
        isRecording = false
        cancelCount += 1
    }
}

struct FakeTranscriber: SpeechTranscribing {
    var result: Result<String, DictationError>

    func transcribe(_ audio: RecordedAudio) async throws -> String {
        try result.get()
    }
}

/// Polls `condition` on the main actor until it holds or `timeout` passes (a clock deadline, not an iteration count, so
/// work that needs real time off the main actor does not flake). A few yields first, for work that is only queued behind this
/// one; then it sleeps between checks. Many suites wait at the same time on one main actor: when they only yielded, each check
/// ran all the others' again, and on a CI runner's three cores the work they waited for hardly got a turn.
@MainActor
func eventually(timeout: Duration = .seconds(30), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    var checks = 0
    while ContinuousClock.now < deadline {
        if condition() { return true }
        checks += 1
        if checks <= 20 {
            await Task.yield()
        } else {
            try? await Task.sleep(for: .milliseconds(checks <= 200 ? 2 : 10))
        }
        // A cancelled test (its time limit) must not spin: the sleep returns at once then.
        if Task.isCancelled { break }
    }
    return condition()
}

/// The iterator of a `FakeGateway` event stream, advanced by the one task that consumes that stream, one `next()` at a time.
/// Dropping the consumer's stream ends the underlying one, so the subscriber is forgotten as it was with a plain stream.
private final class EventSource: @unchecked Sendable { // single consumer, sequential next() calls: no concurrent access
    private var iterator: AsyncStream<GatewayEvent>.Iterator
    private let continuation: AsyncStream<GatewayEvent>.Continuation

    init(_ stream: AsyncStream<GatewayEvent>, _ continuation: AsyncStream<GatewayEvent>.Continuation) {
        iterator = stream.makeAsyncIterator()
        self.continuation = continuation
    }

    deinit { continuation.finish() }

    func next() async -> GatewayEvent? { await iterator.next() }
}
