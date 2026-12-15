import AVFAudio
import Foundation
import HermesCore
import HermesVoice
import Observation

/// Owns the one voice session of the app: starts it for a chat, builds the engine the server asks for, follows its events
/// and keeps the voice Live Activity in step. Read aloud lives here too, because the two share the speaker and exclude
/// each other.
@MainActor
@Observable
final class VoiceSessionCoordinator {
    /// The chat whose voice session runs (set from the moment the user starts it, so the bar shows "Connecting…" at once).
    private(set) var active: VoiceChatController?
    /// The engine behind `active`; `nil` while it is being built.
    private(set) var session: (any VoiceSessionControlling)?
    /// The running live engine ("GPT-Live", "Gemini Live"); `nil` for the standard conversation.
    private(set) var liveEngineName: String?
    let readAloud: ReadAloudController
    private(set) var startRequestCount = 0

    /// The server's audio routes (replaced by the Gemini mock of a UI test, see `MockGeminiService`).
    @ObservationIgnored var service: (any VoiceServicing)?
    @ObservationIgnored let dashboard: any DashboardServicing
    @ObservationIgnored let preferences: Preferences
    /// How a chat is named and drawn on the voice activity (`LiveActivityIdentityResolver.identity`).
    @ObservationIgnored let identity: @MainActor (_ storedID: String?, _ title: String?) -> LiveActivityCoordinator.Identity
    @ObservationIgnored var makeAudio: @MainActor () -> any VoiceAudio = { VoiceAudioEngine() }
    @ObservationIgnored var makePeer: @MainActor () -> any LiveVoicePeer = { WebRTCLivePeer() }
    @ObservationIgnored var makeSockets: @MainActor () -> any VoiceSocketConnecting = { URLSessionVoiceSockets() }
    typealias RecognizerFactory = @MainActor (VoiceOptions, AsyncStream<String>.Continuation) -> any VoiceRecognizing
    typealias SpeakerFactory = @MainActor (_ profile: String?, _ notices: AsyncStream<String>.Continuation?) -> any VoiceSpeaking

    /// Replaces the recognizer ladder (UI tests' scripted input, unit tests); `nil` builds the real one.
    @ObservationIgnored var makeRecognizer: RecognizerFactory?
    /// The reply's voice, for a session (with its notice sink) and for Read aloud (without).
    @ObservationIgnored let makeSpeaker: SpeakerFactory
    /// Everything that waits goes through these, so tests never sleep.
    @ObservationIgnored let sleep: VoiceSleep
    @ObservationIgnored let now: VoiceClock
    @ObservationIgnored var activityHost: (any VoiceActivityHosting)?

    @ObservationIgnored var pendingStart = false
    @ObservationIgnored var generation = 0
    @ObservationIgnored var eventsTask: Task<Void, Never>?
    @ObservationIgnored var noticesTask: Task<Void, Never>?
    @ObservationIgnored var trackedGeneration = -1
    // The voice Live Activity.
    @ObservationIgnored var activityID: String?
    @ObservationIgnored var activityStartedAt = Date()
    @ObservationIgnored var lastActivityPush: ContinuousClock.Instant?
    @ObservationIgnored var activityPushTask: Task<Void, Never>?

    init(
        dashboard: any DashboardServicing,
        preferences: Preferences,
        identity: @escaping @MainActor (_ storedID: String?, _ title: String?) -> LiveActivityCoordinator.Identity,
        makeSpeaker: SpeakerFactory? = nil,
        makeReadAloudAudio: @escaping @MainActor () -> any VoiceAudio = { VoiceAudioEngine(playbackOnly: true) },
        sleep: @escaping VoiceSleep = ContinuousClock.voiceSleep,
        now: @escaping VoiceClock = ContinuousClock.voiceNow
    ) {
        let service = dashboard as? any VoiceServicing
        let speaker: SpeakerFactory = makeSpeaker ?? { profile, notices in
            Self.liveSpeaker(service: service, preferences: preferences, profile: profile, notices: notices)
        }
        self.service = service
        self.dashboard = dashboard
        self.preferences = preferences
        self.identity = identity
        self.makeSpeaker = speaker
        self.sleep = sleep
        self.now = now
        readAloud = ReadAloudController(makeAudio: makeReadAloudAudio, makeSpeaker: { profile in speaker(profile, nil) })
    }

    var isAvailable: Bool { service != nil }

    // MARK: Siri and links

    /// Siri, the Action button or `hermes://voice`: the shell opens a new chat that starts in voice mode.
    func requestStart() {
        startRequestCount += 1
        pendingStart = true
    }

    var hasPendingStart: Bool { pendingStart }

    func takePendingStart() -> Bool {
        defer { pendingStart = false }
        return pendingStart
    }

    // MARK: Intents

    func handle(_ action: VoiceIntentAction) async {
        switch action {
        case .toggleMute:
            if let session { session.setMuted(!session.isMuted) }
        case .end:
            await endActive()
        case .start:
            requestStart()
        }
    }

    // MARK: Start and end

    func start(_ controller: VoiceChatController) async {
        guard let service else {
            controller.notify("Voice mode isn't available with this server.")
            return
        }
        guard active !== controller else { return }
        await endActive()
        readAloud.stop()
        readAloud.isEnabled = false
        generation += 1
        let mine = generation
        active = controller
        let profile = controller.profile
        async let fetchedStatus = Self.bounded(Self.chainedStatus) { try await service.voiceLiveStatus(profile: profile) }
        async let fetchedStops = Self.bounded(VoiceStopPhrases.builtIn) { try await service.voiceStopPhrases(profile: profile) }
        let (status, stopPhrases) = await (fetchedStatus, fetchedStops)
        guard generation == mine else { return }
        if let engine = status.mode.liveEngineName, !status.available {
            controller.notify("\(engine) isn't set up on this server. Using standard voice.", isInfo: true)
        }
        let (notices, noticeSink) = AsyncStream<String>.makeStream()
        let options = makeOptions(profile: profile, stopPhrases: stopPhrases)
        let transport = status.available ? makeTransport(status.mode, service: service, profile: profile) : nil
        let conversation: any VoiceSessionControlling = if let transport {
            LiveVoiceConversation(host: controller, transport: transport, options: options, sleep: sleep, now: now)
        } else {
            makeChained(controller: controller, service: service, options: options, notices: noticeSink)
        }
        session = conversation
        liveEngineName = transport?.engineName
        begin(conversation, for: controller, generation: mine, notices: notices)
        // The activity request waits on the system: it runs beside the (equally slow) audio start, never ahead of it.
        async let activity: Void = startActivity(for: controller, generation: mine)
        await conversation.start()
        await activity
    }

    /// The live engine for the server's mode; `nil` for the standard conversation.
    private func makeTransport(_ mode: VoiceChatMode, service: any VoiceServicing, profile: String?) -> (any LiveVoiceTransport)? {
        switch mode {
        case .chained:
            nil
        case .gptLive:
            GPTLiveTransport(peer: makePeer(), service: service, profile: profile)
        case .geminiLive:
            GeminiLiveTransport(
                service: service, profile: profile, audio: makeAudio(), sockets: makeSockets(), sleep: sleep, now: now
            )
        }
    }

    /// Ends the session of `controller` only (a chat leaving the screen must not end another chat's session).
    func end(_ controller: VoiceChatController) async {
        guard active === controller else { return }
        await endActive()
    }

    func endActive() async {
        guard active != nil else { return }
        generation += 1
        let ended = session
        let activity = teardown()
        // Unstructured: a chat's cancelled task still ends the session cleanly.
        await Task { @MainActor in await ended?.end() }.value
        if let activity { await activity.host.end(id: activity.id) }
    }

    // MARK: Following the session

    private func begin(
        _ conversation: any VoiceSessionControlling,
        for controller: VoiceChatController,
        generation mine: Int,
        notices: AsyncStream<String>
    ) {
        let events = conversation.events()
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self, generation == mine else { return }
                switch event {
                case let .notice(message): controller.notify(message, isInfo: true)
                case let .ended(reason): await finish(reason, controller: controller, generation: mine)
                }
            }
        }
        noticesTask = Task { [weak controller] in
            for await message in notices { controller?.notify(message, isInfo: true) }
        }
        // (The voice activity starts beside the conversation, see `start(_:)`.)
        trackSession(generation: mine)
    }

    /// The engine ended by itself (stop phrase, silence, failure, the server closed it).
    private func finish(_ reason: VoiceEndReason, controller: VoiceChatController, generation mine: Int) async {
        guard generation == mine else { return }
        generation += 1
        let activity = teardown()
        switch reason {
        case let .failed(message):
            controller.notify(message, offersSettings: AVAudioApplication.shared.recordPermission == .denied)
        case let .closedByServer(message):
            controller.notify(message)
        case .user, .stopPhrase, .idle:
            break
        }
        if let activity { await activity.host.end(id: activity.id) }
    }

    /// Clears the session state; the voice activity (if any) is returned for the caller to end.
    private func teardown() -> (host: any VoiceActivityHosting, id: String)? {
        eventsTask?.cancel()
        eventsTask = nil
        noticesTask?.cancel()
        noticesTask = nil
        activityPushTask?.cancel()
        activityPushTask = nil
        active = nil
        session = nil
        liveEngineName = nil
        readAloud.isEnabled = true
        defer { activityID = nil }
        guard let host = activityHost, let id = activityID else { return nil }
        return (host, id)
    }
}
