import AVFoundation
import Foundation
import HermesCore
import os
import Speech
import Synchronization

private let speechLog = Logger(subsystem: "xyz.kuvshynov.hermes", category: "speech")

// MARK: - Server

/// Sends the recording to the dashboard's `/api/audio/transcribe` through `transcribe(audio bytes, MIME type)`.
public struct ServerSpeechTranscriber: SpeechTranscribing {
    private let upload: @Sendable (_ audio: Data, _ mimeType: String) async throws -> String

    public init(transcribe upload: @escaping @Sendable (_ audio: Data, _ mimeType: String) async throws -> String) {
        self.upload = upload
    }

    public func transcribe(_ audio: RecordedAudio) async throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: audio.url)
        } catch {
            throw DictationError.failed(error.localizedDescription)
        }
        let transcript: String
        do {
            transcript = try await upload(data, audio.mimeType)
        } catch DashboardError.transcriptionUnavailable(let message) {
            throw DictationError.transcriptionUnavailable(message)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DictationError {
            throw error
        } catch {
            throw DictationError.failed(error.localizedDescription)
        }
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DictationError.noSpeechDetected }
        return trimmed
    }
}

// MARK: - Fallback

/// Tries `primary`; only when it reports `.transcriptionUnavailable` does `fallback` run (and `onFallback` is told).
public struct FallbackSpeechTranscriber: SpeechTranscribing {
    private let primary: any SpeechTranscribing
    private let fallback: any SpeechTranscribing
    private let onFallback: (@Sendable () -> Void)?

    public init(
        primary: any SpeechTranscribing,
        fallback: any SpeechTranscribing,
        onFallback: (@Sendable () -> Void)? = nil
    ) {
        self.primary = primary
        self.fallback = fallback
        self.onFallback = onFallback
    }

    /// The same transcriber, additionally calling `onFallback` each time the fallback engine takes over
    /// (the chat tells the user once that the other engine was used).
    public func notifying(onFallback: @escaping @Sendable () -> Void) -> Self {
        Self(primary: primary, fallback: fallback, onFallback: onFallback)
    }

    public func transcribe(_ audio: RecordedAudio) async throws -> String {
        do {
            return try await primary.transcribe(audio)
        } catch DictationError.transcriptionUnavailable {
            onFallback?()
            return try await fallback.transcribe(audio)
        }
    }
}

// MARK: - On device

/// Apple on-device speech recognition: iOS 26 `SpeechAnalyzer`/`SpeechTranscriber`, else `SFSpeechRecognizer`.
public struct OnDeviceSpeechTranscriber: SpeechTranscribing {
    /// Upper bound for downloading the on-device model.
    static let assetDownloadTimeout: Duration = .seconds(120)

    private let locale: Locale

    public init(locale: Locale = .current) {
        self.locale = locale
    }

    public func transcribe(_ audio: RecordedAudio) async throws -> String {
        var analyzerFailure: String?
        if SpeechTranscriber.isAvailable, let supported = await Self.supportedAnalyzerLocale(for: locale) {
            do {
                let text = try await Self.transcribeWithAnalyzer(audio.url, locale: supported)
                return try Self.nonEmpty(text)
            } catch let error as DictationError {
                if case .transcriptionUnavailable(let message) = error { analyzerFailure = message } else { throw error }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Self.log(error, engine: "SpeechAnalyzer")
                analyzerFailure = error.localizedDescription
            }
        }
        let text = try await Self.transcribeWithRecognizer(audio.url, locale: locale, earlierFailure: analyzerFailure)
        return try Self.nonEmpty(text)
    }

    private static func nonEmpty(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DictationError.noSpeechDetected }
        return trimmed
    }

    // MARK: SpeechAnalyzer

    /// The locale `SpeechTranscriber` supports for `locale`: the equivalent one, else any supported locale of the same language.
    static func supportedAnalyzerLocale(for locale: Locale) async -> Locale? {
        if let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale) { return equivalent }
        guard let language = locale.language.languageCode else { return nil }
        return await SpeechTranscriber.supportedLocales.first { $0.language.languageCode == language }
    }

    private static func transcribeWithAnalyzer(_ url: URL, locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        try await ensureAssets(for: transcriber)

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw DictationError.failed(error.localizedDescription)
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task {
            var text = ""
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
            return text
        }
        do {
            if let lastSample = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await collector.value
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func ensureAssets(for transcriber: SpeechTranscriber) async throws {
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            return
        case .unsupported:
            throw DictationError.transcriptionUnavailable("On-device speech recognition isn't available for this language.")
        case .supported, .downloading:
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
            try await downloadAssets(request)
        @unknown default:
            throw DictationError.transcriptionUnavailable("On-device speech recognition isn't available.")
        }
    }

    /// Downloads with a bound: the download runs in an unstructured task that is abandoned (cancelled, not awaited) on timeout.
    private static func downloadAssets(_ request: AssetInstallationRequest) async throws {
        let race = ResumeOnce<Bool>()
        let download = Task {
            do {
                try await request.downloadAndInstall()
                race.resume(.success(true))
            } catch {
                race.resume(.failure(error))
            }
        }
        let timer = Task {
            guard (try? await Task.sleep(for: assetDownloadTimeout)) != nil else { return }
            race.resume(.success(false))
        }
        defer {
            timer.cancel()
            download.cancel()
        }
        let finished = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { race.begin($0) }
        } onCancel: {
            race.resume(.failure(CancellationError()))
        }
        guard finished else {
            throw DictationError.transcriptionUnavailable("The on-device speech model is still downloading. Try again shortly.")
        }
    }

    // MARK: SFSpeechRecognizer

    private static func transcribeWithRecognizer(_ url: URL, locale: Locale, earlierFailure: String?) async throws -> String {
        let status = await authorizationStatus()
        guard status == .authorized else {
            throw DictationError.transcriptionUnavailable("Speech recognition permission was denied.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw DictationError.transcriptionUnavailable(
                earlierFailure ?? "Speech recognition isn't available for this language.")
        }
        // Never let audio leave the device from this engine: the Hermes server is a separate, explicit fallback.
        guard recognizer.supportsOnDeviceRecognition else {
            let language = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
            throw DictationError.transcriptionUnavailable("On-device speech recognition isn't available for \(language).")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = true
        let run = RecognitionRun()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                run.begin(continuation)
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        run.finish(.success(result.bestTranscription.formattedString))
                    } else if let error {
                        Self.log(error, engine: "SFSpeechRecognizer")
                        run.finish(isNoSpeech(error) ? .success("") : .failure(dictationError(for: error)))
                    }
                }
                run.attach(task)
            }
        } onCancel: {
            run.cancel()
        }
    }

    private static func authorizationStatus() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Logs the real error (domain and code are not private): `localizedDescription` alone says too little to diagnose.
    private static func log(_ error: any Error, engine: String) {
        let nsError = error as NSError
        speechLog.error("\(engine, privacy: .public) failed: \(nsError.domain, privacy: .public) \(nsError.code) \(error.localizedDescription, privacy: .private)")
    }

    /// What a recogniser error means for the user. Errors that say the on-device engine cannot run here (no model for the
    /// locale, assets missing, recognition not available offline) are `.transcriptionUnavailable`, so the fallback engine
    /// (the Hermes server) takes over; anything else is a plain failure.
    static func dictationError(for error: any Error) -> DictationError {
        let nsError = error as NSError
        let description = error.localizedDescription
        if isNoSpeech(error) { return .noSpeechDetected }
        if unavailableDomains.contains(nsError.domain) || unavailableCodes[nsError.domain]?.contains(nsError.code) == true {
            return .transcriptionUnavailable(description)
        }
        let hints = ["asset", "locale", "not supported", "unsupported", "on-device", "offline", "language"]
        if hints.contains(where: { description.localizedCaseInsensitiveContains($0) }) {
            return .transcriptionUnavailable(description)
        }
        return .failed(description)
    }

    /// `kLSRErrorDomain` is the local (on-device) speech recogniser failing to start: on the simulator every attempt ends in
    /// `kLSRErrorDomain 300 "Failed to initialize recognizer"` (observed, not documented API).
    private static let unavailableDomains: Set<String> = ["kLSRErrorDomain", "com.apple.speech.localspeechrecognition"]

    /// `kAFAssistantErrorDomain` codes meaning "this engine cannot run here" (observed behaviour).
    private static let unavailableCodes: [String: Set<Int>] = ["kAFAssistantErrorDomain": [1100, 1101, 1107]]

    /// `kAFAssistantErrorDomain` 1110 / 203: the recogniser ran but found no speech (observed behaviour, not documented API).
    static func isNoSpeech(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "kAFAssistantErrorDomain" && (nsError.code == 1110 || nsError.code == 203)
    }
}

/// Resumes the recognition continuation exactly once, from whichever queue the recogniser calls back on, and lets task
/// cancellation reach the live `SFSpeechRecognitionTask`.
private final class RecognitionRun: Sendable {
    /// `SFSpeechRecognitionTask` isn't annotated `Sendable`. The only member ever used through this box is `cancel()`,
    /// which Speech expects callers to invoke from arbitrary contexts (the result handler itself runs off the main thread).
    private struct TaskBox: @unchecked Sendable { // guarded by Speech: only `cancel()` is used, which is thread-safe
        let task: SFSpeechRecognitionTask
    }

    private struct State {
        var continuation: CheckedContinuation<String, any Error>?
        var task: TaskBox?
        var cancelled = false
    }

    private let state = Mutex(State())

    func begin(_ continuation: CheckedContinuation<String, any Error>) {
        let cancelled = state.withLock { state -> Bool in
            state.continuation = continuation
            return state.cancelled
        }
        if cancelled { finish(.failure(CancellationError())) }
    }

    func attach(_ task: SFSpeechRecognitionTask) {
        let box = TaskBox(task: task)
        let cancelled = state.withLock { state -> Bool in
            state.task = box
            return state.cancelled
        }
        if cancelled { box.task.cancel() }
    }

    func finish(_ result: Result<String, any Error>) {
        let continuation = state.withLock { state -> CheckedContinuation<String, any Error>? in
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(with: result)
    }

    func cancel() {
        let box = state.withLock { state -> TaskBox? in
            state.cancelled = true
            return state.task
        }
        box?.task.cancel()
        finish(.failure(CancellationError()))
    }
}

/// A continuation resumed by whichever of several unstructured producers finishes first; later results are dropped.
/// A result that arrives before `begin` is kept and delivered when `begin` runs.
private final class ResumeOnce<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, any Error>?
        var pending: Result<Value, any Error>?
        var done = false
    }

    private let state = Mutex(State())

    func begin(_ continuation: CheckedContinuation<Value, any Error>) {
        let ready = state.withLock { state -> Result<Value, any Error>? in
            if let pending = state.pending { return pending }
            state.continuation = continuation
            return nil
        }
        if let ready { continuation.resume(with: ready) }
    }

    func resume(_ result: Result<Value, any Error>) {
        let continuation = state.withLock { state -> CheckedContinuation<Value, any Error>? in
            guard !state.done else { return nil }
            state.done = true
            guard let continuation = state.continuation else {
                state.pending = result
                return nil
            }
            state.continuation = nil
            return continuation
        }
        continuation?.resume(with: result)
    }
}
