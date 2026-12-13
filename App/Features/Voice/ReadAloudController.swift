import Foundation
import HermesVoice

/// Speaks one reply aloud ("Read aloud" under a turn). One reply at a time; a second tap on the same reply stops it.
/// Playback-only audio (it ducks other audio and needs no microphone); the speaker is the same ladder a voice session uses.
@MainActor @Observable
final class ReadAloudController {
    /// The transcript item being read, nil when nothing is.
    private(set) var speakingItemID: String?
    /// "Couldn't read this aloud." after a failure; cleared by the presenter.
    var errorMessage: String?
    /// False while a voice session is active (the coordinator sets it): `toggle` then does nothing.
    var isEnabled = true

    @ObservationIgnored private let makeAudio: @MainActor () -> any VoiceAudio
    @ObservationIgnored private let makeSpeaker: @MainActor (_ profile: String?) -> any VoiceSpeaking
    @ObservationIgnored private var audio: (any VoiceAudio)?
    @ObservationIgnored private var session: (any VoiceSpeechSession)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(
        makeAudio: @escaping @MainActor () -> any VoiceAudio,
        makeSpeaker: @escaping @MainActor (_ profile: String?) -> any VoiceSpeaking
    ) {
        self.makeAudio = makeAudio
        self.makeSpeaker = makeSpeaker
    }

    func toggle(itemID: String, text: String, profile: String?) {
        guard isEnabled else { return }
        if speakingItemID == itemID {
            stop()
            return
        }
        stop()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        generation += 1
        let current = generation
        speakingItemID = itemID
        let audio = makeAudio()
        let speaker = makeSpeaker(profile)
        self.audio = audio
        task = Task { [weak self] in
            do {
                try await audio.start(duplex: .full)
            } catch {
                self?.finish(current, failed: true)
                return
            }
            guard let self, generation == current else {
                audio.stop()
                return
            }
            let session = await speaker.begin()
            guard generation == current else {
                await session.stop()
                audio.stop()
                return
            }
            self.session = session
            eventsTask = Task { [weak self] in
                for await event in audio.events() {
                    switch event {
                    case .interruptionBegan, .failed:
                        self?.stopIfCurrent(current)
                        return
                    case .interruptionEnded, .engineRestarted: continue
                    }
                }
            }
            await session.append(text)
            await session.finish()
            await self.play(session, on: audio, generation: current)
        }
    }

    func stop() {
        generation += 1
        let session = session
        let audio = audio
        task?.cancel()
        eventsTask?.cancel()
        task = nil
        eventsTask = nil
        self.session = nil
        self.audio = nil
        speakingItemID = nil
        audio?.stopPlayback()
        audio?.stop()
        if let session { Task { await session.stop() } }
    }

    private func stopIfCurrent(_ current: Int) {
        if generation == current { stop() }
    }

    private func play(_ session: any VoiceSpeechSession, on audio: any VoiceAudio, generation current: Int) async {
        for await event in session.output() {
            guard generation == current else { return }
            switch event {
            case let .audio(pcm, sampleRate):
                audio.play(pcm, sampleRate: sampleRate)
            case .finished:
                await audio.drained()
                finish(current, failed: false)
                return
            case .failed:
                finish(current, failed: true)
                return
            }
        }
        if generation == current { finish(current, failed: false) }
    }

    private func finish(_ current: Int, failed: Bool) {
        guard generation == current else { return }
        stop()
        if failed { errorMessage = "Couldn't read this aloud." }
    }
}
