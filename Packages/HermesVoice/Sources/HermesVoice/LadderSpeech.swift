import Foundation
import Synchronization

/// Tries speech sources in order. A rung that fails before any audio is replaced by the next one, which is fed the text
/// spoken so far; a rung that fails after audio ends the reply. Two sessions in a row that ended on the same lower rung
/// make the ladder start there from then on.
public final class LadderSpeech: VoiceSpeaking {
    private struct State {
        var startRung = 0
        var lowerRung = 0
        var lowerStreak = 0
    }

    private let rungs: [any VoiceSpeaking]
    private let stickyAfter: Int
    private let onStickyFallback: @Sendable () -> Void
    private let state = Mutex(State())

    public init(
        rungs: [any VoiceSpeaking],
        tuning: VoiceTuning = .standard,
        onStickyFallback: @escaping @Sendable () -> Void = {}
    ) {
        self.rungs = rungs
        stickyAfter = tuning.ladderStickyAfter
        self.onStickyFallback = onStickyFallback
    }

    public func prepare() async {
        for rung in rungs { await rung.prepare() }
    }

    public func begin() async -> any VoiceSpeechSession {
        let start = state.withLock { $0.startRung }
        let session = LadderSpeechSession(rungs: rungs, startRung: start) { [self] rung in
            sessionEnded(onRung: rung, startedAt: start)
        }
        await session.open()
        return session
    }

    /// Counts sessions that reached the end of the reply only after falling to a lower rung.
    private func sessionEnded(onRung rung: Int, startedAt start: Int) {
        let becameSticky = state.withLock { state -> Bool in
            guard rung > start else {
                state.lowerStreak = 0
                return false
            }
            state.lowerStreak = state.lowerRung == rung ? state.lowerStreak + 1 : 1
            state.lowerRung = rung
            guard state.lowerStreak >= stickyAfter, state.startRung < rung else { return false }
            state.startRung = rung
            return true
        }
        if becameSticky { onStickyFallback() }
    }
}

/// Records everything fed to the reply so it can be replayed into the next rung.
actor LadderSpeechSession: VoiceSpeechSession {
    private let rungs: [any VoiceSpeaking]
    private let onEnded: @Sendable (Int) -> Void
    private var rungIndex: Int
    private var current: (any VoiceSpeechSession)?
    private var recorded: [String] = []
    private var sent = 0
    private var finishRequested = false
    private var finishSent = false
    private var draining = false
    private var stopped = false
    private var pump: Task<Void, Never>?
    nonisolated private let stream: AsyncStream<VoiceSpeechEvent>
    nonisolated private let continuation: AsyncStream<VoiceSpeechEvent>.Continuation

    init(rungs: [any VoiceSpeaking], startRung: Int, onEnded: @escaping @Sendable (Int) -> Void) {
        self.rungs = rungs
        self.onEnded = onEnded
        rungIndex = startRung
        let channel = AsyncStream<VoiceSpeechEvent>.makeStream()
        stream = channel.stream
        continuation = channel.continuation
    }

    nonisolated func output() -> AsyncStream<VoiceSpeechEvent> { stream }

    func open() async {
        guard rungs.indices.contains(rungIndex) else {
            continuation.yield(.failed(beforeAudio: true))
            continuation.finish()
            return
        }
        current = await rungs[rungIndex].begin()
        pump = Task { [self] in await run() }
    }

    func append(_ text: String) async {
        guard !stopped, !text.isEmpty else { return }
        recorded.append(text)
        await drain()
    }

    func finish() async {
        guard !stopped else { return }
        finishRequested = true
        await drain()
    }

    func stop() async {
        guard !stopped else { return }
        stopped = true
        pump?.cancel()
        await current?.stop()
        continuation.finish()
    }

    /// Sends recorded text (and `finish`) the current rung hasn't received. One drainer at a time, re-reading state
    /// after every suspension so text arriving meanwhile, or a rung switch, is handled in order.
    private func drain() async {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while !stopped, let session = current {
            if sent < recorded.count {
                let text = recorded[sent]
                sent += 1
                await session.append(text)
            } else if finishRequested, !finishSent {
                finishSent = true
                await session.finish()
            } else {
                return
            }
        }
    }

    private func run() async {
        var session = current
        while let active = session {
            var failedBeforeAudio = false
            for await event in active.output() {
                switch event {
                case .audio:
                    continuation.yield(event)
                case .finished:
                    complete(.finished)
                    return
                case .failed(let beforeAudio):
                    if beforeAudio {
                        failedBeforeAudio = true
                    } else {
                        complete(.finished)
                        return
                    }
                }
                if failedBeforeAudio { break }
            }
            guard failedBeforeAudio, !stopped else { return }
            session = await advance()
        }
        guard !stopped else { return }
        continuation.yield(.failed(beforeAudio: true))
        continuation.finish()
    }

    private func complete(_ event: VoiceSpeechEvent) {
        onEnded(rungIndex)
        continuation.yield(event)
        continuation.finish()
    }

    /// Opens the next rung and replays the recorded reply into it.
    private func advance() async -> (any VoiceSpeechSession)? {
        let next = rungIndex + 1
        guard rungs.indices.contains(next) else { return nil }
        let old = current
        let session = await rungs[next].begin()
        guard !stopped else {
            await session.stop()
            return nil
        }
        rungIndex = next
        current = session
        sent = 0
        finishSent = false
        await old?.stop()
        await drain()
        return session
    }
}
