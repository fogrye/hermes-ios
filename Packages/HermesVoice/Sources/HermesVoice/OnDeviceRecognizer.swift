#if canImport(Speech) && os(iOS)
import AVFoundation
import Foundation
import HermesCore
import Speech
import Synchronization

/// Live recognition on this iPhone with `SpeechAnalyzer` / `SpeechTranscriber` (volatile results give the caption).
public final class OnDeviceRecognizer: VoiceRecognizing {
    private let locale: Locale
    private let tuning: VoiceTuning
    private let readyLocale = Mutex<Locale?>(nil)

    public init(locale: Locale, tuning: VoiceTuning = .standard) {
        self.locale = locale
        self.tuning = tuning
    }

    /// Resolves the locale and installs the model, for at most `tuning.assetPreparation`. Never throws: `begin` reports
    /// "not ready" so the fallback recognizer takes over while a download continues.
    public func prepare() async {
        guard SpeechTranscriber.isAvailable, let supported = await SpeechAssets.supportedAnalyzerLocale(for: locale) else { return }
        let transcriber = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        guard (try? await SpeechAssets.ensureAssets(for: transcriber, timeout: tuning.assetPreparation)) != nil else { return }
        readyLocale.withLock { $0 = supported }
    }

    public func begin(sampleRate: Int) async throws -> any VoiceUtterance {
        guard let supported = readyLocale.withLock({ $0 }) else {
            throw DictationError.transcriptionUnavailable("On-device speech recognition isn't ready.")
        }
        let utterance = OnDeviceUtterance(locale: supported, sampleRate: sampleRate)
        try await utterance.start()
        return utterance
    }
}

private actor OnDeviceUtterance: VoiceUtterance {
    private struct Transcript {
        var finalized = ""
        var volatile = ""
        var text: String { finalized + volatile }
    }

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let sampleRate: Int
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var inputSink: AsyncStream<AnalyzerInput>.Continuation?
    private var collector: Task<String, any Error>?
    nonisolated private let stream: AsyncStream<String>
    nonisolated private let sink: AsyncStream<String>.Continuation

    init(locale: Locale, sampleRate: Int) {
        transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        analyzer = SpeechAnalyzer(modules: [transcriber])
        self.sampleRate = sampleRate
        let channel = AsyncStream<String>.makeStream()
        stream = channel.stream
        sink = channel.continuation
    }

    func start() async throws {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)
        else { throw DictationError.transcriptionUnavailable("On-device speech recognition isn't available.") }
        targetFormat = format
        converter = AVAudioConverter(from: source, to: format)
        let input = AsyncStream<AnalyzerInput>.makeStream()
        inputSink = input.continuation
        let transcriber = transcriber
        let sink = sink
        collector = Task {
            var transcript = Transcript()
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                if result.isFinal {
                    transcript.finalized += text
                    transcript.volatile = ""
                } else {
                    transcript.volatile = text
                }
                sink.yield(transcript.text)
            }
            return transcript.finalized
        }
        do {
            try await analyzer.start(inputSequence: input.stream)
        } catch {
            await cancel()
            throw DictationError.transcriptionUnavailable(error.localizedDescription)
        }
    }

    nonisolated func partials() -> AsyncStream<String> { stream }

    func append(_ pcm: Data) async {
        guard let buffer = convertedBuffer(pcm) else { return }
        inputSink?.yield(AnalyzerInput(buffer: buffer))
    }

    func finish() async throws -> String {
        inputSink?.finish()
        inputSink = nil
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            let text = try await collector?.value ?? ""
            sink.finish()
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is CancellationError {
            await cancel()
            throw CancellationError()
        } catch {
            await cancel()
            throw DictationError.failed(error.localizedDescription)
        }
    }

    func cancel() async {
        inputSink?.finish()
        inputSink = nil
        collector?.cancel()
        sink.finish()
        await analyzer.cancelAndFinishNow()
    }

    /// s16le at the microphone rate → the analyzer's preferred format.
    private func convertedBuffer(_ pcm: Data) -> AVAudioPCMBuffer? {
        let samples = PCM.floats(fromS16LE: pcm)
        guard !samples.isEmpty, let converter, let targetFormat,
              let source = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = source.floatChannelData?[0]
        else { return nil }
        source.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { channel.update(from: base, count: samples.count) }
        }
        let ratio = targetFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return source
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }
}
#endif
