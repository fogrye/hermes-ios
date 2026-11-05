import Foundation
import HermesCore
import Synchronization
import Testing
@testable import HermesMedia

/// Minimal `DashboardServicing`: only `transcribe` is meaningful; everything else is never called by the transcribers.
private struct FakeDashboard: DashboardServicing {
    struct Unused: Error {}
    var onTranscribe: @Sendable (Data, String, String?) async throws -> String

    func transcribe(audio: Data, mimeType: String, profile: String?) async throws -> String {
        try await onTranscribe(audio, mimeType, profile)
    }

    func status() async throws -> ServerStatus { throw Unused() }
    func me() async throws -> UserIdentity { throw Unused() }
    func modelInfo(profile: String?) async throws -> ModelInfo { throw Unused() }
    func modelOptions(profile: String?) async throws -> ModelOptions { throw Unused() }
    func listSessions(profile: String?, limit: Int, offset: Int) async throws -> SessionPage { throw Unused() }
    func searchSessions(query: String, profile: String?, limit: Int) async throws -> [SessionSummary] { throw Unused() }
    func messages(sessionID: String, profile: String?) async throws -> [RawMessage] { throw Unused() }
    func setPinned(_ pinned: Bool, sessionID: String, profile: String?) async throws { throw Unused() }
    func setArchived(_ archived: Bool, sessionID: String, profile: String?) async throws { throw Unused() }
    func setUnread(_ unread: Bool, sessionID: String, profile: String?) async throws { throw Unused() }
    func rename(sessionID: String, title: String?, profile: String?) async throws { throw Unused() }
    func deleteSession(sessionID: String, profile: String?) async throws { throw Unused() }
    func media(path: String) async throws -> Data { throw Unused() }
    func skills(profile: String?) async throws -> [SkillInfo] { throw Unused() }
    func soul(profile: String) async throws -> String { throw Unused() }
    func deleteProfile(name: String) async throws -> ProfileDeletion { throw Unused() }
    func gatewayConnectionURL() async throws -> URL { throw Unused() }
}

private struct ScriptedTranscriber: SpeechTranscribing {
    var outcome: Result<String, DictationError>
    func transcribe(_ audio: RecordedAudio) async throws -> String { try outcome.get() }
}

private struct SpyTranscriber: SpeechTranscribing {
    let calls: CallCounter
    let outcome: Result<String, DictationError>
    func transcribe(_ audio: RecordedAudio) async throws -> String {
        calls.increment()
        return try outcome.get()
    }
}

private final class CallCounter: Sendable {
    private let value = Mutex(0)
    func increment() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
    var wasCalled: Bool { value.withLock { $0 > 0 } }
}

private func tempAudio(_ bytes: Data = Data("audio-bytes".utf8)) throws -> RecordedAudio {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-test-\(UUID().uuidString).m4a")
    try bytes.write(to: url)
    return RecordedAudio(url: url, duration: 2, mimeType: "audio/mp4")
}

@Suite("Server transcriber")
struct ServerSpeechTranscriberTests {
    @Test func sendsFileBytesMIMETypeAndProfileThenTrimsResult() async throws {
        let audio = try tempAudio()
        defer { try? FileManager.default.removeItem(at: audio.url) }
        let dashboard = FakeDashboard { data, mime, profile in
            #expect(data == Data("audio-bytes".utf8))
            #expect(mime == "audio/mp4")
            #expect(profile == "work")
            return "  hello world \n"
        }
        let text = try await ServerSpeechTranscriber(dashboard: dashboard, profile: "work").transcribe(audio)
        #expect(text == "hello world")
    }

    @Test func missingSTTProviderMapsToTranscriptionUnavailable() async throws {
        let audio = try tempAudio()
        defer { try? FileManager.default.removeItem(at: audio.url) }
        let dashboard = FakeDashboard { _, _, _ in throw DashboardError.transcriptionUnavailable("No STT provider") }
        await #expect(throws: DictationError.transcriptionUnavailable("No STT provider")) {
            try await ServerSpeechTranscriber(dashboard: dashboard, profile: nil).transcribe(audio)
        }
    }

    @Test func emptyTranscriptMapsToNoSpeech() async throws {
        let audio = try tempAudio()
        defer { try? FileManager.default.removeItem(at: audio.url) }
        let dashboard = FakeDashboard { _, _, _ in " \n\t" }
        await #expect(throws: DictationError.noSpeechDetected) {
            try await ServerSpeechTranscriber(dashboard: dashboard, profile: nil).transcribe(audio)
        }
    }

    @Test func otherErrorsBecomeFailedWithLocalizedDescription() async throws {
        let audio = try tempAudio()
        defer { try? FileManager.default.removeItem(at: audio.url) }
        struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
        let dashboard = FakeDashboard { _, _, _ in throw Boom() }
        await #expect(throws: DictationError.failed("boom")) {
            try await ServerSpeechTranscriber(dashboard: dashboard, profile: nil).transcribe(audio)
        }
    }

    @Test func unreadableRecordingBecomesFailed() async {
        let audio = RecordedAudio(url: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).m4a"), duration: 1, mimeType: "audio/mp4")
        let dashboard = FakeDashboard { _, _, _ in "never" }
        await #expect {
            try await ServerSpeechTranscriber(dashboard: dashboard, profile: nil).transcribe(audio)
        } throws: { error in
            if case DictationError.failed = error { return true }
            return false
        }
    }
}

@Suite("Fallback transcriber")
struct FallbackSpeechTranscriberTests {
    private let audio = RecordedAudio(url: URL(fileURLWithPath: "/tmp/unused.m4a"), duration: 1, mimeType: "audio/mp4")

    @Test func primarySuccessSkipsFallback() async throws {
        let calls = CallCounter()
        let transcriber = FallbackSpeechTranscriber(
            primary: ScriptedTranscriber(outcome: .success("primary")),
            fallback: SpyTranscriber(calls: calls, outcome: .success("fallback")))
        #expect(try await transcriber.transcribe(audio) == "primary")
        #expect(!calls.wasCalled)
    }

    @Test func unavailablePrimaryFallsBack() async throws {
        let calls = CallCounter()
        let transcriber = FallbackSpeechTranscriber(
            primary: ScriptedTranscriber(outcome: .failure(.transcriptionUnavailable("no model"))),
            fallback: SpyTranscriber(calls: calls, outcome: .success("fallback")))
        #expect(try await transcriber.transcribe(audio) == "fallback")
        #expect(calls.count == 1)
    }

    @Test(arguments: [
        DictationError.noSpeechDetected,
        .failed("x"),
        .microphonePermissionDenied,
        .noMicrophone,
    ])
    func otherErrorsDoNotFallBack(error: DictationError) async {
        let calls = CallCounter()
        let transcriber = FallbackSpeechTranscriber(
            primary: ScriptedTranscriber(outcome: .failure(error)),
            fallback: SpyTranscriber(calls: calls, outcome: .success("fallback")))
        await #expect(throws: error) { try await transcriber.transcribe(audio) }
        #expect(!calls.wasCalled)
    }

    @Test func fallbackErrorIsPropagated() async {
        let transcriber = FallbackSpeechTranscriber(
            primary: ScriptedTranscriber(outcome: .failure(.transcriptionUnavailable("a"))),
            fallback: ScriptedTranscriber(outcome: .failure(.transcriptionUnavailable("b"))))
        await #expect(throws: DictationError.transcriptionUnavailable("b")) { try await transcriber.transcribe(audio) }
    }

    @Test func fallbackNotifiesOnlyWhenItTakesOver() async throws {
        let notified = CallCounter()
        let working = FallbackSpeechTranscriber(
            primary: ScriptedTranscriber(outcome: .success("primary")),
            fallback: ScriptedTranscriber(outcome: .success("fallback")))
            .notifying { notified.increment() }
        #expect(try await working.transcribe(audio) == "primary")
        #expect(!notified.wasCalled)

        let unavailable = FallbackSpeechTranscriber(
            primary: ScriptedTranscriber(outcome: .failure(.transcriptionUnavailable("no stt"))),
            fallback: ScriptedTranscriber(outcome: .success("fallback")))
            .notifying { notified.increment() }
        #expect(try await unavailable.transcribe(audio) == "fallback")
        #expect(notified.count == 1)
    }
}

@Suite("On-device error mapping")
struct OnDeviceErrorMappingTests {
    private func error(_ domain: String, _ code: Int, _ text: String = "boom") -> NSError {
        NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: text])
    }

    @Test func recogniserThatCannotStartIsUnavailableSoTheServerEngineTakesOver() {
        // What the simulator reports for every on-device attempt.
        let mapped = OnDeviceSpeechTranscriber.dictationError(for: error("kLSRErrorDomain", 300, "Failed to initialize recognizer"))
        #expect(mapped == .transcriptionUnavailable("Failed to initialize recognizer"))
        #expect(
            OnDeviceSpeechTranscriber.dictationError(for: error("kAFAssistantErrorDomain", 1101, "x")) == .transcriptionUnavailable("x")
        )
    }

    @Test func missingModelOrLanguageIsUnavailable() {
        for text in ["The language model asset is missing", "Locale not supported", "On-device recognition is offline-only"] {
            #expect(OnDeviceSpeechTranscriber.dictationError(for: error("SomeDomain", 9, text)) == .transcriptionUnavailable(text))
        }
    }

    @Test func silenceStaysNoSpeechAndOtherErrorsStayFailures() {
        #expect(OnDeviceSpeechTranscriber.dictationError(for: error("kAFAssistantErrorDomain", 1110)) == .noSpeechDetected)
        #expect(OnDeviceSpeechTranscriber.dictationError(for: error("NSURLErrorDomain", -1009, "boom")) == .failed("boom"))
    }

    @Test func unavailableOnDeviceFallsThroughToTheServerEngine() async throws {
        struct Failing: SpeechTranscribing {
            func transcribe(_ audio: RecordedAudio) async throws -> String {
                throw OnDeviceSpeechTranscriber.dictationError(for: NSError(domain: "kLSRErrorDomain", code: 300))
            }
        }
        struct Server: SpeechTranscribing {
            func transcribe(_ audio: RecordedAudio) async throws -> String { "from the server" }
        }
        let audio = RecordedAudio(url: URL(fileURLWithPath: "/tmp/unused.m4a"), duration: 1, mimeType: "audio/mp4")
        let text = try await FallbackSpeechTranscriber(primary: Failing(), fallback: Server()).transcribe(audio)
        #expect(text == "from the server")
    }
}
