import Foundation
import HermesCore

/// Gemini Live: the phone streams 16 kHz PCM to Google's Live WebSocket and plays its 24 kHz voice; the server mints a
/// single-use token with the persona and the hand-off tools (`ask_hermes`, `steer_hermes`, `cancel_hermes`) locked in.
/// Owns quiet-moment delivery of Hermes' results, `goAway` rotation with session resumption, reconnects and the quota
/// fallback. Port of Hermes Desktop's `gemini-live.ts`.
@MainActor
public final class GeminiLiveTransport: LiveVoiceTransport {
    public let engineName = "Gemini Live"
    public var onEvent: (@MainActor (LiveTransportEvent) -> Void)?

    static let setupTimeout: Duration = .seconds(15)
    static let reconnectAttempts = 4
    static let goAwayFallback: Duration = .seconds(4)
    static let userSpeakingIdle: Duration = .milliseconds(2500)
    static let noticeUserWaitMax: Duration = .seconds(8)
    /// A spoken notice is answered by a model turn a beat later; a second one sent before it starts interrupts it.
    static let noticeReplyStartMax: Duration = .seconds(3)
    static let fallbackModel = "gemini-2.5-flash-native-audio-latest"
    static let staleResultNote = "Stop reading that result: it was produced before the user's latest change and does not "
        + "include it. Never say it was updated. The updated result follows when Hermes finishes."

    private struct Notice {
        var text: String
        var ignoreUserBusy: Bool
        /// Background context: appended, never spoken on arrival.
        var silent: Bool
        /// What Gemini says for it reads out Hermes' answer.
        var relayed: Bool
        /// The question of a pending approval: dropped when the approval is settled before it was said.
        var approval = false
    }

    private let service: any VoiceServicing
    private let profile: String?
    private let audio: any VoiceAudio
    private let sockets: any VoiceSocketConnecting
    private let tuning: VoiceTuning
    private let sleep: VoiceSleep
    private let now: VoiceClock

    // Connection
    private var socket: (any VoiceSocket)?
    private var socketGeneration = 0
    private var outbox: AsyncStream<String>.Continuation?
    private var writerTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var isLive = false
    private var finished = false
    private var released = false
    private var reconnecting = false
    private var startedAt = ContinuousClock.now
    private var seedHistory: [VoiceLiveHistoryMessage] = []
    private var model = ""
    private var voice = ""
    private var resumeHandle: String?
    private var noSearch = false
    private var quotaStep = 0
    private var receivedModelAudio = false
    private var greeted = false

    // Audio
    private var micTask: Task<Void, Never>?
    private var audioEventsTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?
    private var muted = false
    private var modelSpeaking = false
    private var lastModelAudioAt: ContinuousClock.Instant?
    private var lastUserVoiceAt: ContinuousClock.Instant?
    private var noiseFloor: Float = 0.01

    // The microphone is measured here, the playback by the audio engine's output tap (`attach`).
    private var levels: VoiceLevels?
    private var inputLevel = LiveInputLevel()

    // Turns
    private var turnOpen = false
    private var userSpeaking = false
    private var userSpeakingTask: Task<Void, Never>?
    private var goAwayPending = false
    private var goAwayTask: Task<Void, Never>?

    // Quiet-moment notices
    private var pendingNotices: [Notice] = []
    private var noticesSince = ContinuousClock.now
    private var noticeTask: Task<Void, Never>?
    private var relaying = false
    private var relayPlaying = false
    private var relayedAt: ContinuousClock.Instant?
    private var noticeReplyPending = false

    // Transcript and tools
    private var transcript: [LiveTranscriptFragment] = []
    private var captions = GeminiCaptionFilter()
    private var cancelledCalls: Set<String> = []
    private var activeDelegationID: String?
    private var delegationCounter = 0

    public init(
        service: any VoiceServicing,
        profile: String?,
        audio: any VoiceAudio,
        sockets: any VoiceSocketConnecting,
        tuning: VoiceTuning = .standard,
        sleep: @escaping VoiceSleep = ContinuousClock.voiceSleep,
        now: @escaping VoiceClock = ContinuousClock.voiceNow
    ) {
        self.service = service
        self.profile = profile
        self.audio = audio
        self.sockets = sockets
        self.tuning = tuning
        self.sleep = sleep
        self.now = now
    }

    // MARK: LiveVoiceTransport

    public func connect(history: [VoiceLiveHistoryMessage]) async throws {
        seedHistory = history
        startedAt = now()
        do {
            try await audio.start(duplex: .full)
            guard !finished else { throw CancellationError() }
            startAudioStreams()
            try await connectWithQuotaFallback()
            guard !finished else { throw CancellationError() }
            isLive = true
            if !pendingNotices.isEmpty { scheduleNotices(after: .zero) }
        } catch {
            teardown()
            throw error
        }
    }

    /// Quiet progress, so Gemini can answer "how's it going?". A `clientContent` turn with `turnComplete: false` is added
    /// to the context without asking for a response (a text turn would make Gemini say "<no speech>" or guess a result).
    public func think(delegationID: String?, _ content: String) {
        let text = appendText(content)
        if !text.isEmpty { queueNotice("[Task status] \(text)", silent: true) }
    }

    /// Hermes' answer, said word for word at the next quiet moment.
    public func speak(delegationID: String?, _ content: String) {
        for chunk in LiveVoiceProtocol.chunkForCommentary(content, limit: tuning.liveCommentaryLimit) {
            queueNotice("[Task result] \(chunk)", relayed: true)
        }
    }

    public func attach(levels: VoiceLevels) {
        self.levels = levels
        audio.setLevels(levels)
    }

    public func instruct(_ content: String) {
        let text = appendText(content)
        if !text.isEmpty { queueNotice("[System] \(text)", ignoreUserBusy: true) }
    }

    /// Gemini's persona says a "[Task result]" word for word and treats a "[System]" note as background it may leave
    /// unsaid, so the question goes in as something to say, in the voice's own first person.
    public func askApproval(_ summary: String) {
        let question = "I need your OK to \(summary). Say approve or deny."
        for chunk in LiveVoiceProtocol.chunkForCommentary(question, limit: tuning.liveCommentaryLimit) {
            queueNotice("[Task result] \(chunk)", approval: true)
        }
    }

    /// A question still waiting for a quiet moment is dropped. The outcome of the user's answer is quiet context: the
    /// words already got Gemini's own reply, a spoken note on top would talk over it.
    public func approvalClosed(approved: Bool?) {
        pendingNotices.removeAll { $0.approval }
        guard let approved else { return }
        think(
            delegationID: nil,
            approved ? "The user approved the request. Hermes is continuing." : "The user denied the request, so Hermes will not do it."
        )
    }

    public func setMuted(_ muted: Bool) {
        self.muted = muted
        if muted { levels?.input = 0 }
        audio.setInputMuted(muted)
        if muted { send(GeminiLiveProtocol.audioStreamEnd) }
    }

    /// Its result still waiting for a quiet moment is dropped; one being read is cut, with a note that it predates the
    /// change (read after it, Gemini claimed the old numbers reflected the change).
    public func dropQueuedSpeech() {
        pendingNotices.removeAll { $0.relayed }
        let reading = relaying && (turnOpen || noticeReplyPending)
        guard reading || relayPlaying else { return }
        relaying = false
        noticeReplyPending = false
        flushPlayback()
        send(GeminiLiveProtocol.context("[Task status] \(Self.staleResultNote)"))
    }

    /// Gemini has no close handshake: the caller closes at once.
    public func requestClose(send: Bool) -> Bool {
        audio.setInputMuted(true)
        return false
    }

    public func close() {
        onEvent = nil
        teardown()
    }
}

// MARK: - Connecting

extension GeminiLiveTransport {
    private func connectWithQuotaFallback() async throws {
        while true {
            do {
                let fallback = quotaStep >= 2 && model != Self.fallbackModel ? Self.fallbackModel : nil
                try await connectSession(history: seedHistory, resumeHandle: nil, model: fallback)
                return
            } catch {
                guard GeminiLiveError.isQuota(error), advanceQuotaFallback() else { throw error }
            }
        }
    }

    /// Before the first audio, a quota refusal retries without Search grounding, then on the fallback model.
    private func advanceQuotaFallback() -> Bool {
        guard !receivedModelAudio, !finished else { return false }
        switch quotaStep {
        case 0:
            quotaStep = 1
            noSearch = true
            return true
        case 1 where model != Self.fallbackModel:
            quotaStep = 2
            noSearch = true
            return true
        default:
            return false
        }
    }

    private func connectSession(history: [VoiceLiveHistoryMessage], resumeHandle: String?, model override: String?) async throws {
        let request = GeminiLiveSessionRequest(
            history: resumeHandle == nil ? history : [],
            resumeHandle: resumeHandle,
            model: override ?? (model.isEmpty ? nil : model),
            voice: voice.isEmpty ? nil : voice,
            noSearch: noSearch
        )
        let grant = try await service.createGeminiLiveSession(request, profile: profile)
        guard !finished else { throw CancellationError() }
        model = grant.model
        voice = grant.voice
        captions.reset()
        try await openSocket(grant)
        guard !finished else { throw CancellationError() }
        if !grant.greeting.isEmpty, !greeted {
            greeted = true
            queueNotice(
                "[System] The call just connected. Greet the user now with one short line in your own words, like "
                    + "\"\(grant.greeting)\", then listen.",
                ignoreUserBusy: true
            )
        }
    }

    private func openSocket(_ grant: GeminiLiveGrant) async throws {
        guard var components = URLComponents(url: grant.webSocketURL, resolvingAgainstBaseURL: false) else {
            throw GeminiLiveError.setupClosed
        }
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "access_token", value: grant.token)]
        guard let url = components.url else { throw GeminiLiveError.setupClosed }
        let socket = sockets.connect(URLRequest(url: url))
        do {
            try await socket.send(text: GeminiLiveProtocol.setup(model: grant.model))
            try await Self.awaitSetup(socket, timeout: Self.setupTimeout, sleep: sleep)
        } catch {
            socket.close()
            if error is GeminiLiveError { throw error }
            throw GeminiLiveError.closed(GeminiLiveError.verdict(for: error))
        }
        guard !finished else {
            socket.close()
            throw CancellationError()
        }
        adopt(socket)
    }

    /// Reads frames until `setupComplete`, or fails on close or after `timeout` (closing the socket to end the read).
    nonisolated private static func awaitSetup(_ socket: any VoiceSocket, timeout: Duration, sleep: @escaping VoiceSleep) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                while true {
                    let message = try await socket.receive()
                    if let frame = GeminiLiveProtocol.decode(message.payload), frame.setupComplete { return }
                }
            }
            group.addTask {
                try await sleep(timeout)
                socket.close()
                throw GeminiLiveError.setupTimedOut
            }
            defer { group.cancelAll() }
            do {
                try await group.next()
            } catch VoiceSocketError.closed {
                throw GeminiLiveError.setupClosed
            }
        }
    }

    /// Makes `socket` the live one: a fresh ordered writer and reader; the previous socket is closed.
    private func adopt(_ socket: any VoiceSocket) {
        socketGeneration += 1
        let generation = socketGeneration
        let previous = self.socket
        self.socket = socket
        previous?.close()
        outbox?.finish()
        writerTask?.cancel()
        receiveTask?.cancel()
        let (stream, continuation) = AsyncStream<String>.makeStream()
        outbox = continuation
        writerTask = Task {
            for await text in stream {
                do { try await socket.send(text: text) } catch { return }
            }
        }
        receiveTask = Task { [weak self] in
            while true {
                let message: VoiceSocketMessage
                do {
                    message = try await socket.receive()
                } catch {
                    self?.socketEnded(generation: generation, error: error)
                    return
                }
                guard let self, generation == socketGeneration, !finished else { return }
                if let frame = GeminiLiveProtocol.decode(message.payload) { handle(frame) }
            }
        }
    }

    @discardableResult
    private func send(_ text: String) -> Bool {
        guard let outbox, socket != nil else { return false }
        outbox.yield(text)
        return true
    }

    private func socketEnded(generation: Int, error: any Error) {
        guard generation == socketGeneration, !finished, !reconnecting else { return }
        socket = nil
        outbox?.finish()
        outbox = nil
        let verdict = GeminiLiveError.verdict(for: error)
        if verdict.quota, advanceQuotaFallback() {
            Task { await reconnect(quota: true) }
        } else if verdict.final {
            end(with: .closed(reason: verdict.message, usageSeconds: nil))
        } else {
            Task { await reconnect(quota: false) }
        }
    }

    /// A dropped socket or `goAway`: resume the session with its handle, else start fresh with the spoken transcript.
    private func reconnect(quota: Bool) async {
        guard !reconnecting, !finished else { return }
        reconnecting = true
        defer { reconnecting = false }
        isLive = false
        clearGoAway()
        turnOpen = false
        setUserSpeaking(false)
        flushPlayback()
        if quota {
            do {
                try await connectWithQuotaFallback()
                resumeLive()
            } catch {
                guard !finished else { return }
                end(with: .closed(reason: GeminiLiveError.verdict(for: error).message, usageSeconds: nil))
            }
            return
        }
        for attempt in 1...Self.reconnectAttempts {
            guard !finished else { return }
            let handle = resumeHandle
            do {
                try await connectSession(history: carryOverHistory(), resumeHandle: handle, model: nil)
                resumeLive()
                return
            } catch {
                // A refused handle: fall back to a fresh session seeded with the transcript.
                if handle != nil { resumeHandle = nil }
                if attempt < Self.reconnectAttempts {
                    do { try await sleep(.milliseconds(600 * attempt)) } catch { return }
                }
            }
        }
        if !finished { end(with: .disconnected) }
    }

    private func resumeLive() {
        guard !finished else { return }
        isLive = true
        turnOpen = false
        if !pendingNotices.isEmpty { scheduleNotices(after: .milliseconds(200)) }
    }

    /// The spoken exchange as chat turns, for a session that could not be resumed.
    private func carryOverHistory() -> [VoiceLiveHistoryMessage] {
        var turns: [VoiceLiveHistoryMessage] = []
        for fragment in transcript.suffix(tuning.liveContextFragments) {
            let role: VoiceLiveHistoryMessage.Role = fragment.speaker == .user ? .user : .assistant
            if let last = turns.last, last.role == role {
                turns[turns.count - 1].text += fragment.text
            } else {
                turns.append(VoiceLiveHistoryMessage(role: role, text: fragment.text))
            }
        }
        let cleaned = turns.compactMap { turn -> VoiceLiveHistoryMessage? in
            let text = String(LiveVoiceProtocol.collapse(turn.text).prefix(tuning.liveHistoryMessageChars))
            return text.isEmpty ? nil : VoiceLiveHistoryMessage(role: turn.role, text: text)
        }
        return cleaned.isEmpty ? seedHistory : Array(cleaned.suffix(tuning.liveHistoryMaxMessages))
    }
}

// MARK: - Audio, frames and tools

extension GeminiLiveTransport {
    private func startAudioStreams() {
        let frames = audio.microphone()
        micTask = Task { [weak self] in
            for await frame in frames { self?.microphoneFrame(frame) }
        }
        let events = audio.events()
        audioEventsTask = Task { [weak self] in
            for await event in events { await self?.audioEvent(event) }
        }
    }

    private func microphoneFrame(_ frame: VoiceMicFrame) {
        let level = Self.rms(frame.pcm)
        if !muted, let reported = inputLevel.add(frame, tuning: tuning, at: now()) { levels?.input = reported }
        noiseFloor = level < noiseFloor ? noiseFloor * 0.9 + level * 0.1 : noiseFloor * 0.998 + level * 0.002
        if level > max(0.02, noiseFloor * 3) { lastUserVoiceAt = now() }
        guard !muted, isLive else { return }
        send(GeminiLiveProtocol.audio(frame.pcm, sampleRate: frame.sampleRate))
    }

    private func audioEvent(_ event: VoiceAudioEvent) async {
        guard !finished else { return }
        switch event {
        case .interruptionBegan:
            flushPlayback()
            onEvent?(.audioPaused(true))
        case .interruptionEnded:
            do {
                try await audio.resume()
                guard !finished else { return }
                onEvent?(.audioPaused(false))
            } catch {
                guard !finished else { return }
                onEvent?(.notice(error.localizedDescription))
            }
        case .engineRestarted:
            break
        case .failed(let message):
            onEvent?(.notice(message))
        }
    }

    private func play(_ chunk: GeminiLiveProtocol.AudioChunk) {
        lastModelAudioAt = now()
        receivedModelAudio = true
        audio.play(chunk.pcm, sampleRate: chunk.sampleRate)
        if !modelSpeaking {
            modelSpeaking = true
            onEvent?(.speaking(true))
        }
        watchDrain()
    }

    private func watchDrain() {
        guard drainTask == nil else { return }
        let audio = self.audio
        drainTask = Task { [weak self] in
            await audio.drained()
            guard !Task.isCancelled else { return }
            self?.playbackDrained()
        }
    }

    private func playbackDrained() {
        drainTask = nil
        guard !finished else { return }
        if audio.isPlaying {
            watchDrain()
            return
        }
        relayPlaying = false
        if modelSpeaking {
            modelSpeaking = false
            onEvent?(.speaking(false))
        }
        if goAwayPending, !turnOpen {
            runDeferredGoAway()
        } else {
            scheduleNotices(after: .milliseconds(450))
        }
    }

    private func flushPlayback() {
        drainTask?.cancel()
        drainTask = nil
        audio.stopPlayback()
        relayPlaying = false
        if modelSpeaking {
            modelSpeaking = false
            onEvent?(.speaking(false))
        }
    }

    /// RMS of s16le PCM, 0…1.
    nonisolated static func rms(_ pcm: Data) -> Float {
        let count = pcm.count / 2
        guard count > 0 else { return 0 }
        let sum = pcm.withUnsafeBytes { raw -> Float in
            var total: Float = 0
            for index in 0..<count {
                let value = Float(Int16(bitPattern: UInt16(raw[index * 2]) | UInt16(raw[index * 2 + 1]) << 8)) / 32768
                total += value * value
            }
            return total
        }
        return (sum / Float(count)).squareRoot()
    }

    // MARK: Frames

    private func handle(_ frame: GeminiLiveProtocol.ServerFrame) {
        if let handle = frame.resumeHandle { resumeHandle = handle }
        if frame.goAway { deferGoAway() }
        cancelledCalls.formUnion(frame.cancelledCallIDs)
        if !frame.functionCalls.isEmpty { handleToolCalls(frame.functionCalls) }
        handleContent(frame)
    }

    private func handleContent(_ frame: GeminiLiveProtocol.ServerFrame) {
        if frame.interrupted {
            flushPlayback()
            turnOpen = false
            relaying = false
            captions.reset()
            if goAwayPending { runDeferredGoAway() }
        }
        if let heard = frame.inputTranscript, !heard.isEmpty {
            // Gemini transcribes the user late: only words the microphone heard after the notice end its reading.
            if let voiceAt = lastUserVoiceAt, relayedAt.map({ voiceAt > $0 }) ?? true { relaying = false }
            setUserSpeaking(true)
            pushTranscript(.user, heard)
        }
        if frame.interrupted || frame.turnComplete || frame.hasModelTurn { noticeReplyPending = false }
        if frame.hasModelTurn {
            turnOpen = true
            setUserSpeaking(false)
            for chunk in frame.audio { play(chunk) }
        }
        var spoken = frame.outputTranscript.map { captions.push($0, withAudio: !frame.audio.isEmpty) } ?? ""
        if frame.turnComplete { spoken += captions.end() }
        if !spoken.isEmpty { pushTranscript(.assistant, spoken) }
        if frame.turnComplete {
            relayPlaying = relaying && audio.isPlaying
            completeModelTurn()
            relaying = false
        }
    }

    private func completeModelTurn() {
        turnOpen = false
        setUserSpeaking(false)
        let playing = audio.isPlaying
        if !playing, modelSpeaking {
            modelSpeaking = false
            onEvent?(.speaking(false))
        }
        if goAwayPending, !playing {
            runDeferredGoAway()
        } else {
            scheduleNotices(after: playing ? .zero : .milliseconds(350))
        }
    }

    private func pushTranscript(_ speaker: LiveTranscriptFragment.Speaker, _ text: String) {
        let elapsed = (now() - startedAt).liveMilliseconds
        let fragment = LiveTranscriptFragment(speaker: speaker, text: text, startMs: elapsed, endMs: elapsed)
        transcript.append(fragment)
        if transcript.count > tuning.liveBufferMax { transcript.removeFirst(transcript.count - tuning.liveBufferKeep) }
        onEvent?(.transcript(fragment))
    }

    private func setUserSpeaking(_ speaking: Bool) {
        userSpeakingTask?.cancel()
        userSpeakingTask = nil
        userSpeaking = speaking
        guard speaking else { return }
        let sleep = self.sleep
        userSpeakingTask = Task { [weak self] in
            do { try await sleep(Self.userSpeakingIdle) } catch { return }
            guard let self else { return }
            userSpeakingTask = nil
            userSpeaking = false
            if !pendingNotices.isEmpty { scheduleNotices(after: .zero) }
        }
    }

    // MARK: Tools

    private func handleToolCalls(_ calls: [GeminiLiveProtocol.FunctionCall]) {
        for call in calls {
            if let id = call.id, cancelledCalls.remove(id) != nil { continue }
            let callID = call.id ?? nextDelegationID()
            switch call.name {
            case "ask_hermes":
                activeDelegationID = callID
                answer(call, id: callID, status: "working")
                onEvent?(.delegation(id: callID, .ask(request: call.args["request"])))
            case "steer_hermes":
                answer(call, id: callID, status: "steered")
                let request = call.args["message"] ?? call.args["request"]
                onEvent?(.delegation(id: activeDelegationID ?? callID, .steer(request: request)))
            case "cancel_hermes":
                let id = activeDelegationID ?? callID
                activeDelegationID = nil
                answer(call, id: callID, status: "cancelled")
                onEvent?(.delegation(id: id, .cancel))
            default:
                send(GeminiLiveProtocol.toolResponse(id: callID, name: call.name, response: ["error": "Unknown tool: \(call.name)"]))
            }
        }
    }

    private func answer(_ call: GeminiLiveProtocol.FunctionCall, id: String, status: String) {
        send(GeminiLiveProtocol.toolResponse(id: id, name: call.name, response: ["status": status, "scheduling": "SILENT"]))
    }

    private func nextDelegationID() -> String {
        delegationCounter += 1
        return "gemini_del_\(delegationCounter)"
    }
}

// MARK: - goAway, notices and the end

extension GeminiLiveTransport {
    /// The server will drop the socket soon: rotate once the current turn and its audio are done (bounded).
    private func deferGoAway() {
        guard !finished, !reconnecting else { return }
        goAwayPending = true
        if !turnOpen, !audio.isPlaying {
            runDeferredGoAway()
            return
        }
        guard goAwayTask == nil else { return }
        let sleep = self.sleep
        goAwayTask = Task { [weak self] in
            do { try await sleep(Self.goAwayFallback) } catch { return }
            self?.goAwayTask = nil
            self?.runDeferredGoAway()
        }
    }

    private func runDeferredGoAway() {
        guard goAwayPending, !finished else { return }
        clearGoAway()
        Task { await reconnect(quota: false) }
    }

    private func clearGoAway() {
        goAwayPending = false
        goAwayTask?.cancel()
        goAwayTask = nil
    }

    // MARK: Notices

    private func appendText(_ content: String) -> String {
        String(LiveVoiceProtocol.collapse(content).prefix(tuning.liveCommentaryLimit))
    }

    private func queueNotice(
        _ text: String, ignoreUserBusy: Bool = false, silent: Bool = false, relayed: Bool = false, approval: Bool = false
    ) {
        guard !finished else { return }
        if pendingNotices.isEmpty { noticesSince = now() }
        // Only the newest status matters.
        if silent, let stale = pendingNotices.firstIndex(where: \.silent) { pendingNotices.remove(at: stale) }
        pendingNotices.append(
            Notice(text: text, ignoreUserBusy: ignoreUserBusy, silent: silent, relayed: relayed, approval: approval)
        )
        scheduleNotices(after: .zero)
    }

    private func scheduleNotices(after delay: Duration) {
        noticeTask?.cancel()
        noticeTask = nil
        guard !pendingNotices.isEmpty, !finished else { return }
        let sleep = self.sleep
        noticeTask = Task { [weak self] in
            if delay > .zero {
                do { try await sleep(delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.flushNotices()
        }
    }

    private func since(_ instant: ContinuousClock.Instant?) -> Duration {
        instant.map { now() - $0 } ?? .seconds(3600)
    }

    /// Sends what is queued once neither side is talking: context first, then the text that asks for a spoken turn.
    private func flushNotices() {
        noticeTask = nil
        guard !pendingNotices.isEmpty, isLive, !finished else { return }
        let replyStarting = noticeReplyPending && since(relayedAt) < Self.noticeReplyStartMax
        let modelBusy = replyStarting || turnOpen || audio.isPlaying || since(lastModelAudioAt) < .milliseconds(600)
        let ignoreUserBusy = pendingNotices.contains(where: \.ignoreUserBusy)
        let userBusy = !ignoreUserBusy && since(noticesSince) < Self.noticeUserWaitMax
            && (userSpeaking || since(lastUserVoiceAt) < .milliseconds(900))
        if modelBusy || userBusy {
            scheduleNotices(after: .milliseconds(500))
            return
        }
        let notices = pendingNotices
        pendingNotices.removeAll()
        let context = notices.filter(\.silent).map(\.text)
        let text = notices.filter { !$0.silent }.map(\.text).joined(separator: "\n\n")
        if !context.isEmpty { send(GeminiLiveProtocol.context(context.joined(separator: "\n"))) }
        if !text.isEmpty {
            relaying = notices.contains(where: \.relayed)
            relayedAt = now()
            noticeReplyPending = true
            send(GeminiLiveProtocol.text(text))
        }
    }

    // MARK: End

    /// The vendor ended the call (or it could not be restored): release everything, then report it.
    private func end(with event: LiveTransportEvent) {
        guard !finished else { return }
        let handler = onEvent
        teardown()
        handler?(event)
    }

    private func teardown() {
        finished = true
        audio.setLevels(nil)
        levels = nil
        guard !released else { return }
        released = true
        isLive = false
        socketGeneration += 1
        for task in [writerTask, receiveTask, micTask, audioEventsTask, drainTask, noticeTask, userSpeakingTask, goAwayTask] {
            task?.cancel()
        }
        writerTask = nil
        receiveTask = nil
        micTask = nil
        audioEventsTask = nil
        drainTask = nil
        noticeTask = nil
        userSpeakingTask = nil
        goAwayTask = nil
        outbox?.finish()
        outbox = nil
        socket?.close()
        socket = nil
        pendingNotices.removeAll()
        audio.stop()
    }
}

extension VoiceSocketMessage {
    /// The frame's bytes; Gemini sends its JSON as binary frames.
    var payload: Data {
        switch self {
        case .text(let text): Data(text.utf8)
        case .data(let data): data
        }
    }
}
