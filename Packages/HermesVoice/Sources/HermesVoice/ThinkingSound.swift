import Foundation

/// The quiet blips played while Hermes is thinking (`thinking-sound.ts`): first one after a short delay, then at a
/// randomised interval, until stopped.
@MainActor
final class ThinkingSound {
    private let audio: any VoiceAudio
    private let tuning: VoiceTuning
    private let sleep: VoiceSleep
    private var task: Task<Void, Never>?

    init(audio: any VoiceAudio, tuning: VoiceTuning, sleep: @escaping VoiceSleep) {
        self.audio = audio
        self.tuning = tuning
        self.sleep = sleep
    }

    var isPlaying: Bool { task != nil }

    func start() {
        guard task == nil else { return }
        let tuning = tuning
        let sleep = sleep
        task = Task { [weak self] in
            var index = 0
            while !Task.isCancelled {
                let delay = VoiceTones.thinkingDelay(index: index, random: Double.random(in: 0..<1), tuning: tuning)
                do { try await sleep(delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.audio.play(VoiceTones.thinkingBlip(index: index, tuning: tuning), sampleRate: Double(tuning.tonesSampleRate))
                index += 1
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
