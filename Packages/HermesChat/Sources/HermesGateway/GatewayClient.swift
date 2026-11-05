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
        public var maxBackoff: TimeInterval = 30

        public init() {}
    }

    // MARK: Dependencies

    private let connectionURL: @Sendable () async throws -> URL
    private let transportFactory: WebSocketTransportFactory
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private let timing: Timing

    // MARK: Subscribers

    private nonisolated let eventHub = Broadcaster<GatewayEvent>()
    private nonisolated let requestHub = Broadcaster<ServerRequest>()
    private nonisolated let stateHub = Broadcaster<GatewayConnectionState>(initial: .disconnected)

    // MARK: Connection state

    private struct Pending {
        var method: String
        var continuation: CheckedContinuation<JSONValue, any Error>
        var timeout: Task<Void, Never>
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
    private var pending: [Int: Pending] = [:]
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
        self.connectionURL = connectionURL
        self.transportFactory = transportFactory
        self.timing = timing
        self.now = now
        self.sleep = sleep
        self.jitter = jitter
    }

    // MARK: - Lifecycle

    public func start() async {
        guard !started else { return }
        started = true
        runTask = Task { [weak self] in await self?.runLoop() }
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

    public nonisolated func connectionStates() -> AsyncStream<GatewayConnectionState> { stateHub.stream() }
    public nonisolated func events() -> AsyncStream<GatewayEvent> { eventHub.stream() }
    public nonisolated func serverRequests() -> AsyncStream<ServerRequest> { requestHub.stream() }

    private func publish(_ newState: GatewayConnectionState) {
        guard newState != state else { return }
        state = newState
        stateHub.yield(newState, remember: true)
    }

    // MARK: - Connection loop

    private func runLoop() async {
        var attempt = 0
        publish(.connecting)
        while !Task.isCancelled {
            let result = await connectAndServe()
            if Task.isCancelled { break }
            if let reason = result.rejection {
                started = false
                runTask = nil
                failEverything(GatewayError.notConnected)
                publish(.failed(reason: reason))
                return
            }
            attempt = result.reachedReady ? 1 : attempt + 1
            let delay = backoff(attempt: attempt)
            publish(.reconnecting(attempt: attempt, retryIn: delay))
            do { try await sleep(.seconds(delay)) } catch { break }
        }
    }

    /// 1·2ⁿ seconds plus jitter, capped.
    func backoff(attempt: Int) -> TimeInterval {
        let exponent = Double(min(max(attempt - 1, 0), 16))
        return min(timing.maxBackoff, pow(2, exponent) + jitter())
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

    /// One connection lifetime.
    private func connectAndServe() async -> AttemptResult {
        var result = AttemptResult()
        let socket: any WebSocketTransport
        do {
            let url = try await connectionURL()
            try Task.checkCancellation()
            socket = try await transportFactory(url)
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
        let closeCode: Int? = if case let GatewayError.closed(code) = error { code } else { nil }
        failPending(GatewayError.closed(code: closeCode))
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
        if awaitingPong, now().timeIntervalSince(lastLiveness) >= timing.heartbeatDeadline {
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
                entry.continuation.resume(throwing: GatewayError.rpc(code: error.code, message: error.message))
            } else {
                entry.continuation.resume(returning: result ?? .null)
            }
        case let .event(event):
            if case .gatewayReady = event.kind { return }
            eventHub.yield(event)
        case let .serverRequest(id, method, params):
            if let request = ServerRequestDecoder.decode(id: id, method: method, params: params) {
                requestHub.yield(request)
            } else {
                outbound?.yield(GatewayFrame.encodeError(id: id, code: -32601, message: "unsupported"))
            }
        }
    }

    // MARK: - Requests

    private func allocateID() -> Int {
        defer { nextRequestID += 1 }
        return nextRequestID
    }

    private func call(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        try await awaitConnection()
        guard let outbound else { throw GatewayError.notConnected }
        let id = allocateID()
        let frame = GatewayFrame.encodeRequest(id: id, method: method, params: params)
        let sleep = sleep
        let duration = timing.requestTimeout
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
                pending[id] = Pending(method: method, continuation: continuation, timeout: timeout)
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

    // MARK: - GatewayServicing: sessions

    public func createSession(profile: String?, title: String?, hidden: Bool) async throws -> LiveSession {
        var params: [String: JSONValue] = ["source": .string("gui")]
        if let profile { params["profile"] = .string(profile) }
        if let title { params["title"] = .string(title) }
        if hidden {
            params["hidden"] = .bool(true)
            params["follow_profile_config"] = .bool(true)
        }
        let result = try await call("session.create", .object(params))
        guard let runtimeID = result["session_id"]?.stringValue else {
            throw GatewayError.decoding("session.create: missing session_id")
        }
        return LiveSession(
            runtimeID: runtimeID,
            storedID: result["stored_session_id"]?.stringValue ?? runtimeID,
            running: result["running"]?.boolValue ?? false,
            model: result["info"]?["model"]?.stringValue,
            openRequests: Self.openRequests(in: result)
        )
    }

    public func resumeSession(storedID: String, profile: String?) async throws -> LiveSession {
        var params: [String: JSONValue] = ["session_id": .string(storedID)]
        if let profile { params["profile"] = .string(profile) }
        let result = try await call("session.resume", .object(params))
        guard let runtimeID = result["session_id"]?.stringValue else {
            throw GatewayError.decoding("session.resume: missing session_id")
        }
        return LiveSession(
            runtimeID: runtimeID,
            storedID: result["stored_session_id"]?.stringValue ?? storedID,
            running: result["running"]?.boolValue ?? false,
            model: result["info"]?["model"]?.stringValue,
            openRequests: Self.openRequests(in: result)
        )
    }

    /// `open_requests`: `[{id: "srq-…", method, params}]` — requests the server still waits on.
    static func openRequests(in result: JSONValue) -> [ServerRequest] {
        (result["open_requests"]?.arrayValue ?? []).compactMap { entry in
            guard let id = entry["id"]?.stringValue, let method = entry["method"]?.stringValue else { return nil }
            return ServerRequestDecoder.decode(id: id, method: method, params: entry["params"] ?? .object([:]))
        }
    }

    public func submit(runtimeID: String, text: String) async throws -> SubmitReceipt {
        let result = try await call("prompt.submit", .object(["session_id": .string(runtimeID), "text": .string(text)]))
        let status = result["status"]?.stringValue.flatMap(SubmitReceipt.Status.init(rawValue:)) ?? .streaming
        return SubmitReceipt(status: status, userRowID: result["user_row_id"]?.intValue)
    }

    public func interrupt(runtimeID: String) async throws {
        _ = try await call("session.interrupt", .object(["session_id": .string(runtimeID)]))
    }

    public func attachImage(runtimeID: String, data: Data, filename: String) async throws -> AttachedImage {
        let result = try await call("image.attach_bytes", .object([
            "session_id": .string(runtimeID),
            "content_base64": .string(data.base64EncodedString()),
            "filename": .string(filename),
        ]))
        guard let path = result["path"]?.stringValue else { throw GatewayError.decoding("image.attach_bytes: missing path") }
        return AttachedImage(path: path, name: result["name"]?.stringValue ?? filename)
    }

    public func detachImage(runtimeID: String, path: String) async throws {
        _ = try await call("image.detach", .object(["session_id": .string(runtimeID), "path": .string(path)]))
    }

    public func attachFile(runtimeID: String, data: Data, mimeType: String, filename: String) async throws -> AttachedFile {
        let result = try await call("file.attach", .object([
            "session_id": .string(runtimeID),
            "data_url": .string("data:\(mimeType);base64,\(data.base64EncodedString())"),
            "name": .string(filename),
        ]))
        guard let path = result["path"]?.stringValue else { throw GatewayError.decoding("file.attach: missing path") }
        let refPath = result["ref_path"]?.stringValue ?? path
        return AttachedFile(
            path: path,
            name: result["name"]?.stringValue ?? filename,
            refText: result["ref_text"]?.stringValue ?? "@file:\(refPath)"
        )
    }

    // MARK: - GatewayServicing: answers

    public func answer(_ request: ApprovalRequest, choice: ApprovalChoice) async throws {
        try reply(id: request.id, result: .object(["choice": .string(choice.rawValue)]))
    }

    public func answer(_ request: ClarifyRequest, answers: [String: String]?) async throws {
        guard let answers else {
            try reply(id: request.id, result: .object([:]))
            return
        }
        try reply(id: request.id, result: .object(["answers": .object(answers.mapValues { .string($0) })]))
    }

    private func reply(id: String, result: JSONValue) throws {
        guard let outbound else { throw GatewayError.notConnected }
        outbound.yield(GatewayFrame.encodeResult(id: id, result: result))
    }

    // MARK: - GatewayServicing: bots

    public func listBots() async throws -> [BotProfile] {
        let result = try await call("profiles.list", .object([:]))
        guard let rows = result["profiles"]?.arrayValue else { throw GatewayError.decoding("profiles.list: missing profiles") }
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        return rows.compactMap { row in
            guard let data = try? encoder.encode(row) else { return nil }
            return try? decoder.decode(BotProfile.self, from: data)
        }
    }

    public func botAvatar(profile: String) async throws -> Data? {
        let result = try await call("profiles.get_asset", .object(["name": .string(profile), "asset": .string("avatar")]))
        guard result["found"]?.boolValue == true, let dataURL = result["data"]?.stringValue,
              let comma = dataURL.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
    }
}
