import Foundation
import HermesCore
import Observation

// The seams of the voice engine: the app, the conversations and the platform adapters code against these.

public enum VoicePhase: Hashable, Sendable {
    case idle, connecting, listening, transcribing, thinking, speaking, waitingForUser
    case paused(VoicePauseReason)
}

public enum VoicePauseReason: Hashable, Sendable { case interrupted, offline, audioFailed }

public enum VoiceEndReason: Hashable, Sendable {
    case user, stopPhrase, idle, failed(String), closedByServer(String)
}

public enum VoiceSessionEvent: Hashable, Sendable { case ended(VoiceEndReason), notice(String) }

public struct VoiceOptions: Sendable {
    public enum InputMode: Sendable { case handsFree, holdToTalk }
    public enum Recognition: Sendable { case onDevice, server }
    public enum Speech: Sendable { case server, onDevice }

    public var inputMode: InputMode
    public var bargeIn: Bool
    public var silenceHold: Duration
    public var sounds: Bool
    public var recognition: Recognition
    public var speech: Speech
    public var locale: Locale
    public var profile: String?
    public var stopPhrases: VoiceStopPhrases
    /// Answer an approval by voice (a spoken prompt, then "approve" / "deny"); off keeps it a tap on the card.
    public var approveByVoice: Bool

    public init(
        inputMode: InputMode = .handsFree,
        bargeIn: Bool = true,
        silenceHold: Duration = .milliseconds(1250),
        sounds: Bool = true,
        recognition: Recognition = .server,
        speech: Speech = .server,
        locale: Locale = .current,
        profile: String? = nil,
        stopPhrases: VoiceStopPhrases = .builtIn,
        approveByVoice: Bool = true
    ) {
        self.inputMode = inputMode
        self.bargeIn = bargeIn
        self.silenceHold = silenceHold
        self.sounds = sounds
        self.recognition = recognition
        self.speech = speech
        self.locale = locale
        self.profile = profile
        self.stopPhrases = stopPhrases
        self.approveByVoice = approveByVoice
    }
}

@MainActor
public protocol VoiceSessionControlling: AnyObject {
    var phase: VoicePhase { get }
    var isMuted: Bool { get }
    /// What the user said: their words live while they speak, then the recognised text of the utterance, kept (through
    /// transcribing, thinking and speaking) until the next utterance replaces it. Cleared when the session ends.
    var userText: String { get }
    /// Speech has been heard in the utterance that is open now (it enables "Send now"); the kept text of a finished one
    /// does not count.
    var hasHeardSpeech: Bool { get }
    /// An approval is pending and the user can answer it by voice now (the bar says "Say approve or deny").
    var awaitsVoiceApproval: Bool { get }
    var levels: VoiceLevels { get }
    func events() -> AsyncStream<VoiceSessionEvent>
    func start() async
    func end() async
    func setMuted(_ muted: Bool)
    /// Listening: send now · thinking/speaking: interrupt · paused: resume.
    func primaryAction()
    func holdBegan()
    func holdEnded()
}

public struct VoiceReplySegment: Hashable, Sendable {
    public var id: String
    public var text: String
    public var isStreaming: Bool

    public init(id: String, text: String, isStreaming: Bool) {
        self.id = id
        self.text = text
        self.isStreaming = isStreaming
    }
}

public enum VoicePendingInput: Hashable, Sendable { case none, question, approval }

/// The approval a conversation may ask about and answer by voice.
public struct VoiceApprovalPrompt: Hashable, Sendable {
    /// The request's id: an answer only counts while this request is the pending one.
    public var id: String
    /// What Hermes wants to do, as one short phrase that completes "Hermes wants to …".
    public var summary: String
    /// The answers the request offers (empty: all of them).
    public var choices: [ApprovalChoice]

    public init(id: String, summary: String, choices: [ApprovalChoice] = []) {
        self.id = id
        self.summary = summary
        self.choices = choices
    }
}

/// What a conversation needs from the chat it runs in.
@MainActor
public protocol VoiceTurnHosting: AnyObject {
    var isTurnRunning: Bool { get }
    var isConnected: Bool { get }
    var pendingInput: VoicePendingInput { get }
    /// The approval waiting for an answer (the first of several); `nil` unless `pendingInput == .approval`.
    var pendingApproval: VoiceApprovalPrompt? { get }
    /// Answers that approval the way the card's buttons do. `false` when `requestID` is no longer the pending one.
    func answerApproval(_ choice: ApprovalChoice, requestID: String) -> Bool
    func replySegments() -> [VoiceReplySegment]
    func activeToolLabel() -> String?
    func submit(_ text: String, origin: PromptOrigin) async throws
    func interrupt() async
    /// Puts text into the message field instead of sending it.
    func park(_ text: String)
    func liveSeedHistory() -> [VoiceLiveHistoryMessage]
}

/// Microphone audio: s16le mono PCM.
public struct VoiceMicFrame: Sendable {
    public var pcm: Data
    public var sampleRate: Int

    public init(pcm: Data, sampleRate: Int) {
        self.pcm = pcm
        self.sampleRate = sampleRate
    }
}

public enum VoiceAudioEvent: Sendable { case interruptionBegan, interruptionEnded, engineRestarted, failed(String) }

public enum VoiceDuplex: Sendable {
    /// Echo-cancelled input stays live while playing.
    case full
    /// Input frames are dropped while playing and for `echoTail` after.
    case half(echoTail: Duration)
}

@MainActor
public protocol VoiceAudio: AnyObject {
    /// Throws `DictationError` (`.microphonePermissionDenied`, `.noMicrophone`, `.failed`).
    func start(duplex: VoiceDuplex) async throws
    func stop()
    func microphone() -> AsyncStream<VoiceMicFrame>
    func events() -> AsyncStream<VoiceAudioEvent>
    /// Queues s16le mono PCM.
    func play(_ pcm: Data, sampleRate: Double)
    /// Returns when everything queued has played.
    func drained() async
    func stopPlayback()
    var isPlaying: Bool { get }
    func setInputMuted(_ muted: Bool)
    /// Re-applies the audio session and restarts the engine after an interruption or a failure. Takes as long as the
    /// system takes; never blocks the main thread.
    func resume() async throws
    /// Where the engine writes the level of what it plays (`VoiceLevels.output`); engines without a level tap ignore it.
    func setLevels(_ levels: VoiceLevels?)
}

extension VoiceAudio {
    public func setLevels(_ levels: VoiceLevels?) {}
}

public protocol VoiceUtterance: Sendable {
    /// Cumulative text.
    func partials() -> AsyncStream<String>
    func append(_ pcm: Data) async
    /// `""` = no speech.
    func finish() async throws -> String
    func cancel() async
}

public protocol VoiceRecognizing: Sendable {
    /// Warm-up; never throws.
    func prepare() async
    func begin(sampleRate: Int) async throws -> any VoiceUtterance
}

public enum VoiceSpeechEvent: Sendable {
    case audio(pcm: Data, sampleRate: Double)
    case finished
    case failed(beforeAudio: Bool)
}

public protocol VoiceSpeechSession: Sendable {
    func output() -> AsyncStream<VoiceSpeechEvent>
    /// Incremental reply text, raw Markdown.
    func append(_ text: String) async
    func finish() async
    func stop() async
}

public protocol VoiceSpeaking: Sendable {
    func begin() async -> any VoiceSpeechSession
    func prepare() async
}
