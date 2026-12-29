import Foundation
import HermesCore
import HermesMedia
import Observation
import Synchronization

/// Haptic feedback hooks, injected so the view model stays testable and free of UIKit.
struct ComposerHaptics {
    var send: () -> Void = {}
    var recordStart: () -> Void = {}
    var recordStop: () -> Void = {}
    var success: () -> Void = {}
    var warning: () -> Void = {}
    var selection: () -> Void = {}

    static let none = Self()
}

/// What the user sees when dictation fails.
struct DictationNotice: Equatable, Identifiable {
    let id = UUID()
    var message: String
    /// Show an "Open Settings" action (microphone permission denied).
    var offersSettings: Bool = false
    /// A heads-up rather than a problem (calmer icon).
    var isInfo: Bool = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }

    init(message: String, offersSettings: Bool = false, isInfo: Bool = false) {
        self.message = message
        self.offersSettings = offersSettings
        self.isInfo = isInfo
    }

    init(_ error: DictationError) {
        switch error {
        case .microphonePermissionDenied:
            self.init(message: "Microphone permission was denied.", offersSettings: true)
        case .noMicrophone:
            self.init(message: "No microphone is available.")
        case .noSpeechDetected:
            self.init(message: "No speech detected. Try recording again.")
        case .transcriptionUnavailable:
            self.init(message: "Voice transcription is unavailable. Try the other dictation engine in Settings.")
        case .failed:
            self.init(message: "Voice transcription failed. Try recording again.")
        }
    }
}

/// Draft text, attachments and the push-to-talk dictation state machine of one chat's composer.
@Observable
final class ComposerViewModel {
    enum PrimaryAction: Equatable {
        case send
        case stop
        case dictate
    }

    enum DictationState: Equatable {
        case idle
        case recording
        case transcribing
    }

    static let newChatPlaceholders = [
        "What are we building?", "Give Hermes a task", "What's on your mind?", "Describe what you need",
        "What should we tackle?", "Ask anything", "Start with a goal",
    ]

    static let followUpPlaceholders = [
        "Send a follow-up", "Add more context", "Refine the request", "What's next?",
        "Keep it going", "Push it further", "Adjust or continue",
    ]

    static let reconnectingPlaceholder = "Reconnecting to Hermes…"
    static let clarifyPlaceholder = "Or answer in your own words"

    // MARK: State

    /// The typed text. Tracked by hand so that typing (every keystroke) only notifies readers of `draft` itself; views
    /// that merely need to know whether there is text read `hasDraftText`, which flips only when text appears or vanishes.
    var draft: String {
        get {
            access(keyPath: \.draft)
            return storedDraft
        }
        set {
            withMutation(keyPath: \.draft) { storedDraft = newValue }
            let hasText = newValue.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
            if hasText != hasDraftText { hasDraftText = hasText }
            let isCommand = hasText && Self.isCommand(newValue)
            if isCommand != draftIsCommand { draftIsCommand = isCommand }
            suggestions?.draftChanged(newValue)
        }
    }
    @ObservationIgnored private var storedDraft = ""
    private(set) var hasDraftText = false
    /// The draft is a typed slash command (flips only when that changes, like `hasDraftText`).
    private(set) var draftIsCommand = false
    private(set) var attachments: [PendingAttachment] = []
    /// Attachments still being decoded/downscaled (shown as placeholder chips).
    private(set) var loadingAttachmentCount = 0
    private(set) var dictationState: DictationState = .idle
    /// The chat's model, reasoning level and speed (the pills above the input and their picker); `nil` in previews.
    @ObservationIgnored var modelControls: ModelControls?
    /// This chat's voice conversation (the waveform button and the voice bar); `nil` in previews.
    @ObservationIgnored var voice: VoiceChatController?
    /// Incremented every time a transcript lands in the draft (the view restores keyboard focus).
    private(set) var insertionCount = 0
    /// Bumped by `/model`: the composer opens its model picker.
    private(set) var modelPickerRequests = 0
    /// The suggestion list above the field (slash commands and `@` references); `nil` in previews.
    @ObservationIgnored var suggestions: ComposerSuggestionsModel?
    var notice: DictationNotice?
    var attachmentError: String?

    /// Mirrored from the chat: a turn is streaming.
    var isTurnRunning = false
    /// Mirrored from the chat, set only when it flips: an approval or a clarify question waits for the reader (the header says
    /// "waiting for you"); `isAwaitingClarify` is the question alone (the field offers "Or answer in your own words").
    var isAwaitingRequest = false
    var isAwaitingClarify = false
    /// Mirrored from the chat: when the running turn began (`ChatTranscript.turnStartedAt`: the gateway's start, else the
    /// message's time, else the first event). The chat header's "working 0:24" counts from it, so it never restarts when the
    /// chat is opened again.
    var turnStartedAt: Date?
    /// Mirrored from the chat: the gateway socket is down.
    var isReconnecting = false
    /// Mirrored from the chat: the transcript already holds a user message.
    var hasConversation = false
    /// Mirrored from the composer view: the text view has the keyboard. The chat's chrome reads it (a phone on its side
    /// gives the bar up while the reader types, see `HidesBarWhileTyping`).
    var isFieldFocused = false

    private(set) var recorder: (any VoiceRecording)?

    @ObservationIgnored private let makeRecorder: () -> any VoiceRecording
    @ObservationIgnored private let makeTranscriber: () -> any SpeechTranscribing
    @ObservationIgnored let haptics: ComposerHaptics
    @ObservationIgnored private let newChatPlaceholder: String
    @ObservationIgnored private let followUpPlaceholder: String
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var transcribeTask: Task<Void, Never>?
    /// Bumped on every start/cancel so late async results of an abandoned recording are dropped.
    @ObservationIgnored private var generation = 0
    /// The "your engine was unavailable" heads-up is shown once per chat.
    @ObservationIgnored private var hasExplainedFallback = false

    init(
        makeRecorder: @escaping () -> any VoiceRecording,
        makeTranscriber: @escaping () -> any SpeechTranscribing,
        haptics: ComposerHaptics = .none,
        placeholderSeed: Int = .random(in: 0..<10_000)
    ) {
        self.makeRecorder = makeRecorder
        self.makeTranscriber = makeTranscriber
        self.haptics = haptics
        newChatPlaceholder = Self.newChatPlaceholders[placeholderSeed % Self.newChatPlaceholders.count]
        followUpPlaceholder = Self.followUpPlaceholders[placeholderSeed % Self.followUpPlaceholders.count]
    }

    // MARK: Derived state

    /// Stable per chat: the two candidates are chosen once at init.
    var placeholder: String {
        if isReconnecting { return Self.reconnectingPlaceholder }
        if isAwaitingClarify { return Self.clarifyPlaceholder }
        if isTurnRunning { return "Steer Hermes" }
        return hasConversation ? followUpPlaceholder : newChatPlaceholder
    }

    var hasContent: Bool {
        hasDraftText || !attachments.isEmpty
    }

    var primaryAction: PrimaryAction {
        if hasContent || loadingAttachmentCount > 0 { return .send }
        return isTurnRunning ? .stop : .dictate
    }

    /// Send needs content and no attachment still loading.
    var isSendEnabled: Bool { hasContent && loadingAttachmentCount == 0 }

    // MARK: Burst taps

    /// A tap this soon after the previous tap on the primary button is the same burst, not a new decision. Measured between
    /// the touches themselves (`TouchClock`), never between the moments their actions run: the first tap's redraw keeps the main
    /// thread busy, so the actions of the next taps of a burst run late, and together.
    nonisolated static let burstWindow: TimeInterval = 0.4
    @ObservationIgnored private var lastPrimaryTapAt: TimeInterval?

    /// The primary button was tapped, the finger going down at `time` (seconds since boot). Returns whether the tap is the tail
    /// of a burst (a double tap, a triple tap): a tap within `burstWindow` of the one before it, which may itself have been
    /// one. The control that replaces Send under the finger (the microphone until the server announces the turn, then Stop) and
    /// Stop (the microphone again once the turn ends) ignore such a tap: it would start a recording and its permission prompt,
    /// or stop the turn the first tap started. Send itself acts on every tap (an empty field disables it).
    @discardableResult
    func registerPrimaryTap(at time: TimeInterval) -> Bool {
        defer { lastPrimaryTapAt = time }
        guard let last = lastPrimaryTapAt else { return false }
        return time - last < Self.burstWindow
    }

    /// "Add to queue" needs a message: a typed slash command runs at once and cannot wait in the queue.
    var canQueue: Bool { isSendEnabled && !(attachments.isEmpty && draftIsCommand) }

    /// A typed slash command, not prose or a path. Looks past the first character only for text that opens with a slash.
    private static func isCommand(_ text: String) -> Bool {
        text.first(where: { !$0.isWhitespace }) == "/" && SlashCommandLine(text) != nil
    }

    var isDictating: Bool { dictationState != .idle }

    /// The microphone level of the recording in the bar's meter. One object per dictation, kept after it ends so the bar that
    /// is fading out still reads it; nothing here is observed (the meter reads `VoiceLevels` itself, ~20×/s).
    @ObservationIgnored private(set) var recordingLevels = VoiceLevels()
    var elapsed: TimeInterval { recorder?.elapsed ?? 0 }
    /// False once the recorder stopped by itself (5-minute limit) while we still think we record.
    var recorderIsActive: Bool { recorder?.isRecording ?? false }

    // MARK: Attachments

    func add(_ attachment: PendingAttachment) {
        attachments.append(attachment)
        haptics.selection()
    }

    func removeAttachment(id: PendingAttachment.ID) {
        attachments.removeAll { $0.id == id }
        haptics.selection()
    }

    /// Loads an attachment off the main actor (photo decode, file read, downscale + JPEG encode) and appends it when ready.
    func attach(_ load: @escaping @concurrent @Sendable () async throws -> PendingAttachment) {
        loadingAttachmentCount += 1
        attachmentError = nil
        Task { [weak self] in
            do {
                let attachment = try await load()
                self?.finishLoading(.success(attachment))
            } catch {
                self?.finishLoading(.failure(error))
            }
        }
    }

    /// Loads several attachments at once off the main actor and appends them in the order given (the chips of a share
    /// keep their order whichever file is ready first). The returned task ends when every file has landed or failed.
    @discardableResult
    func attach(inOrder loads: [@concurrent @Sendable () async throws -> PendingAttachment]) -> Task<Void, Never> {
        loadingAttachmentCount += loads.count
        attachmentError = nil
        return Task { [weak self] in
            let loading = loads.map { load in Task { try await load() } }
            for task in loading {
                self?.finishLoading(await task.result)
            }
        }
    }

    private func finishLoading(_ result: Result<PendingAttachment, any Error>) {
        loadingAttachmentCount = max(0, loadingAttachmentCount - 1)
        switch result {
        case let .success(attachment):
            add(attachment)
        case let .failure(error):
            attachmentError = (error as? any LocalizedError)?.errorDescription ?? "Couldn't attach that file."
        }
    }

    // MARK: Send support

    /// Takes the trimmed draft and attachments for sending and clears the composer.
    func takeContent() -> (text: String, attachments: [PendingAttachment])? {
        guard isSendEnabled else { return nil }
        let content = (text: draft.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments)
        draft = ""
        attachments = []
        notice = nil
        attachmentError = nil
        return content
    }

    /// Puts an unsent message back (never lose text). Anything typed meanwhile stays below it.
    func restore(text: String, attachments restored: [PendingAttachment]) {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = typed.isEmpty || typed == text ? text : text.isEmpty ? typed : text + "\n" + typed
        let known = Set(attachments.map(\.id))
        attachments.insert(contentsOf: restored.filter { !known.contains($0.id) }, at: 0)
    }

    /// Removes the restored copy of a message that is being retried from the transcript instead.
    func discardRestored(text: String, attachments discarded: [PendingAttachment]) {
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
        let ids = Set(discarded.map(\.id))
        attachments.removeAll { ids.contains($0.id) }
    }

    // MARK: Dictation

    /// Idle → recording. Permission is requested by the recorder on first use.
    func startDictation() {
        guard dictationState == .idle else { return }
        notice = nil
        generation += 1
        let token = generation
        let recorder = makeRecorder()
        self.recorder = recorder
        recordingLevels = recorder.levels
        dictationState = .recording
        haptics.recordStart()
        startTask = Task { [weak self] in
            do {
                try await recorder.start()
                if Task.isCancelled { recorder.cancel() }
            } catch {
                self?.startFailed(error, token: token)
            }
        }
    }

    private func startFailed(_ error: any Error, token: Int) {
        guard token == generation, dictationState != .idle else { return }
        generation += 1
        transcribeTask?.cancel()
        reset()
        haptics.warning()
        notice = Self.notice(for: error)
    }

    /// Recording → transcribing → idle, with the text appended to the draft (never auto-sent).
    func finishDictation() {
        guard dictationState == .recording, let recorder else { return }
        dictationState = .transcribing
        haptics.recordStop()
        let token = generation
        let starting = startTask
        transcribeTask = Task { [weak self] in
            await starting?.value
            await self?.transcribe(recorder, token: token)
        }
    }

    private func transcribe(_ recorder: any VoiceRecording, token: Int) async {
        var audioURL: URL?
        defer { if let audioURL { try? FileManager.default.removeItem(at: audioURL) } }
        do {
            let audio = try await recorder.stop()
            audioURL = audio.url
            guard token == generation else { return }
            let flag = FallbackFlag()
            let transcriber = Self.reporting(makeTranscriber(), to: flag)
            let text = try await transcriber.transcribe(audio).trimmingCharacters(in: .whitespacesAndNewlines)
            guard token == generation else { return }
            guard !text.isEmpty else { throw DictationError.noSpeechDetected }
            insert(text)
            reset()
            haptics.success()
            if flag.isSet, !hasExplainedFallback {
                hasExplainedFallback = true
                notice = DictationNotice(
                    message: "The speech engine you chose isn't available, so Hermes used the other one.", isInfo: true
                )
            }
        } catch is CancellationError {
            return
        } catch {
            guard token == generation else { return }
            reset()
            haptics.warning()
            notice = Self.notice(for: error)
        }
    }

    /// Discards the recording (or a transcription in flight).
    func cancelDictation() {
        guard dictationState != .idle else { return }
        generation += 1
        startTask?.cancel()
        transcribeTask?.cancel()
        recorder?.cancel()
        reset()
        haptics.selection()
    }

    /// The recorder ended on its own (time limit): move on to transcription.
    func recorderStopped() {
        guard dictationState == .recording, !recorderIsActive else { return }
        finishDictation()
    }

    private func reset() {
        dictationState = .idle
        recorder = nil
        startTask = nil
        transcribeTask = nil
    }

    /// Puts a context reference (`@file:src/main.swift`) at the end of the draft, followed by a space so typing carries on, and
    /// asks the view for the keyboard.
    func mention(_ reference: String) {
        insert(reference + " ")
    }

    private func insert(_ text: String) {
        if draft.isEmpty || draft.last?.isWhitespace == true {
            draft += text
        } else {
            draft += " " + text
        }
        insertionCount += 1
    }

    static func notice(for error: any Error) -> DictationNotice {
        if let error = error as? DictationError { return DictationNotice(error) }
        return DictationNotice(.failed(error.localizedDescription))
    }

    /// Asks the view to put the keyboard focus into the field (an edit or an undo filled the draft).
    func requestFocus() {
        insertionCount += 1
    }

    /// `/model`: asks the view to open the model picker.
    func requestModelPicker() {
        modelPickerRequests += 1
    }

    /// `transcriber` wired to tell `flag` when its fallback engine took over (other transcribers pass through).
    private static func reporting(_ transcriber: any SpeechTranscribing, to flag: FallbackFlag) -> any SpeechTranscribing {
        guard let fallback = transcriber as? FallbackSpeechTranscriber else { return transcriber }
        return fallback.notifying { flag.set() }
    }
}

/// Set (from any thread) when the fallback speech engine ran.
nonisolated final class FallbackFlag: Sendable {
    private let value = Mutex(false)

    func set() { value.withLock { $0 = true } }
    var isSet: Bool { value.withLock { $0 } }
}
