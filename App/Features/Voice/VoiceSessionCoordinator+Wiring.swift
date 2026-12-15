import Foundation
import HermesCore
import HermesVoice
import Observation

/// What a voice session is made of: options from the preferences, the recognizer and speaker ladders, and the voice
/// Live Activity that follows the session.
extension VoiceSessionCoordinator {
    static let chainedStatus = VoiceLiveStatus(mode: .chained, available: false, reason: nil, model: "", voice: "")
    /// The longest the status and stop-phrase lookups may hold the start back.
    nonisolated static let lookupBound = Duration.seconds(2)
    /// The voice activity is updated at most this often.
    static let activityGap = Duration.seconds(1)

    /// `operation`'s answer, or `fallback` when it fails or takes longer than `lookupBound`.
    nonisolated static func bounded<T: Sendable>(
        _ fallback: T, _ operation: @escaping @Sendable () async throws -> T
    ) async -> T {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { try? await operation() }
            group.addTask {
                try? await Task.sleep(for: Self.lookupBound)
                return nil
            }
            defer { group.cancelAll() }
            if let first = await group.next(), let value = first { return value }
            return fallback
        }
    }

    func makeOptions(profile: String?, stopPhrases: VoiceStopPhrases) -> VoiceOptions {
        VoiceOptions(
            inputMode: preferences.voiceTalkMode == .holdToTalk ? .holdToTalk : .handsFree,
            bargeIn: preferences.voiceBargeIn,
            silenceHold: preferences.voicePause.duration,
            sounds: preferences.voiceSounds,
            recognition: preferences.dictationEngine == .onDevice ? .onDevice : .server,
            speech: preferences.voiceSpeechSource == .onDevice ? .onDevice : .server,
            locale: .current,
            profile: profile,
            stopPhrases: stopPhrases,
            approveByVoice: preferences.voiceApproveByVoice
        )
    }

    func makeChained(
        controller: VoiceChatController,
        service: any VoiceServicing,
        options: VoiceOptions,
        notices: AsyncStream<String>.Continuation
    ) -> VoiceConversation {
        let audio = makeAudio()
        let recognizer = makeRecognizer?(options, notices)
            ?? liveRecognizer(service: service, options: options, notices: notices)
        let conversation = VoiceConversation(
            host: controller,
            audio: audio,
            recognizer: recognizer,
            speaker: makeSpeaker(options.profile, notices),
            options: options,
            sleep: sleep,
            now: now
        )
        audio.setLevels(conversation.levels)
        return conversation
    }

    private func liveRecognizer(
        service: any VoiceServicing, options: VoiceOptions, notices: AsyncStream<String>.Continuation
    ) -> any VoiceRecognizing {
        let profile = options.profile
        let dashboard = dashboard
        let onDevice = OnDeviceRecognizer(locale: options.locale)
        let server = ServerRecognizer(
            service: service, sockets: URLSessionVoiceSockets(), profile: profile,
            upload: { wav in try await dashboard.transcribe(audio: wav, mimeType: "audio/wav", profile: profile) }
        )
        switch options.recognition {
        case .onDevice:
            return FallbackRecognizer(primary: onDevice, fallback: server) {
                notices.yield("On-device recognition isn't available. Using the Hermes server.")
            }
        case .server:
            return FallbackRecognizer(primary: server, fallback: onDevice) {
                notices.yield("Server recognition isn't available. Using this iPhone.")
            }
        }
    }

    /// The reply's voice: this iPhone's, or the server's with this iPhone's as the last rung.
    static func liveSpeaker(
        service: (any VoiceServicing)?, preferences: Preferences, profile: String?, notices: AsyncStream<String>.Continuation?
    ) -> any VoiceSpeaking {
        let locale = Locale.current
        guard let service, preferences.voiceSpeechSource == .server else { return SystemSpeech(locale: locale) }
        let rungs: [any VoiceSpeaking] = [
            ServerStreamSpeech(service: service, sockets: URLSessionVoiceSockets(), profile: profile),
            ServerSentenceSpeech(service: service, profile: profile, decode: { try SpokenAudioDecoder.decode($0) }),
            SystemSpeech(locale: locale),
        ]
        return LadderSpeech(rungs: rungs) {
            notices?.yield("Hermes couldn't speak on the server. Using this iPhone's voice.")
        }
    }

    // MARK: Session changes

    func trackSession(generation mine: Int) {
        guard generation == mine, let session else { return }
        withObservationTracking {
            _ = session.phase
            _ = session.isMuted
        } onChange: { [weak self] in
            Task { @MainActor in self?.sessionChanged(generation: mine) }
        }
    }

    private func sessionChanged(generation mine: Int) {
        guard generation == mine else { return }
        schedulePush()
        trackSession(generation: mine)
    }

    // MARK: Live Activity

    /// Starts the voice activity (the system answers off the main actor). A session that ended while it was starting
    /// takes the activity down again.
    func startActivity(for controller: VoiceChatController, generation mine: Int) async {
        guard preferences.liveActivitiesEnabled, let host = activityHost, host.isAllowed else { return }
        let who = identity(controller.storedSessionID, controller.title)
        let attributes = VoiceActivityAttributes(title: who.title, agentName: who.agentName, avatarFile: who.avatarFile)
        activityStartedAt = Date()
        let initial = activityState()
        guard let id = try? await host.start(attributes: attributes, state: initial) else { return }
        guard generation == mine else {
            await host.end(id: id)
            return
        }
        activityID = id
        lastActivityPush = now()
        // The session moved on while the system was answering: the new state follows.
        if activityState() != initial { schedulePush() }
    }

    private func activityState() -> VoiceActivityAttributes.ContentState {
        let phase: VoiceActivityAttributes.ContentState.Phase
        switch session?.phase ?? .connecting {
        case .idle, .connecting: phase = .connecting
        case .listening: phase = .listening
        case .transcribing, .thinking: phase = .thinking
        case .speaking: phase = .speaking
        case .waitingForUser: phase = .waiting
        case .paused: phase = .paused
        }
        return .init(phase: phase, isMuted: session?.isMuted ?? false, startedAt: activityStartedAt)
    }

    /// Updates the activity now, or once a second has passed since the last update (the newest state is sent then).
    private func schedulePush() {
        guard activityID != nil, activityPushTask == nil else { return }
        let wait = lastActivityPush.map { Self.activityGap - $0.duration(to: now()) } ?? .zero
        guard wait > .zero else { return push() }
        let sleep = sleep
        activityPushTask = Task { [weak self] in
            try? await sleep(wait)
            guard !Task.isCancelled else { return }
            self?.activityPushTask = nil
            self?.push()
        }
    }

    private func push() {
        guard let host = activityHost, let id = activityID else { return }
        lastActivityPush = now()
        let state = activityState()
        Task { await host.update(id: id, state: state) }
    }
}
