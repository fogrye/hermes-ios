import Foundation
import HermesCore
import HermesMedia
import Synchronization
import Testing
@testable import Hermes

/// Counts transcription calls; call `n` waits at `results[n].gate` and then returns `results[n].text`.
private final class GatedTranscriber: SpeechTranscribing {
    private let results: [(gate: AsyncGate, text: String)]
    private let count = Mutex(0)

    init(results: [(AsyncGate, String)]) {
        self.results = results.map { (gate: $0.0, text: $0.1) }
    }

    var calls: Int { count.withLock { $0 } }

    func transcribe(_ audio: RecordedAudio) async throws -> String {
        let index = count.withLock { value -> Int in
            defer { value += 1 }
            return value
        }
        await results[index].gate.wait()
        return results[index].text
    }
}

@MainActor
private final class HapticLog {
    var events: [String] = []

    var haptics: ComposerHaptics {
        ComposerHaptics(
            send: { self.events.append("send") }, recordStart: { self.events.append("recordStart") },
            recordStop: { self.events.append("recordStop") }, success: { self.events.append("success") },
            warning: { self.events.append("warning") }, selection: { self.events.append("selection") }
        )
    }
}

@MainActor
@Suite("ComposerViewModel")
struct ComposerViewModelTests {
    private let recorder = FakeVoiceRecorder()

    private func make(
        transcriber: any SpeechTranscribing = FakeTranscriber(result: .success("hello world")),
        haptics: ComposerHaptics = .none,
        seed: Int = 3
    ) -> ComposerViewModel {
        let recorder = recorder
        return ComposerViewModel(makeRecorder: { recorder }, makeTranscriber: { transcriber }, haptics: haptics, placeholderSeed: seed)
    }

    // MARK: Placeholder & primary action

    @Test("placeholders come from the right list, stay stable and switch to follow-ups")
    func placeholders() {
        let composer = make(seed: 4)
        let first = composer.placeholder
        #expect(ComposerViewModel.newChatPlaceholders.contains(first))
        #expect(composer.placeholder == first)
        composer.draft = "typing does not reshuffle"
        #expect(composer.placeholder == first)

        composer.hasConversation = true
        let followUp = composer.placeholder
        #expect(ComposerViewModel.followUpPlaceholders.contains(followUp))
        #expect(composer.placeholder == followUp)

        composer.isReconnecting = true
        #expect(composer.placeholder == "Reconnecting to Hermes…")
        composer.isReconnecting = false
        #expect(composer.placeholder == followUp)
    }

    @Test("different seeds pick different placeholders")
    func placeholderSeeds() {
        let picks = Set((0..<ComposerViewModel.newChatPlaceholders.count).map { make(seed: $0).placeholder })
        #expect(picks.count == ComposerViewModel.newChatPlaceholders.count)
    }

    @Test("primary action: dictate when idle and empty, send with content, stop while running and empty")
    func primaryActionMatrix() {
        let composer = make()
        #expect(composer.primaryAction == .dictate)

        composer.draft = "  \n"
        #expect(composer.primaryAction == .dictate, "whitespace is not content")

        composer.draft = "hi"
        #expect(composer.primaryAction == .send)
        composer.isTurnRunning = true
        #expect(composer.primaryAction == .send, "typing while a turn runs queues a message")

        composer.draft = ""
        #expect(composer.primaryAction == .stop)

        composer.add(Fixture.image())
        #expect(composer.primaryAction == .send, "an attachment alone is sendable")
        composer.isTurnRunning = false
        #expect(composer.isSendEnabled)
    }

    @Test("typing notifies readers of the primary action only when text appears or vanishes, never per keystroke")
    func typingDoesNotInvalidatePrimaryAction() {
        let composer = make()
        let changes = Mutex(0)
        func observe() {
            withObservationTracking { _ = composer.primaryAction } onChange: { changes.withLock { $0 += 1 } }
        }

        observe()
        composer.draft = "h"
        #expect(changes.withLock { $0 } == 1, "the first character flips dictate → send")

        observe()
        composer.draft = "he"
        composer.draft = "hel"
        composer.draft = "hell"
        #expect(changes.withLock { $0 } == 1, "further keystrokes leave the primary action's readers alone")

        composer.draft = ""
        #expect(changes.withLock { $0 } == 2, "clearing the text flips send → dictate")
    }

    @Test("a tap right after a tap on the primary button is a burst: what replaces Send, and Stop, ignores it")
    func burstTapsOnThePrimaryButton() {
        let composer = make()
        let start: TimeInterval = 1_000  // seconds since boot, the clock of `UITouch.timestamp`
        #expect(!composer.registerPrimaryTap(at: start), "no tap before it: the first tap on the microphone is a real one")

        #expect(composer.registerPrimaryTap(at: start + 0.1), "a double tap")
        #expect(composer.registerPrimaryTap(at: start + ComposerViewModel.burstWindow - 0.01), "a slower third tap")
        #expect(composer.registerPrimaryTap(at: start + 0.45), "each tap extends the burst: this one is 0.06 s after the one before")
        #expect(!composer.registerPrimaryTap(at: start + 0.45 + ComposerViewModel.burstWindow + 0.01), "a deliberate tap later")
        #expect(!composer.registerPrimaryTap(at: start + 5))

        #expect(!composer.registerPrimaryTap(at: start + 10), "every burst starts its own window")
        #expect(composer.registerPrimaryTap(at: start + 10.2))
    }

    @Test("a busy main thread does not turn a burst into slow taps: the window runs between the touches, not between the actions")
    func burstTapsHandledLate() {
        let composer = make()
        let clock = TouchClock()
        let start: TimeInterval = 1_000
        // The finger of the tap on Send went down at `start`; its action ran at once and the redraw it caused kept the main
        // thread busy for most of a second: the next two taps of the burst (0.1 s and 0.2 s after the first) are handled only
        // then, one after the other.
        clock.began(at: start)
        #expect(!composer.registerPrimaryTap(at: clock.touchTime(handledAt: start)))
        clock.began(at: start + 0.1)
        #expect(composer.registerPrimaryTap(at: clock.touchTime(handledAt: start + 0.8)), "0.1 s after the touch, handled 0.8 s later")
        clock.began(at: start + 0.2)
        #expect(composer.registerPrimaryTap(at: clock.touchTime(handledAt: start + 0.8)))

        // The same moments of handling without the touches' own times are what the burst window used to measure.
        clock.began(at: start + 5)
        #expect(!composer.registerPrimaryTap(at: clock.touchTime(handledAt: start + 5.5)), "a tap 4.8 s after the burst is deliberate")
    }

    @Test("an action that is not a touch is timed by when it runs, and a touch is taken for one action only")
    func touchClockFallsBackToHandlingTime() {
        let clock = TouchClock()
        #expect(clock.touchTime(handledAt: 50) == 50, "VoiceOver's activation: no finger went down")

        clock.began(at: 100)
        #expect(clock.touchTime(handledAt: 100.6) == 100)
        #expect(clock.touchTime(handledAt: 100.7) == 100.7, "the touch was taken by the action before")

        clock.began(at: 200)
        #expect(clock.touchTime(handledAt: 200 + TouchClock.maxLag + 1) == 200 + TouchClock.maxLag + 1, "too old to be this action's")
        clock.began(at: 300)
        #expect(clock.touchTime(handledAt: 299.9) == 299.9, "never later than the moment of handling")
    }

    // MARK: Attachments

    @Test("attachments load in the background, then become part of the sendable content")
    func attachmentLoading() async {
        let composer = make()
        let image = Fixture.image()
        composer.attach { image }
        #expect(composer.loadingAttachmentCount == 1)
        #expect(composer.primaryAction == .send)
        #expect(!composer.isSendEnabled, "send waits for the attachment")

        #expect(await eventually { composer.attachments.count == 1 })
        #expect(composer.loadingAttachmentCount == 0)
        #expect(composer.isSendEnabled)

        composer.removeAttachment(id: image.id)
        #expect(composer.attachments.isEmpty)
    }

    private struct LoadFailure: LocalizedError {
        var errorDescription: String? { "That file is too large." }
    }

    @Test("a failing attachment load reports a user-facing error and adds nothing")
    func attachmentFailure() async {
        let composer = make()
        composer.attach { throw LoadFailure() }
        #expect(await eventually { composer.loadingAttachmentCount == 0 })
        #expect(composer.attachmentError == "That file is too large.")
        #expect(composer.attachments.isEmpty)
    }

    @Test("taking the content trims the text and clears the composer; restoring brings it back in front of new typing")
    func takeAndRestore() {
        let composer = make()
        let file = Fixture.file()
        composer.draft = "  hello \n"
        composer.add(file)

        let content = composer.takeContent()
        #expect(content?.text == "hello")
        #expect(content?.attachments.map(\.id) == [file.id])
        #expect(composer.draft.isEmpty && composer.attachments.isEmpty)
        #expect(composer.takeContent() == nil)

        composer.draft = "next thought"
        composer.restore(text: "hello", attachments: [file])
        #expect(composer.draft == "hello\nnext thought")
        #expect(composer.attachments.map(\.id) == [file.id])
    }

    // MARK: Dictation

    @Test("dictation records, transcribes, appends the text to the draft and never sends")
    func dictationHappyPath() async {
        let log = HapticLog()
        let composer = make(haptics: log.haptics)
        composer.draft = "Please"

        composer.startDictation()
        #expect(composer.dictationState == .recording)
        #expect(await eventually { recorder.isRecording })
        recorder.levels.input = 0.4
        recorder.elapsed = 3
        #expect(composer.recordingLevels === recorder.levels && composer.elapsed == 3)

        composer.finishDictation()
        #expect(composer.dictationState == .transcribing)
        #expect(await eventually { composer.dictationState == .idle })

        #expect(composer.draft == "Please hello world")
        #expect(composer.insertionCount == 1)
        #expect(composer.notice == nil)
        #expect(log.events == ["recordStart", "recordStop", "success"])
    }

    @Test("dictation into an empty draft inserts the bare transcript")
    func dictationIntoEmptyDraft() async {
        let composer = make()
        composer.startDictation()
        composer.finishDictation()
        #expect(await eventually { composer.dictationState == .idle })
        #expect(composer.draft == "hello world")
    }

    @Test("a denied microphone permission explains itself and offers Settings")
    func permissionDenied() async {
        recorder.startError = .microphonePermissionDenied
        let composer = make()
        composer.startDictation()
        #expect(await eventually { composer.dictationState == .idle })
        #expect(composer.notice?.message == "Microphone permission was denied.")
        #expect(composer.notice?.offersSettings == true)
        #expect(composer.recorder == nil)
    }

    @Test("a silent recording reports 'No speech detected', whether the recorder or the engine says so")
    func noSpeech() async {
        let fromRecorder = make()
        recorder.stopResult = .failure(.noSpeechDetected)
        fromRecorder.startDictation()
        fromRecorder.finishDictation()
        #expect(await eventually { fromRecorder.dictationState == .idle })
        #expect(fromRecorder.notice?.message == "No speech detected. Try recording again.")

        let recorder2 = FakeVoiceRecorder()
        let fromEngine = ComposerViewModel(
            makeRecorder: { recorder2 }, makeTranscriber: { FakeTranscriber(result: .success("   ")) }
        )
        fromEngine.startDictation()
        fromEngine.finishDictation()
        #expect(await eventually { fromEngine.dictationState == .idle })
        #expect(fromEngine.notice?.message == "No speech detected. Try recording again.")
        #expect(fromEngine.draft.isEmpty)
    }

    @Test("an unavailable or failing engine says so and keeps the draft untouched")
    func transcriptionErrors() async {
        let unavailable = make(transcriber: FakeTranscriber(result: .failure(.transcriptionUnavailable("no model"))))
        unavailable.draft = "keep"
        unavailable.startDictation()
        unavailable.finishDictation()
        #expect(await eventually { unavailable.dictationState == .idle })
        #expect(unavailable.notice?.message == "Voice transcription is unavailable. Try the other dictation engine in Settings.")
        #expect(unavailable.draft == "keep")

        let recorder2 = FakeVoiceRecorder()
        let failing = ComposerViewModel(
            makeRecorder: { recorder2 }, makeTranscriber: { FakeTranscriber(result: .failure(.failed("boom"))) }
        )
        failing.startDictation()
        failing.finishDictation()
        #expect(await eventually { failing.dictationState == .idle })
        #expect(failing.notice?.message == "Voice transcription failed. Try recording again.")
    }

    @Test("cancelling a recording discards it")
    func cancelRecording() async {
        let composer = make()
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })

        composer.cancelDictation()
        #expect(composer.dictationState == .idle)
        #expect(recorder.cancelCount == 1)
        #expect(!recorder.isRecording)
        #expect(composer.draft.isEmpty)
    }

    @Test("the bar that is fading out after dictation keeps reading the recording's levels, not a blank object")
    func levelsOutliveTheRecorder() async {
        let composer = make()
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })
        composer.cancelDictation()
        #expect(composer.recorder == nil)
        #expect(composer.recordingLevels === recorder.levels)
    }

    @Test("cancelling during transcription drops the late result")
    func cancelTranscription() async {
        let late = AsyncGate()
        let fresh = AsyncGate()
        let transcriber = GatedTranscriber(results: [(late, "late words"), (fresh, "fresh words")])
        let composer = make(transcriber: transcriber)
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })
        composer.finishDictation()
        #expect(await eventually { transcriber.calls == 1 })
        composer.cancelDictation()
        #expect(composer.dictationState == .idle)

        // A second dictation runs while the cancelled one is still pending. The gates open in order, and the main actor
        // resumes the two transcriptions in that order: once the fresh words landed, the late ones were already dropped.
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })
        composer.finishDictation()
        #expect(await eventually { transcriber.calls == 2 })
        late.open()
        fresh.open()

        #expect(await eventually { composer.draft == "fresh words" })
        #expect(composer.insertionCount == 1, "a cancelled transcription must not insert text")
    }

    @Test("the other engine taking over is explained once, after the text landed")
    func fallbackIsExplainedOnce() async {
        let fallback = FallbackSpeechTranscriber(
            primary: FakeTranscriber(result: .failure(.transcriptionUnavailable("no stt"))),
            fallback: FakeTranscriber(result: .success("from the other engine"))
        )
        let composer = make(transcriber: fallback)
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })
        composer.finishDictation()
        #expect(await eventually { composer.draft == "from the other engine" && composer.dictationState == .idle })
        #expect(composer.notice?.isInfo == true)
        #expect(composer.notice?.message.contains("other one") == true)

        composer.notice = nil
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })
        composer.finishDictation()
        #expect(await eventually { composer.insertionCount == 2 && composer.dictationState == .idle })
        #expect(composer.notice == nil, "the heads-up is shown once per chat")
    }

    @Test("a working primary engine says nothing")
    func noFallbackNoNotice() async {
        let composer = make(transcriber: FallbackSpeechTranscriber(
            primary: FakeTranscriber(result: .success("primary words")), fallback: FakeTranscriber(result: .success("unused"))
        ))
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })
        composer.finishDictation()
        #expect(await eventually { composer.draft == "primary words" && composer.dictationState == .idle })
        #expect(composer.notice == nil)
    }

    @Test("attachments are decoded off the main actor")
    func attachmentsLoadOffMain() async {
        let composer = make()
        let ranOnMain = Mutex<Bool?>(nil)
        composer.attach {
            ranOnMain.withLock { $0 = Thread.isMainThread }
            return Fixture.image()
        }
        #expect(await eventually { composer.attachments.count == 1 })
        #expect(ranOnMain.withLock { $0 } == false)
    }

    @Test("the recorder stopping on its own (time limit) moves on to transcription")
    func recorderTimeLimit() async {
        let composer = make()
        composer.startDictation()
        #expect(await eventually { recorder.isRecording })
        composer.recorderStopped()
        #expect(composer.dictationState == .recording, "still recording: nothing to do")

        recorder.isRecording = false
        composer.recorderStopped()
        #expect(await eventually { composer.dictationState == .idle })
        #expect(composer.draft == "hello world")
    }

    @Test("a second dictation can start after an error")
    func dictationRecovers() async {
        recorder.startError = .noMicrophone
        let composer = make()
        composer.startDictation()
        #expect(await eventually { composer.dictationState == .idle })
        #expect(composer.notice?.message == "No microphone is available.")

        recorder.startError = nil
        composer.startDictation()
        #expect(composer.notice == nil)
        #expect(composer.dictationState == .recording)
        #expect(await eventually { recorder.isRecording })
    }
}
