#if canImport(Speech) && !os(watchOS)
import Foundation
import HermesCore
import Speech
import Synchronization

/// Locale resolution and model installation for Apple's `SpeechTranscriber`; the one implementation shared by dictation
/// (`HermesMedia`) and live voice recognition.
public enum SpeechAssets {
    /// The locale `SpeechTranscriber` supports for `locale`: the equivalent one, else any supported locale of the same language.
    public static func supportedAnalyzerLocale(for locale: Locale) async -> Locale? {
        if let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale) { return equivalent }
        guard let language = locale.language.languageCode else { return nil }
        return await SpeechTranscriber.supportedLocales.first { $0.language.languageCode == language }
    }

    /// Makes sure the model for `transcriber` is installed, downloading it for at most `timeout`.
    public static func ensureAssets(for transcriber: SpeechTranscriber, timeout: Duration) async throws {
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            return
        case .unsupported:
            throw DictationError.transcriptionUnavailable("On-device speech recognition isn't available for this language.")
        case .supported, .downloading:
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
            try await downloadAssets(request, timeout: timeout)
        @unknown default:
            throw DictationError.transcriptionUnavailable("On-device speech recognition isn't available.")
        }
    }

    /// Downloads with a bound: the download runs in an unstructured task that is abandoned (cancelled, not awaited) on timeout.
    private static func downloadAssets(_ request: AssetInstallationRequest, timeout: Duration) async throws {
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
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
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
#endif
