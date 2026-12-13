import Foundation
import Synchronization
import Testing
@testable import HermesVoice

/// A speaker rung with scripted behaviour that records what it was fed.
final class StreamFakeRung: VoiceSpeaking {
    enum Behavior: Sendable {
        case speak
        case failOnFirstText(beforeAudio: Bool)
    }

    private struct State {
        var begun = 0
        var appended: [String] = []
        var finished = 0
    }

    private let behavior: Behavior
    private let state = Mutex(State())

    init(_ behavior: Behavior) { self.behavior = behavior }

    var begun: Int { state.withLock { $0.begun } }
    var appended: [String] { state.withLock { $0.appended } }
    var finished: Int { state.withLock { $0.finished } }

    func prepare() async {}

    func begin() async -> any VoiceSpeechSession {
        state.withLock { $0.begun += 1 }
        return StreamFakeRungSession(behavior: behavior, owner: self)
    }

    fileprivate func record(text: String) -> Int {
        state.withLock {
            $0.appended.append(text)
            return $0.appended.count
        }
    }

    fileprivate func recordFinish() { state.withLock { $0.finished += 1 } }
}

private final class StreamFakeRungSession: VoiceSpeechSession {
    private let behavior: StreamFakeRung.Behavior
    private let owner: StreamFakeRung
    private let stream: AsyncStream<VoiceSpeechEvent>
    private let continuation: AsyncStream<VoiceSpeechEvent>.Continuation
    private let ended = Mutex(false)
    private let appends = Mutex(0)

    init(behavior: StreamFakeRung.Behavior, owner: StreamFakeRung) {
        self.behavior = behavior
        self.owner = owner
        let channel = AsyncStream<VoiceSpeechEvent>.makeStream()
        stream = channel.stream
        continuation = channel.continuation
    }

    func output() -> AsyncStream<VoiceSpeechEvent> { stream }

    func append(_ text: String) async {
        _ = owner.record(text: text)
        let count = appends.withLock { $0 += 1; return $0 }
        if case .failOnFirstText(let beforeAudio) = behavior, count == 1 {
            if !beforeAudio { continuation.yield(.audio(pcm: Data(count: 2), sampleRate: 24000)) }
            continuation.yield(.failed(beforeAudio: beforeAudio))
            continuation.finish()
        }
    }

    func finish() async {
        owner.recordFinish()
        if case .speak = behavior {
            continuation.yield(.audio(pcm: Data(count: 4), sampleRate: 24000))
            continuation.yield(.finished)
            continuation.finish()
        }
    }

    func stop() async { continuation.finish() }
}

struct LadderSpeechTests {
    private func run(_ ladder: LadderSpeech, text: [String]) async -> [String] {
        let session = await ladder.begin()
        for chunk in text { await session.append(chunk) }
        await session.finish()
        return await streamCollect(session)
    }

    @Test func failureBeforeAudioReplaysIntoNextRung() async {
        let first = StreamFakeRung(.failOnFirstText(beforeAudio: true))
        let second = StreamFakeRung(.speak)
        let events = await run(LadderSpeech(rungs: [first, second]), text: ["One. ", "Two."])
        #expect(events == ["audio:4@24000", "finished"])
        #expect(second.appended == ["One. ", "Two."])
        #expect(second.finished == 1)
    }

    @Test func failureAfterAudioEndsTheReplyWithoutRestart() async {
        let first = StreamFakeRung(.failOnFirstText(beforeAudio: false))
        let second = StreamFakeRung(.speak)
        let events = await run(LadderSpeech(rungs: [first, second]), text: ["One. "])
        #expect(events == ["audio:2@24000", "finished"])
        #expect(second.begun == 0)
    }

    @Test func lastRungFailingEmitsFailure() async {
        let rungs = [StreamFakeRung(.failOnFirstText(beforeAudio: true)), StreamFakeRung(.failOnFirstText(beforeAudio: true))]
        #expect(await run(LadderSpeech(rungs: rungs), text: ["One. "]) == ["failed:true"])
    }

    @Test func lowerRungBecomesStickyAfterTwoSessions() async {
        let first = StreamFakeRung(.failOnFirstText(beforeAudio: true))
        let second = StreamFakeRung(.speak)
        let notices = Mutex(0)
        let ladder = LadderSpeech(rungs: [first, second], onStickyFallback: { notices.withLock { $0 += 1 } })
        _ = await run(ladder, text: ["a"])
        #expect(notices.withLock { $0 } == 0)
        _ = await run(ladder, text: ["b"])
        #expect(notices.withLock { $0 } == 1)
        #expect(first.begun == 2)
        let events = await run(ladder, text: ["c"])
        #expect(events == ["audio:4@24000", "finished"])
        #expect(first.begun == 2)
        #expect(notices.withLock { $0 } == 1)
    }
}
