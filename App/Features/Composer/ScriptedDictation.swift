#if DEBUG
import Foundation
import HermesCore
import Observation
import Synchronization

/// UI-test dictation (`HERMES_UITEST_DICTATION`, a JSON array of lines): every voice note "says" the next line. The microphone
/// is synthesised (a level that moves, a clock that counts), so a run needs no sound and no permission, and the transcript is
/// the script's. Debug builds only.
nonisolated final class ScriptedDictationScript: Sendable {
    private let lines: [String]
    private let next = Mutex(0)

    init(lines: [String]) { self.lines = lines }

    /// The next line, `""` once the script is used up.
    func nextLine() -> String {
        let index = next.withLock { index -> Int in
            defer { index += 1 }
            return index
        }
        return index < lines.count ? lines[index] : ""
    }
}

@MainActor
@Observable
final class ScriptedDictationRecorder: VoiceRecording {
    private(set) var isRecording = false
    @ObservationIgnored let levels = VoiceLevels()
    private(set) var elapsed: TimeInterval = 0

    @ObservationIgnored private var task: Task<Void, Never>?

    func start() async throws {
        isRecording = true
        elapsed = 0
        task = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                tick += 1
                // About 0.15 … 0.45 on the meter's scale, a slow swell with a flutter.
                levels.input = Float(0.3 + 0.15 * sin(Double(tick) / 6) * sin(Double(tick) / 1.7))
                if tick.isMultiple(of: 20) { elapsed = TimeInterval(tick / 20) }
            }
        }
    }

    func stop() async throws -> RecordedAudio {
        let duration = elapsed
        finish()
        return RecordedAudio(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("scripted-dictation-\(UUID().uuidString).m4a"),
            duration: max(duration, 1), mimeType: "audio/mp4"
        )
    }

    func cancel() {
        finish()
        elapsed = 0
    }

    private func finish() {
        task?.cancel()
        task = nil
        isRecording = false
        levels.input = 0
    }
}

/// Answers with the script's next line.
nonisolated struct ScriptedDictationTranscriber: SpeechTranscribing {
    let script: ScriptedDictationScript

    func transcribe(_ audio: RecordedAudio) async throws -> String { script.nextLine() }
}

extension MediaFactory {
    static func scripted(_ script: ScriptedDictationScript) -> MediaFactory {
        MediaFactory(
            makeRecorder: { ScriptedDictationRecorder() },
            makeTranscriber: { _, _, _ in ScriptedDictationTranscriber(script: script) }
        )
    }
}
#endif
