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
    /// The running engine is GPT-Live.
    private(set) var usesGPTLive = false
    let readAloud: ReadAloudController
    private(set) var startRequestCount = 0

    @ObservationIgnored let service: (any VoiceServicing)?
    @ObservationIgnored let dashboard: any DashboardServicing
    @ObservationIgnored let preferences: Preferences
    /// How a chat is named and drawn on the voice activity (`LiveActivityIdentityResolver.identity`).
    @ObservationIgnored let identity: @MainActor (_ storedID: String?, _ title: String?) -> LiveActivityCoordinator.Identity
    @ObservationIgnored var makeAudio: @MainActor () -> any VoiceAudio = { VoiceAudioEngine() }
    @ObservationIgnored var makePeer: @MainActor () -> any LiveVoicePeer = { WebRTCLivePeer() }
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
        identity: @escaping @MainActor (_ storedID: String?, _ title: String?) -> LiveActivityCoordinator.Identity
    ) {
        let service = dashboard as? any VoiceServicing
        self.service = service
        self.dashboard = dashboard
        self.preferences = preferences
        self.identity = identity
        readAloud = ReadAloudController(
            makeAudio: { VoiceAudioEngine(playbackOnly: true) },
            makeSpeaker: { profile in
                Self.makeSpeaker(service: service, preferences: preferences, profile: profile, notices: nil)
            }
        )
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
        let live = status.mode == .gptLive && status.available
        if status.mode == .gptLive, !status.available {
            controller.notify("GPT-Live isn't set up on this server. Using standard voice.", isInfo: true)
        }
        let (notices, noticeSink) = AsyncStream<String>.makeStream()
        let options = makeOptions(profile: profile, stopPhrases: stopPhrases)
        let conversation: any VoiceSessionControlling = live
            ? LiveVoiceConversation(host: controller, peer: makePeer(), service: service, options: options)
            : makeChained(controller: controller, service: service, options: options, notices: noticeSink)
        session = conversation
        usesGPTLive = live
        begin(conversation, for: controller, generation: mine, notices: notices)
        await conversation.start()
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
        startActivity(for: controller)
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
        usesGPTLive = false
        readAloud.isEnabled = true
        defer { activityID = nil }
        guard let host = activityHost, let id = activityID else { return nil }
        return (host, id)
    }
}
