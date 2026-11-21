import HermesCore
import Observation
import SwiftUI

/// Which chats wait for the user's answer to an approval or clarify request ("Needs your input" on Desktop).
///
/// Three sources, because the server only pushes a request to the socket attached to its session:
/// - requests pushed to this socket (`serverRequests()`), withdrawn by `request.cancel` / `approval.cancelled` or
///   by the end of the turn;
/// - `open_requests` of a `session.resume` (reported by the chat screen through `replace`) and answers given there
///   (`resolve`);
/// - `session.active_list` (`status == "waiting"`), the only view of sessions this socket is not attached to,
///   refreshed on every `sessions.changed` / new request / reconnect, and polled slowly while the app is in the
///   foreground as a backstop.
///
/// A chat awaits input while any source says so; the `session.active_list` reading is authoritative for requests
/// that were already tracked before it was asked.
@MainActor
@Observable
final class AwaitingInput {
    /// Stored ids of the chats that wait for an answer.
    private(set) var storedIDs: Set<String> = []
    /// Stored ids of the chats whose turn runs right now (`session.active_list`: `working` or `streaming`).
    private(set) var workingIDs: Set<String> = []

    /// `session.active_list` has answered (and nothing has failed since): the live status below is the truth. Before that,
    /// or while the gateway cannot be asked, a list falls back to the server's `is_active`, which stays set for minutes
    /// after a turn ended and for a turn that was interrupted.
    private(set) var hasLiveStatus = false

    /// Whether the chat's turn runs now: the live status once known, `serverActive` (the list's `is_active`) before.
    func isWorking(_ storedID: String, serverActive: Bool) -> Bool {
        hasLiveStatus ? workingIDs.contains(storedID) : serverActive
    }

    /// Number of chats that wait for an answer (the Chats tab badge).
    var count: Int { storedIDs.count }

    /// What each tab's badge shows. A bot's waiting Bot Chat is hidden from the Chats list (it opens from the Bots tab,
    /// whose row marks it), so it counts on the Bots tab and never on Chats: a badge counts what its tab can show.
    /// `botSessionIDs` are the ids of every bot's Bot Chat.
    func badges(botSessionIDs: Set<String>) -> (chats: Int, bots: Int) {
        let bots = storedIDs.intersection(botSessionIDs.union(botChats)).count
        return (storedIDs.count - bots, bots)
    }

    /// The profile a stored session was opened under (`""` = default agent), learned from chat screens.
    @ObservationIgnored private var profileByStored: [String: String] = [:]

    /// `nil` = never seen; `.some(nil)` = the default agent.
    func knownProfile(forStored storedID: String) -> String?? {
        profileByStored[storedID].map { $0.isEmpty ? nil : $0 }
    }

    /// A chat screen attached to `storedID` under `profile`; `isBotChat` when it is that agent's Bot Chat (which the
    /// Bots list only learns about later).
    func learn(storedID: String, profile: String?, isBotChat: Bool = false) {
        profileByStored[storedID] = ProfileScope.normalized(profile) ?? ""
        if isBotChat { botChats.insert(storedID) }
    }

    func isKnownBotChat(_ storedID: String) -> Bool { botChats.contains(storedID) }

    @ObservationIgnored private var botChats: Set<String> = []

    /// The Lock Screen (or the activity) answered `requestID`: the chat stops waiting at once, in the tracked state and
    /// in the server's last `session.active_list` reading, and the server is asked again.
    func answered(requestID: String, storedID: String?) {
        forget([requestID])
        if let storedID, !tracked.values.contains(where: { entry in
            entry.request.sessionID.flatMap { runtimeToStored[$0] } == storedID
        }) {
            serverWaiting.remove(storedID)
            publish()
            requestRefresh()
        }
    }

    func isAwaiting(_ storedID: String) -> Bool { storedIDs.contains(storedID) }

    private struct Tracked {
        var request: ServerRequest
        /// Order of arrival; a `session.active_list` answer only overrules requests that arrived before it was asked.
        var order: Int
    }

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let live: LiveRefresh
    @ObservationIgnored private var tracked: [String: Tracked] = [:]
    @ObservationIgnored private var runtimeToStored: [String: String] = [:]
    /// Stored ids `session.active_list` last reported as waiting.
    @ObservationIgnored private var serverWaiting: Set<String> = []
    @ObservationIgnored private var counter = 0
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// The clock a connection operation's deadline is read against.
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored private var isForeground = true
    /// The Live Activity follows the chat screen's answers and the server's `open_requests` through these.
    @ObservationIgnored var onRequestResolved: ((_ requestID: String) -> Void)?
    @ObservationIgnored var onRequestsReplaced: (
        (_ runtimeID: String, _ storedID: String, _ open: [ServerRequest], _ turnStartedAt: Date?) -> Void
    )?

    /// The stored session a runtime id was seen to belong to (`session.resume`, title events, `session.active_list`).
    func storedID(forRuntime runtimeID: String) -> String? { runtimeToStored[runtimeID] }

    init(gateway: any GatewayServicing, sleep: @escaping Sleep = Sleeper.real, pollInterval: Duration = .seconds(30)) {
        self.sleep = sleep
        self.pollInterval = pollInterval
        live = LiveRefresh(
            gateway: gateway, configuration: .init(coalescing: .zero, staleAfter: 0), sleep: sleep, now: Date.init,
            isTrigger: { if case .sessionsChanged = $0 { true } else { false } }
        )
        self.gateway = gateway
        live.fetch = { [weak self] _ in await self?.refresh() }
    }

    /// Starts listening and polling. Idempotent.
    func start() {
        guard tasks.isEmpty else { return }
        live.start { [weak self] event in self?.receive(event) }
        let requests = gateway.serverRequests()
        tasks = [
            Task { [weak self] in
                for await request in requests { self?.receive(request) }
            },
            Task { [weak self, sleep, pollInterval] in
                while !Task.isCancelled {
                    await self?.poll()
                    do { try await sleep(pollInterval) } catch { return }
                }
            },
        ]
    }

    func stop() {
        onRequestResolved = nil
        onRequestsReplaced = nil
        live.stop()
        tasks.forEach { $0.cancel() }
        tasks = []
        tracked = [:]
        runtimeToStored = [:]
        serverWaiting = []
        workingIDs = []
        hasLiveStatus = false
        publish()
    }

    /// The app moved to the foreground (or away): the poll runs only in the foreground, and coming back asks at once.
    func setForeground(_ isForeground: Bool) {
        self.isForeground = isForeground
        if isForeground { live.request() }
    }

    /// The first call asks at once; later ones follow the pushes slowly.
    private func poll() async {
        guard isForeground else { return }
        if live.state == .idle { await live.loadIfNeeded() } else { live.request() }
    }

    // MARK: Fed by the gateway streams

    func receive(_ request: ServerRequest) {
        if request.isSettledConnection {
            resolve(requestID: request.id)
            return
        }
        counter += 1
        tracked[request.id] = Tracked(request: request, order: counter)
        publish()
        // The runtime id may not be mapped to a stored id yet.
        if let runtime = request.sessionID, runtimeToStored[runtime] == nil { requestRefresh() }
    }

    func receive(_ event: GatewayEvent) {
        switch event.kind {
        case let .requestCancelled(requestID):
            resolve(requestID: requestID)
        case let .approvalCancelled(requestIDs):
            forget(tracked.values.map(\.request).filter {
                $0.isWithdrawn(byQueueIDs: requestIDs, sessionID: event.sessionID)
            }.map(\.id))
        case .messageStart:
            guard let runtime = event.sessionID, !runtime.isEmpty, let stored = runtimeToStored[runtime] else {
                requestRefresh()
                return
            }
            workingIDs.insert(stored)
            requestRefresh()
        case .messageComplete, .error:
            // A finished turn cannot still wait for an answer, and no longer runs.
            guard let runtime = event.sessionID, !runtime.isEmpty else { return }
            if let stored = runtimeToStored[runtime] { workingIDs.remove(stored) }
            dropRequests(ofRuntime: runtime)
            requestRefresh()
        case let .sessionTitle(stored, _):
            if let runtime = event.sessionID, let stored, !runtime.isEmpty { runtimeToStored[runtime] = stored }
        default:
            break
        }
    }

    // MARK: Fed by the chat screen

    /// The request was answered (or no longer exists).
    func resolve(requestID: String) {
        forget([requestID])
        onRequestResolved?(requestID)
    }

    /// `session.resume` reported what the session waits for: it replaces everything known about that session. `turnStartedAt`
    /// is the gateway's start of the turn it runs, for the Live Activity to count from.
    func replace(runtimeID: String, storedID: String, with open: [ServerRequest], turnStartedAt: Date? = nil) {
        runtimeToStored[runtimeID] = storedID
        onRequestsReplaced?(runtimeID, storedID, open, turnStartedAt)
        for (id, entry) in tracked where entry.request.sessionID == runtimeID { tracked[id] = nil }
        if open.isEmpty { serverWaiting.remove(storedID) }
        for request in open { receive(request, mappedTo: runtimeID) }
        publish()
    }

    private func receive(_ request: ServerRequest, mappedTo runtimeID: String) {
        counter += 1
        var request = request
        // Open requests carry the runtime id in their params; keep it if the server left it out.
        if request.sessionID == nil { request = request.withSessionID(runtimeID) }
        tracked[request.id] = Tracked(request: request, order: counter)
    }

    // MARK: session.active_list

    /// Asks the server which sessions wait: coalesced, one round trip at a time, applied in order.
    func requestRefresh() {
        live.request()
    }

    /// One `session.active_list` round trip, applied. A failed request keeps what is known.
    func refresh() async {
        let ticket = live.beginFetch()
        let startedAt = counter
        guard let sessions = try? await gateway.activeSessions() else {
            hasLiveStatus = false
            live.markLoaded()
            return
        }
        // Cancelled (sign-out), or a newer answer already landed.
        guard !Task.isCancelled, live.accept(ticket) else { return }
        var waiting: Set<String> = []
        var working: Set<String> = []
        for session in sessions {
            runtimeToStored[session.runtimeID] = session.storedID
            if session.isRunningTurn { working.insert(session.storedID) }
            if session.isAwaitingInput {
                waiting.insert(session.storedID)
            } else {
                // The server no longer waits: forget requests tracked before the question was asked.
                for (id, entry) in tracked where entry.order <= startedAt && entry.request.isReportedAsWaiting
                    && entry.request.sessionID == session.runtimeID {
                    tracked[id] = nil
                }
            }
        }
        serverWaiting = waiting
        workingIDs = working
        hasLiveStatus = true
        publish()
    }

    // MARK: Internals

    private func dropRequests(ofRuntime runtime: String) {
        forget(tracked.filter { $0.value.request.sessionID == runtime }.map(\.key))
    }

    /// Forgets answered / withdrawn requests. The server's own flag for their session is cleared at once (a second,
    /// unseen request brings it back with the refresh that follows).
    private func forget(_ ids: [String]) {
        var affected: Set<String> = []
        for id in ids {
            guard let entry = tracked.removeValue(forKey: id) else { continue }
            if let runtime = entry.request.sessionID, let stored = runtimeToStored[runtime] { affected.insert(stored) }
        }
        guard !affected.isEmpty else { return }
        for stored in affected where !tracked.values.contains(where: { entry in
            entry.request.sessionID.flatMap { runtimeToStored[$0] } == stored
        }) {
            serverWaiting.remove(stored)
        }
        publish()
        requestRefresh()
    }

    private func publish() {
        var ids = serverWaiting
        let date = now()
        for entry in tracked.values where !entry.request.isExpiredOperation(at: date) {
            if let runtime = entry.request.sessionID, let stored = runtimeToStored[runtime] { ids.insert(stored) }
        }
        if ids != storedIDs { storedIDs = ids }
    }
}

extension EnvironmentValues {
    @Entry var awaitingInput: AwaitingInput?
}

extension ServerRequest {
    fileprivate func withSessionID(_ id: String) -> ServerRequest {
        switch self {
        case var .approval(request):
            request.sessionID = id
            return .approval(request)
        case var .clarify(request):
            request.sessionID = id
            return .clarify(request)
        case var .connection(request):
            request.sessionID = id
            return .connection(request)
        case var .input(request):
            request.sessionID = id
            return .input(request)
        case var .other(request):
            request.sessionID = id
            return .other(request)
        }
    }

    /// A connection operation whose deadline passed: the server settles it by itself, and a missed settlement frame must
    /// not leave its chat marked as waiting for good.
    fileprivate func isExpiredOperation(at date: Date) -> Bool {
        guard case let .connection(operation) = self, operation.deadlineAt > 0 else { return false }
        return Date(timeIntervalSince1970: operation.deadlineAt) < date
    }
}
