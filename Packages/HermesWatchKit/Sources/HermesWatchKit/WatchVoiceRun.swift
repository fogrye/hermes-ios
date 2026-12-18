import AVFAudio
import Foundation
import HermesCore
import HermesGateway
import HermesVoice
import Observation

/// The services a voice session on the Watch talks to.
typealias WatchDashboard = DashboardServicing & VoiceServicing

/// One voice conversation of the Watch, from the tap to the end: the chat it runs in (`WatchVoiceHost`), the engine
/// (`VoiceConversation`: microphone → server recognition → the agent's turn → the Watch's own voice) and what the screen shows
/// of both (`frame()`).
@MainActor
@Observable
final class WatchVoiceRun {
    enum Target {
        /// A new chat with `profile`'s agent (`nil` = the default agent); the session is created with the first message.
        case new(profile: String?, overrides: SessionOverrides)
        case resume(SessionKey)
    }

    struct Environment {
        var gateway: any GatewayServicing
        var dashboard: any WatchDashboard
        var settings: WatchSettings
        /// Opens `gateway`'s socket; called once the audio session is active (see `open()`).
        var connect: @MainActor () async -> Void
    }

    /// What the screen shows at this moment, and the two levels the waveform follows.
    struct Frame: Equatable {
        var state: WatchVoiceState
        var input: Float
        var output: Float
    }

    let agent: WatchAgent
    let startedAt: Date

    private(set) var host: WatchVoiceHost?
    private(set) var conversation: VoiceConversation?
    /// Why the conversation stopped or could not start (the screen says it and offers to try again).
    private(set) var failure: String?
    private(set) var isEnded = false

    private let target: Target
    private let environment: Environment
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    /// The stop-phrases fetch, started with the chat so it overlaps the connection instead of following it.
    @ObservationIgnored private var phrasesTask: Task<VoiceStopPhrases, Never>?
    @ObservationIgnored private var audio: (any VoiceAudio)?
    /// The gateway was opened (once per run; a retry reconnects it instead).
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var outputVolume: Float = 0.7
    /// Called when the conversation ended by itself (a stop phrase, a long silence).
    @ObservationIgnored var onFinished: (@MainActor () -> Void)?

    init(agent: WatchAgent, target: Target, environment: Environment, startedAt: Date = Date()) {
        self.agent = agent
        self.target = target
        self.environment = environment
        self.startedAt = startedAt
    }

    private var speaksReplies: Bool { environment.settings.spokenReplies == .thisWatch }

    // MARK: Lifecycle

    func start() {
        guard !isEnded, startTask == nil, conversation == nil else { return }
        failure = nil
        startTask = Task { [weak self] in
            await self?.open()
            self?.startTask = nil
        }
    }

    /// The Crown volume (0…1), applied to playback now and whenever the audio engine is (re)built.
    func setOutputVolume(_ volume: Double) {
        outputVolume = Float(min(max(volume, 0), 1))
        applyOutputVolume()
    }

    private func applyOutputVolume() {
        #if os(iOS) || os(watchOS)
        (audio as? VoiceAudioEngine)?.setOutputVolume(outputVolume)
        #endif
    }

    private func open() async {
        if phrasesTask == nil {
            let dashboard = environment.dashboard
            let profile: String? = switch target {
            case let .new(profile, _): profile
            case let .resume(key): key.profile
            }
            phrasesTask = Task {
                await Self.bounded(VoiceStopPhrases.builtIn) { try await dashboard.voiceStopPhrases(profile: profile) }
            }
        }
        do {
            // watchOS opens a WebSocket on a real watch only while the app's audio session is active (TN3135; the simulator
            // always does): the conversation's session goes on before the gateway and the recognizer's sockets connect.
            try Self.activateAudioSession()
            guard !isEnded, !Task.isCancelled else { return }
            if !connected {
                connected = true
                await environment.connect()
            }
            let host = try await readyHost()
            guard !isEnded, !Task.isCancelled else { return }
            await begin(host)
        } catch {
            guard !isEnded, !Task.isCancelled else { return }
            failure = WatchVoiceText.describe(error)
        }
    }

    private func readyHost() async throws -> WatchVoiceHost {
        if let host {
            try await host.openIfNeeded()
            return host
        }
        let host: WatchVoiceHost
        switch target {
        case let .new(profile, overrides):
            host = WatchVoiceHost(gateway: environment.gateway, profile: profile, overrides: overrides, resuming: nil)
        case let .resume(key):
            host = WatchVoiceHost(gateway: environment.gateway, profile: key.profile, overrides: .none, resuming: key.id)
        }
        host.start()
        self.host = host
        try await host.openIfNeeded()
        return host
    }

    private func begin(_ host: WatchVoiceHost) async {
        guard let audio = WatchVoiceTestHooks.makeAudio?() ?? Self.makeAudio() else {
            failure = String(localized: "Voice isn't available on this device.", bundle: .module)
            return
        }
        let profile = host.profile
        let dashboard = environment.dashboard
        let settings = environment.settings
        let stopPhrases = await phrasesTask?.value ?? VoiceStopPhrases.builtIn
        guard !isEnded, !Task.isCancelled else { return }
        let options = VoiceOptions(
            inputMode: .handsFree,
            bargeIn: true,
            sounds: settings.spokenReplies == .thisWatch,
            recognition: .server,
            speech: .onDevice,
            locale: .current,
            profile: profile,
            stopPhrases: stopPhrases,
            approveByVoice: settings.approveByVoice
        )
        let recognizer: any VoiceRecognizing = WatchVoiceTestHooks.makeRecognizer?() ?? ServerRecognizer(
            service: dashboard,
            sockets: URLSessionVoiceSockets(),
            profile: profile,
            upload: { wav in try await dashboard.transcribe(audio: wav, mimeType: "audio/wav", profile: profile) }
        )
        let speaker: any VoiceSpeaking = if settings.spokenReplies == .thisWatch {
            SystemSpeech(locale: .current, voiceIdentifier: settings.voiceIdentifier, rate: Self.rate(for: settings.speakingSpeed))
        } else {
            SilentSpeech()
        }
        let conversation = VoiceConversation(host: host, audio: audio, recognizer: recognizer, speaker: speaker, options: options)
        audio.setLevels(conversation.levels)
        self.audio = audio
        applyOutputVolume()
        self.conversation = conversation
        let events = conversation.events()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
        await conversation.start()
    }

    private func handle(_ event: VoiceSessionEvent) {
        guard case let .ended(reason) = event, !isEnded else { return }
        switch reason {
        case .user:
            break
        case .stopPhrase, .idle:
            isEnded = true
            onFinished?()
        case let .failed(message), let .closedByServer(message):
            conversation = nil
            failure = message
        }
    }

    /// Ends the conversation and lets go of the microphone and the gateway. Safe to call more than once.
    func end() async {
        isEnded = true
        startTask?.cancel()
        startTask = nil
        eventsTask?.cancel()
        eventsTask = nil
        phrasesTask?.cancel()
        phrasesTask = nil
        let closing = conversation
        conversation = nil
        audio = nil
        await closing?.end()
        host?.stop()
    }

    // MARK: Controls

    func toggleMute() {
        guard let conversation else { return }
        conversation.setMuted(!conversation.isMuted)
    }

    /// Send now · Interrupt · Resume · Try again.
    func primaryAction() {
        if failure != nil || (conversation == nil && startTask == nil) {
            retry()
            return
        }
        guard let conversation else { return }
        if conversation.phase == .paused(.offline) || host?.isConnected == false {
            Task { await environment.gateway.reconnectNow() }
            return
        }
        conversation.primaryAction()
    }

    private func retry() {
        failure = nil
        start()
        Task { await environment.gateway.reconnectNow() }
    }

    // MARK: What the screen shows

    func frame() -> Frame {
        var phase = WatchVoicePhase.connecting
        var caption = ""
        var tone = WatchVoiceState.CaptionTone.primary
        var canSend = false
        var input: Float = 0
        var output: Float = 0
        if let failure {
            phase = .offline
            caption = failure
            tone = .secondary
        } else if let conversation {
            let user = conversation.userText
            // The reply caption is built only where it is shown.
            func replyCaption() -> String { host?.replyCaption() ?? "" }
            // Spoken replies off: the reply is read on the screen, then stays until the user speaks again.
            let reply = !speaksReplies ? replyCaption() : ""
            let readsReply = !reply.isEmpty
            switch conversation.phase {
            case .idle, .connecting:
                phase = .connecting
            case .listening, .waitingForUser:
                if conversation.isMuted {
                    phase = .muted
                    caption = WatchVoiceText.muted
                    tone = .tertiary
                } else {
                    phase = .listening
                    input = conversation.levels.input
                    caption = readsReply && user == host?.lastSubmitted ? reply : user
                    canSend = conversation.hasHeardSpeech
                }
            case .transcribing:
                phase = .thinking(tool: nil)
                caption = user
                tone = .secondary
            case .thinking:
                phase = .thinking(tool: host?.activeToolLabel())
                if readsReply {
                    caption = reply
                } else {
                    caption = user
                    tone = .secondary
                }
            case .speaking:
                phase = .speaking
                output = conversation.levels.output
                let spoken = speaksReplies ? replyCaption() : reply
                if spoken.isEmpty {
                    caption = user
                    tone = .secondary
                } else {
                    caption = spoken
                }
            case let .paused(reason):
                tone = .secondary
                (phase, caption) = Self.paused(reason)
            }
        }
        let state = WatchVoiceState(
            agent: agent, key: host?.key, startedAt: startedAt, phase: phase, caption: caption, captionTone: tone,
            canSendNow: canSend, approval: host?.pendingApprovalRequest.map(card(for:))
        )
        return Frame(state: state, input: input, output: output)
    }

    /// What a paused conversation shows: Offline for a lost connection, Paused when something took the microphone.
    private static func paused(_ reason: VoicePauseReason) -> (WatchVoicePhase, String) {
        switch reason {
        case .offline: (.offline, WatchVoiceText.offline)
        case .interrupted: (.paused, WatchVoiceText.paused)
        case .audioFailed: (.paused, WatchVoiceText.microphoneStopped)
        }
    }

    private func card(for request: ApprovalRequest) -> WatchApproval {
        let tool = request.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reason = request.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return WatchApproval(
            id: request.id, agent: agent, key: host?.key,
            tool: tool.isEmpty ? String(localized: "command", bundle: .module) : tool,
            command: request.command, reason: reason.isEmpty ? nil : reason
        )
    }

    // MARK: Platform pieces

    /// The conversation's audio session (`VoiceAudioCore.applySession`'s), made active now. A no-op where sockets need none.
    private static func activateAudioSession() throws {
        #if os(watchOS)
        guard WatchVoiceTestHooks.makeAudio == nil else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        try session.setActive(true)
        #endif
    }

    private static func makeAudio() -> (any VoiceAudio)? {
        #if os(iOS) || os(watchOS)
        return VoiceAudioEngine()
        #else
        return nil
        #endif
    }

    /// `AVSpeechUtterance.rate` of a speaking speed.
    static func rate(for speed: WatchSpeakingSpeed) -> Float {
        switch speed {
        case .slower: 0.42
        case .normal: AVSpeechUtteranceDefaultSpeechRate
        case .faster: 0.58
        }
    }

    /// `operation`'s answer, or `fallback` when it fails or takes longer than two seconds.
    nonisolated static func bounded<T: Sendable>(
        _ fallback: T, _ operation: @escaping @Sendable () async throws -> T
    ) async -> T {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { try? await operation() }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            defer { group.cancelAll() }
            if let first = await group.next(), let value = first { return value }
            return fallback
        }
    }
}
