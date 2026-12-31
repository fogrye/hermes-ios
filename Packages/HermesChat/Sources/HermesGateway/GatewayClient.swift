import Foundation
import HermesCore

/// JSON-RPC client for the dashboard's `/api/ws` realtime gateway (backend contract §5).
///
/// One socket for the whole account. `start()` connects (fresh URL/ticket from `connectionURL` on every attempt),
/// waits for `gateway.ready`, advertises `client.capabilities`, then pumps frames until the socket drops, after which it
/// reconnects with exponential backoff. Requests issued while (re)connecting wait for the connection (bounded).
/// An authentication rejection (ticket refused, HTTP 401/403, close code 4401/4403) is terminal: the state becomes
/// `.failed(reason:)` and retrying stops until `start()` is called again.
public actor GatewayClient: GatewayServicing {
    public struct Timing: Sendable {
        public var requestTimeout: Duration = .seconds(30)
        /// How long a request waits for a (re)connection before failing with `.notConnected`.
        public var connectWait: Duration = .seconds(15)
        /// How long to wait for `gateway.ready` after the socket opens.
        public var readyTimeout: Duration = .seconds(15)
        /// `gateway.ping` cadence (the backend advertises `heartbeat:true`); `nil` disables.
        public var heartbeatInterval: Duration? = .seconds(15)
        /// Drop the socket when no response arrived for this long while a ping is unanswered.
        public var heartbeatDeadline: TimeInterval = 45
        /// The longest wait between two reconnect attempts: 1, 2, 4, 8 s, then every 10 s. A refused connection costs the server
        /// nothing, and a restart or a deploy is over in seconds to a minute, so a longer sleep only keeps the phone on
        /// "Connecting…" (or a revoked session on its chat) for the rest of it after the server is back.
        public var maxBackoff: TimeInterval = 10
        /// How long `reconnectNow()` waits for a ping answer before it drops the socket.
        public var probeDeadline: Duration = .seconds(3)
        /// The slowest uplink an upload is given time for: a request gets `requestTimeout` plus its frame's size at this rate.
        public var uploadBytesPerSecond = 8_000
        /// From this frame size on, a pending request also holds off the heartbeat: the ping waits behind the frame.
        public var largeFrameBytes = 64_000

        public init() {}
    }

    // MARK: Dependencies

    private let connectionRequest: @Sendable () async throws -> URLRequest
    private let transportFactory: WebSocketRequestTransportFactory
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private let timing: Timing

    // MARK: Subscribers

    nonisolated private let eventHub = Broadcaster<GatewayEvent>()
    nonisolated private let requestHub = Broadcaster<ServerRequest>()
    nonisolated private let stateHub = Broadcaster<GatewayConnectionState>(initial: .disconnected)

    // MARK: Connection state

    private struct Pending {
        var method: String
        var continuation: CheckedContinuation<JSONValue, any Error>
        var timeout: Task<Void, Never>
        /// The caller reads `error.data` (`session.mutate`): an error answer then throws `RPCRefusal`, not `GatewayError.rpc`.
        var keepsErrorData = false
        /// A picture or file on its way out: the pong of a ping sent behind it cannot come back before it has left.
        var isLarge = false
    }

    private struct Waiter {
        var continuation: CheckedContinuation<Void, any Error>
        var timeout: Task<Void, Never>
    }

    private struct AttemptResult {
        var reachedReady = false
        /// Set when the failure is an authentication rejection (terminal).
        var rejection: String?
    }

    private var started = false
    private var runTask: Task<Void, Never>?
    /// Socket whose handshake is still running; `stop()` must be able to close it.
    private var handshakeSocket: (any WebSocketTransport)?
    private var transport: (any WebSocketTransport)?
    private var outbound: AsyncStream<String>.Continuation?
    private var heartbeatTask: Task<Void, Never>?
    private var nextRequestID = 1
    private var heartbeatSequence = 0
    private var awaitingPong = false
    private var lastLiveness = Date.distantPast
    private var attempt = 0
    private var probeTask: Task<Void, Never>?
    private var backoffTimer: Task<Void, Never>?
    private var backoffWoken = false
    /// Set when an unanswered `reconnectNow()` probe dropped the socket: reconnect without the backoff delay.
    private var retryImmediately = false
    private var pending: [Int: Pending] = [:]
    /// What the connected server taught this client (reset with every connection): see `GatewayClient+Mutation.swift`.
    var mutationState = SessionMutationState()
    private var waiters: [UUID: Waiter] = [:]
    private var state: GatewayConnectionState = .disconnected

    /// - Parameters:
    ///   - connectionURL: returns a complete, ready-to-use `ws(s)://…/api/ws?ticket=…` URL; called for every attempt.
    ///     Throwing `AuthError.sessionExpired` (or `DashboardError.http` 401/403) is treated as an authentication rejection.
    ///   - transportFactory: opens the socket (default: `URLSessionWebSocketTransport`).
    ///   - sleep: backoff / timeout / heartbeat delays (injectable for tests).
    ///   - now: clock for heartbeat liveness.
    ///   - jitter: value in `0..<1` seconds added to each reconnect delay.
    public init(
        connectionURL: @escaping @Sendable () async throws -> URL,
        transportFactory: @escaping WebSocketTransportFactory = URLSessionWebSocketTransport.factory,
        timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.init(
            connectionRequest: { URLRequest(url: try await connectionURL()) },
            requestTransportFactory: { request in
                guard let url = request.url else { throw URLError(.badURL) }
                return try await transportFactory(url)
            },
            timing: timing, now: now, sleep: sleep, jitter: jitter
        )
    }

    /// Like `init(connectionURL:…)`, for gateways that need request headers on the WebSocket upgrade (a sign-in proxy's
    /// `Cookie`): `connectionRequest` returns the complete upgrade request for every attempt.
    public init(
        connectionRequest: @escaping @Sendable () async throws -> URLRequest,
        requestTransportFactory: @escaping WebSocketRequestTransportFactory = URLSessionWebSocketTransport.requestFactory,
        timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.connectionRequest = connectionRequest
        self.transportFactory = requestTransportFactory
        self.timing = timing
        self.now = now
        self.sleep = sleep
        self.jitter = jitter
    }

    // MARK: - Lifecycle

    public func start() async {
        guard !started else { return }
        started = true
        attempt = 0
        backoffWoken = false
        retryImmediately = false
        publish(.connecting)
        runTask = Task { [weak self] in
            // The client is only referenced while a pass runs, never while the loop waits out a backoff.
            while let backoff = await Self.connectOnce(of: self) {
                await withTaskCancellationHandler { await backoff.value } onCancel: { backoff.cancel() }
                if Task.isCancelled { return }
            }
        }
    }

    private static func connectOnce(of client: GatewayClient?) async -> Task<Void, Never>? {
        await client?.connectOnce()
    }

    public func stop() async {
        started = false
        let task = runTask
        runTask = nil
        task?.cancel()
        handshakeSocket?.close()
        transport?.close()
        failEverything(GatewayError.notConnected)
        await task?.value
        publish(.disconnected)
    }

    nonisolated public func connectionStates() -> AsyncStream<GatewayConnectionState> { stateHub.stream() }
    nonisolated public func events() -> AsyncStream<GatewayEvent> { eventHub.stream() }
    nonisolated public func serverRequests() -> AsyncStream<ServerRequest> { requestHub.stream() }

    private func publish(_ newState: GatewayConnectionState) {
        guard newState != state else { return }
        state = newState
        stateHub.yield(newState, remember: true)
    }

    // MARK: - Connection loop

    /// One pass of the connection loop: serves one connection lifetime, then returns the backoff timer to wait on, or
    /// `nil` when the loop is over. The caller waits outside the actor so a sleeping loop does not keep the client alive.
    private func connectOnce() async -> Task<Void, Never>? {
        if backoffWoken {
            backoffWoken = false
            publish(.connecting)
        }
        backoffTimer = nil
        let result = await connectAndServe()
        if Task.isCancelled { return nil }
        if let reason = result.rejection {
            started = false
            runTask = nil
            failEverything(GatewayError.notConnected)
            publish(.failed(reason: reason))
            return nil
        }
        attempt = result.reachedReady ? 1 : attempt + 1
        if retryImmediately {
            retryImmediately = false
            publish(.connecting)
            return Task {}
        }
        let delay = backoff(attempt: attempt)
        publish(.reconnecting(attempt: attempt, retryIn: delay))
        let sleep = sleep
        let timer = Task {
            do { try await sleep(.seconds(delay)) } catch {}
        }
        backoffTimer = timer
        return timer
    }

    /// 1·2ⁿ seconds plus jitter, capped at `Timing.maxBackoff`.
    func backoff(attempt: Int) -> TimeInterval {
        let exponent = Double(min(max(attempt - 1, 0), 16))
        return min(timing.maxBackoff, pow(2, exponent) + jitter())
    }

    /// One connection lifetime.
    private func connectAndServe() async -> AttemptResult {
        var result = AttemptResult()
        let socket: any WebSocketTransport
        do {
            let request = try await connectionRequest()
            try Task.checkCancellation()
            socket = try await transportFactory(request)
        } catch {
            result.rejection = Self.rejectionReason(for: error)
            return result
        }
        handshakeSocket = socket
        if Task.isCancelled { socket.close() }

        do {
            let leftover = try await awaitReady(on: socket)
            handshakeSocket = nil
            // `stop()` may have raced the handshake: never publish a connection after it.
            try Task.checkCancellation()
            let (stream, continuation) = AsyncStream<String>.makeStream()
            transport = socket
            outbound = continuation
            let writer = Task { await Self.pump(stream, to: socket) }
            defer {
                continuation.finish()
                writer.cancel()
            }
            // Order matters: capabilities must be the first frame on the wire.
            let capabilitiesID = allocateID()
            continuation.yield(GatewayFrame.encodeRequest(
                id: capabilitiesID, method: "client.capabilities", params: .object(["server_requests": .bool(true)])
            ))
            result.reachedReady = true
            lastLiveness = now()
            awaitingPong = false
            mutationState.serverChanged()
            publish(.connected)
            startHeartbeat()
            eventHub.yield(GatewayEvent(sessionID: nil, seq: nil, kind: .gatewayReady))
            resumeWaiters()
            for frame in leftover { dispatch(frame) }
            while true {
                let message = try await socket.receive()
                for frame in GatewayFrame.frames(in: message) { dispatch(frame) }
            }
        } catch {
            handshakeSocket = nil
            result.rejection = Self.rejectionReason(for: error)
            teardown(socket, error: error)
            return result
        }
    }

    private func teardown(_ socket: any WebSocketTransport, error: any Error) {
        socket.close()
        transport = nil
        outbound = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        probeTask?.cancel()
        probeTask = nil
        let closeCode: Int? = if case let GatewayError.closed(code) = error { code } else { nil }
        failPending(GatewayError.closed(code: closeCode))
    }

    // MARK: - Reconnect on demand

    /// For a moment the network is likely to have changed (app back in the foreground, path update). Connected: pings
    /// now and drops the socket when nothing answers within `Timing.probeDeadline`, which reconnects at once. Backing off:
    /// skips the rest of the delay. Not started, or mid-handshake: nothing to do.
    public func reconnectNow() async {
        guard started else { return }
        if let backoffTimer {
            backoffWoken = true
            backoffTimer.cancel()
            return
        }
        guard let outbound, transport != nil else { return }
        heartbeatSequence += 1
        awaitingPong = true
        outbound.yield(GatewayFrame.encodeHeartbeat(id: "heartbeat-\(heartbeatSequence)"))
        let sequence = heartbeatSequence
        let sleep = sleep
        let deadline = timing.probeDeadline
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            do { try await sleep(deadline) } catch { return }
            await self?.probeExpired(sequence: sequence)
        }
    }

    /// Only the newest ping may drop the socket: an older probe's timer can fire after a newer ping went out. Sequence
    /// numbers are never reused, so a probe of a previous connection never matches either.
    private func probeExpired(sequence: Int) {
        // A ping waits behind a large frame that is still going out: no answer then says nothing about the socket.
        guard sequence == heartbeatSequence, awaitingPong, let transport, !pending.values.contains(where: \.isLarge) else { return }
        retryImmediately = true
        transport.close()
    }

    /// Reads until `gateway.ready`; returns frames that arrived after it in the same message.
    private func awaitReady(on socket: any WebSocketTransport) async throws -> [GatewayFrame] {
        let timeout = timing.readyTimeout
        let sleep = sleep
        return try await withThrowingTaskGroup(of: [GatewayFrame]?.self) { group in
            group.addTask {
                while true {
                    let message = try await socket.receive()
                    let frames = GatewayFrame.frames(in: message)
                    if let index = frames.firstIndex(where: {
                        if case .event(let event) = $0, event.kind == .gatewayReady { return true }
                        return false
                    }) {
                        return Array(frames[(index + 1)...])
                    }
                }
            }
            group.addTask {
                try await sleep(timeout)
                return nil
            }
            do {
                guard let first = try await group.next() else { throw GatewayError.closed(code: nil) }
                guard let frames = first else { throw GatewayError.timeout(method: "gateway.ready") }
                group.cancelAll()
                return frames
            } catch {
                // The receive child is not cancellation-aware; closing the socket unblocks it.
                socket.close()
                group.cancelAll()
                throw error
            }
        }
    }

    private static func pump(_ stream: AsyncStream<String>, to socket: any WebSocketTransport) async {
        for await text in stream {
            do { try await socket.send(text) } catch {
                socket.close()
                return
            }
        }
    }

    // MARK: - Heartbeat

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        guard let interval = timing.heartbeatInterval else { return }
        let sleep = sleep
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self else { return }
                await self.heartbeatTick()
            }
        }
    }

    private func heartbeatTick() {
        guard let outbound, let transport else { return }
        if awaitingPong, now().timeIntervalSince(lastLiveness) >= timing.heartbeatDeadline,
           !pending.values.contains(where: \.isLarge) {
            transport.close()
            return
        }
        heartbeatSequence += 1
        awaitingPong = true
        outbound.yield(GatewayFrame.encodeHeartbeat(id: "heartbeat-\(heartbeatSequence)"))
    }

    // MARK: - Inbound dispatch

    private func dispatch(_ frame: GatewayFrame) {
        switch frame {
        case let .response(id, result, error):
            lastLiveness = now()
            awaitingPong = false
            guard case let .int(number)? = id, let entry = pending.removeValue(forKey: number) else { return }
            entry.timeout.cancel()
            if let error {
                if entry.keepsErrorData {
                    entry.continuation.resume(throwing: RPCRefusal(code: error.code, message: error.message, data: error.data))
                } else {
                    entry.continuation.resume(throwing: GatewayError.rpc(code: error.code, message: error.message))
                }
            } else {
                entry.continuation.resume(returning: result ?? .null)
            }
        case let .event(event):
            if case .gatewayReady = event.kind { return }
            if let session = event.sessionID, let generation = event.executionGeneration {
                mutationState.adopt(sessionID: session, revision: nil, generation: generation)
            }
            // A prompt that was answered, anywhere, is no longer ours to answer.
            if case let .requestCancelled(requestID) = event.kind { mutationState.prompts[requestID] = nil }
            eventHub.yield(event)
        case let .serverRequest(id, method, params):
            if let request = ServerRequestDecoder.decode(id: id, method: method, params: params) {
                requestHub.yield(request)
            } else {
                outbound?.yield(GatewayFrame.encodeError(id: id, code: -32601, message: "unsupported"))
            }
        case let .connection(operation):
            requestHub.yield(.connection(operation))
        case let .prompt(prompt):
            remember(prompt)
        }
    }

    // MARK: - Requests

    private func allocateID() -> Int {
        defer { nextRequestID += 1 }
        return nextRequestID
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration? = nil, keepingErrorData: Bool = false) async throws -> JSONValue {
        try await awaitConnection()
        guard let outbound else { throw GatewayError.notConnected }
        let id = allocateID()
        let frame = GatewayFrame.encodeRequest(id: id, method: method, params: mutationState.scoped(params))
        let sleep = sleep
        let size = frame.utf8.count
        let duration = (timeout ?? timing.requestTimeout) + .seconds(size / timing.uploadBytesPerSecond)
        let isLarge = size >= timing.largeFrameBytes
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let timeout = Task { [weak self] in
                    do { try await sleep(duration) } catch { return }
                    await self?.expire(id: id)
                }
                pending[id] = Pending(
                    method: method, continuation: continuation, timeout: timeout, keepsErrorData: keepingErrorData, isLarge: isLarge
                )
                outbound.yield(frame)
            }
        } onCancel: {
            Task { await self.cancelPending(id: id) }
        }
    }

    private func expire(id: Int) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.continuation.resume(throwing: GatewayError.timeout(method: entry.method))
    }

    private func cancelPending(id: Int) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.timeout.cancel()
        entry.continuation.resume(throwing: CancellationError())
    }

    private func failPending(_ error: any Error) {
        let entries = pending
        pending = [:]
        for entry in entries.values {
            entry.timeout.cancel()
            entry.continuation.resume(throwing: error)
        }
    }

    private func failEverything(_ error: any Error) {
        failPending(error)
        let entries = waiters
        waiters = [:]
        for entry in entries.values {
            entry.timeout.cancel()
            entry.continuation.resume(throwing: error)
        }
    }

    private func awaitConnection() async throws {
        if transport != nil { return }
        guard started else { throw GatewayError.notConnected }
        let id = UUID()
        let sleep = sleep
        let duration = timing.connectWait
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let timeout = Task { [weak self] in
                    do { try await sleep(duration) } catch { return }
                    await self?.expireWaiter(id: id)
                }
                waiters[id] = Waiter(continuation: continuation, timeout: timeout)
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
        guard transport != nil else { throw GatewayError.notConnected }
    }

    private func expireWaiter(id: UUID) {
        guard let entry = waiters.removeValue(forKey: id) else { return }
        entry.continuation.resume(throwing: GatewayError.notConnected)
    }

    private func cancelWaiter(id: UUID) {
        guard let entry = waiters.removeValue(forKey: id) else { return }
        entry.timeout.cancel()
        entry.continuation.resume(throwing: CancellationError())
    }

    private func resumeWaiters() {
        let entries = waiters
        waiters = [:]
        for entry in entries.values {
            entry.timeout.cancel()
            entry.continuation.resume()
        }
    }

    // MARK: - Replies

    func reply(id: String, result: JSONValue) throws {
        guard let outbound else { throw GatewayError.notConnected }
        outbound.yield(GatewayFrame.encodeResult(id: id, result: result))
    }

    /// The error code a client answers when none of its windows shows the request's session (`NOT_SHOWN_CODE`).
    static let notShownCode = 4404

    func replyError(id: String, code: Int, message: String) throws {
        guard let outbound else { throw GatewayError.notConnected }
        outbound.yield(GatewayFrame.encodeError(id: id, code: code, message: message))
    }

    // Public service methods live in `GatewayClient+Services.swift`.
}

extension GatewayClient {
    /// An approval or a question of the session authority: the card is shown like a sidecar request, and its answer goes out
    /// as `approval.respond` / `clarify.respond` (see `CanonicalPrompt`). The prompt's turn is the session's current one.
    func remember(_ prompt: CanonicalPrompt) {
        mutationState.prompts[prompt.id] = prompt
        mutationState.adopt(sessionID: prompt.sessionID, revision: nil, generation: prompt.generation)
        if let request = prompt.request { requestHub.yield(request) }
    }

    /// `nil` for transient failures; a reason for authentication rejections.
    private static func rejectionReason(for error: any Error) -> String? {
        switch error {
        case AuthError.sessionExpired:
            return "Your session expired."
        case let DashboardError.http(status, _) where status == 401 || status == 403:
            return "The server rejected the credentials (HTTP \(status))."
        case let GatewayError.closed(code) where code == 4401 || code == 4403:
            return code == 4401 ? "The server rejected the connection ticket." : "The server refused the connection."
        default:
            return nil
        }
    }
}
