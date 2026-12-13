import Foundation
import HermesCore
import Synchronization
import Testing
@testable import HermesVoice

/// A recognizer whose utterances finish with a scripted result.
final class StreamFakeRecognizer: VoiceRecognizing {
    private let result: Result<String, any Error>
    private let beginError: (any Error)?
    private let state = Mutex(State())

    private struct State {
        var begun = 0
        var fed = Data()
    }

    init(finish result: Result<String, any Error> = .success(""), beginError: (any Error)? = nil) {
        self.result = result
        self.beginError = beginError
    }

    var begun: Int { state.withLock { $0.begun } }
    var fed: Data { state.withLock { $0.fed } }

    func prepare() async {}

    func begin(sampleRate: Int) async throws -> any VoiceUtterance {
        if let beginError { throw beginError }
        state.withLock { $0.begun += 1 }
        return StreamFakeUtterance(result: result, owner: self)
    }

    fileprivate func feed(_ pcm: Data) { state.withLock { $0.fed.append(pcm) } }
}

private struct StreamFakeUtterance: VoiceUtterance {
    let result: Result<String, any Error>
    let owner: StreamFakeRecognizer

    func partials() -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func append(_ pcm: Data) async { owner.feed(pcm) }
    func finish() async throws -> String { try result.get() }
    func cancel() async {}
}

struct RecognizerTests {
    private func recognizer(
        sockets: StreamFakeSockets,
        sleep: @escaping VoiceSleep = streamForever,
        upload: @escaping VoiceUpload = { _ in "uploaded" }
    ) -> ServerRecognizer {
        ServerRecognizer(service: StreamFakeService(), sockets: sockets, profile: nil, upload: upload, sleep: sleep)
    }

    private static let finalOnEOS: @Sendable (String) -> [Result<VoiceSocketMessage, any Error>] = { text in
        text.contains("eos") ? [streamText(#"{"type":"final","transcript":" hello world ","provider":"x"}"#)] : []
    }

    @Test func streamsPCMAndReturnsTheFinalTranscript() async throws {
        let sockets = StreamFakeSockets { _ in
            StreamFakeSocket(inbox: [streamText(#"{"type":"partial","text":"hel"}"#)], reactions: Self.finalOnEOS)
        }
        let utterance = try await recognizer(sockets: sockets).begin(sampleRate: 16000)
        var partials = utterance.partials().makeAsyncIterator()
        #expect(await partials.next() == "hel")
        await utterance.append(Data(count: 6))
        let text = try await utterance.finish()
        #expect(text == "hello world")
        let socket = sockets.sockets[0]
        #expect(socket.sentTexts == [#"{"sample_rate":16000}"#, #"{"eos":true}"#])
        #expect(socket.sentData == [Data(count: 6)])
    }

    @Test func errorFrameUploadsTheKeptAudioAndLaterUtterancesSkipTheSocket() async throws {
        let uploads = Mutex<[Data]>([])
        let sockets = StreamFakeSockets { _ in
            StreamFakeSocket(inbox: [streamText(#"{"type":"error","message":"no live STT for the configured provider"}"#)])
        }
        let server = recognizer(sockets: sockets, upload: { wav in
            uploads.withLock { $0.append(wav) }
            return "uploaded"
        })
        let first = try await server.begin(sampleRate: 16000)
        await first.append(Data(count: 10))
        #expect(try await first.finish() == "uploaded")
        let wav = try #require(uploads.withLock { $0.first })
        #expect(wav.count == 44 + 10)
        #expect(wav.prefix(4) == Data("RIFF".utf8))

        let second = try await server.begin(sampleRate: 16000)
        await second.append(Data(count: 4))
        #expect(try await second.finish() == "uploaded")
        #expect(sockets.sockets.count == 1)
    }

    @Test func refusedSocketFallsBackToUpload() async throws {
        let sockets = StreamFakeSockets { _ in StreamFakeSocket(sendFailure: VoiceSocketError.refused) }
        let server = recognizer(sockets: sockets)
        let utterance = try await server.begin(sampleRate: 16000)
        await utterance.append(Data(count: 8))
        #expect(try await utterance.finish() == "uploaded")
        _ = try await server.begin(sampleRate: 16000)
        #expect(sockets.sockets.count == 1)
    }

    @Test func missingFinalAfterTheWaitUploads() async throws {
        let sockets = StreamFakeSockets { _ in StreamFakeSocket() }
        let utterance = try await recognizer(sockets: sockets, sleep: streamInstant).begin(sampleRate: 16000)
        await utterance.append(Data(count: 8))
        #expect(try await utterance.finish() == "uploaded")
    }

    @Test func uploadWithoutAudioIsEmpty() async throws {
        let sockets = StreamFakeSockets { _ in StreamFakeSocket() }
        let utterance = try await recognizer(sockets: sockets, sleep: streamInstant).begin(sampleRate: 16000)
        #expect(try await utterance.finish().isEmpty)
    }

    @Test func unavailableUploadBecomesDictationError() async throws {
        let sockets = StreamFakeSockets { _ in StreamFakeSocket() }
        let server = recognizer(sockets: sockets, sleep: streamInstant, upload: { _ in
            throw DashboardError.transcriptionUnavailable("no stt")
        })
        let utterance = try await server.begin(sampleRate: 16000)
        await utterance.append(Data(count: 8))
        do {
            _ = try await utterance.finish()
            Issue.record("expected an error")
        } catch DictationError.transcriptionUnavailable(let message) {
            #expect(message == "no stt")
        }
    }

    @Test func keptAudioIsCapped() async throws {
        let uploads = Mutex<Int>(0)
        let sockets = StreamFakeSockets { _ in StreamFakeSocket() }
        let server = ServerRecognizer(
            service: StreamFakeService(),
            sockets: sockets,
            profile: nil,
            upload: { wav in
                uploads.withLock { $0 = wav.count }
                return "ok"
            },
            sleep: streamInstant
        )
        let utterance = try await server.begin(sampleRate: 8000)
        for _ in 0..<70 { await utterance.append(Data(count: 16000)) }
        _ = try await utterance.finish()
        let uploaded: Int = uploads.withLock { $0 }
        let expected: Int = 44 + 960_000
        #expect(uploaded == expected)
    }

    // MARK: Fallback

    @Test func fallbackTakesOverAndReplaysTheUtterance() async throws {
        let primary = StreamFakeRecognizer(finish: .failure(DictationError.transcriptionUnavailable("x")))
        let fallback = StreamFakeRecognizer(finish: .success("from fallback"))
        let switched = Mutex(0)
        let recognizer = FallbackRecognizer(primary: primary, fallback: fallback, onFallback: { switched.withLock { $0 += 1 } })
        let utterance = try await recognizer.begin(sampleRate: 16000)
        await utterance.append(Data([1, 2, 3, 4]))
        await utterance.append(Data([5, 6]))
        #expect(try await utterance.finish() == "from fallback")
        #expect(fallback.fed == Data([1, 2, 3, 4, 5, 6]))
        #expect(switched.withLock { $0 } == 1)

        _ = try await recognizer.begin(sampleRate: 16000)
        #expect(primary.begun == 1)
        #expect(fallback.begun == 2)
        #expect(switched.withLock { $0 } == 1)
    }

    @Test func beginFailureSwitchesToTheFallback() async throws {
        let primary = StreamFakeRecognizer(beginError: DictationError.transcriptionUnavailable("not ready"))
        let fallback = StreamFakeRecognizer(finish: .success("ok"))
        let switched = Mutex(0)
        let recognizer = FallbackRecognizer(primary: primary, fallback: fallback, onFallback: { switched.withLock { $0 += 1 } })
        let utterance = try await recognizer.begin(sampleRate: 16000)
        #expect(try await utterance.finish() == "ok")
        #expect(switched.withLock { $0 } == 1)
    }

    @Test func otherPrimaryFailuresAreNotSwallowed() async throws {
        let primary = StreamFakeRecognizer(finish: .failure(DictationError.failed("boom")))
        let recognizer = FallbackRecognizer(primary: primary, fallback: StreamFakeRecognizer())
        let utterance = try await recognizer.begin(sampleRate: 16000)
        await #expect(throws: DictationError.self) { try await utterance.finish() }
    }
}
