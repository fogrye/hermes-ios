import Foundation

/// The quiet blips played while Hermes is thinking (`thinking-sound.ts`): first one after a short delay, then at a
/// randomised interval, until stopped.
@MainActor
final class ThinkingSound {
    private let audio: any VoiceAudio
    private let tuning: VoiceTuning
    private let sleep: VoiceSleep
    private var task: Task<Void, Never>?
    /// The two blips (high and low pitch), rendered once, off the main actor.
    private var blips: Task<[Data], Never>?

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
        let rendering = blips ?? Task { await Self.render(tuning) }
        blips = rendering
        task = Task { [weak self] in
            var index = 0
            while !Task.isCancelled {
                let delay = VoiceTones.thinkingDelay(index: index, random: Double.random(in: 0..<1), tuning: tuning)
                do { try await sleep(delay) } catch { return }
                let rendered = await rendering.value
                guard let self, !Task.isCancelled else { return }
                self.audio.play(rendered[index % rendered.count], sampleRate: Double(tuning.tonesSampleRate))
                index += 1
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Sine synthesis with a `pow` and a `sin` per sample: milliseconds, so not on the main actor.
    @concurrent
    private static func render(_ tuning: VoiceTuning) async -> [Data] {
        [VoiceTones.thinkingBlip(index: 0, tuning: tuning), VoiceTones.thinkingBlip(index: 1, tuning: tuning)]
    }
}
