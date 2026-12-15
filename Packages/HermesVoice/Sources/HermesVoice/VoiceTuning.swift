import Foundation

/// Waits for a duration; injected so tests never sleep.
public typealias VoiceSleep = @Sendable (Duration) async throws -> Void

/// The current instant; injected so tests control time.
public typealias VoiceClock = @Sendable () -> ContinuousClock.Instant

extension ContinuousClock {
    /// The production sleeper.
    public static let voiceSleep: VoiceSleep = { try await ContinuousClock().sleep(for: $0) }
    /// The production clock.
    public static let voiceNow: VoiceClock = { ContinuousClock.now }
}

/// Every threshold and timing of the voice engine, in one place. Values come from Hermes Desktop's voice code unless noted.
public struct VoiceTuning: Sendable {
    // MARK: Level meter (`voice-level-processor`)

    /// Samples in the RMS window.
    public var levelWindowSamples = 256
    /// A level is reported every `sampleRate / levelReportsPerSecond` samples.
    public var levelReportsPerSecond = 60
    /// RMS (in 8-bit centred units) that maps to level 1.
    public var levelDivisor: Float = 42

    // MARK: Endpointing (`use-mic-recorder`)

    /// Level at or above which the microphone counts as hearing speech.
    public var speechLevel: Float = 0.075
    /// Quiet this long after speech ends the utterance (the user's "Pause Before Sending" overrides it).
    public var silenceHold: Duration = .milliseconds(1250)
    /// No speech for this long restarts the open utterance.
    public var idleRestart: Duration = .seconds(12)
    /// An utterance is cut after this long.
    public var maxUtterance: Duration = .seconds(60)

    // MARK: Barge-in (`voice-barge-in`)

    public var bargeCalibration: Duration = .milliseconds(400)
    public var bargeSustained: Duration = .milliseconds(300)
    /// Share of the sustained window that must be above the trigger.
    public var bargeSustainedMajority: Double = 0.8
    public var bargeMinTrigger: Float = 0.075
    public var bargeFloorMultiplier: Float = 3.5
    /// Higher trigger while the reply plays through the speaker (self-interruption guard).
    public var playbackMinTrigger: Float = 0.14
    public var triggerCeiling: Float = 0.37
    public var playbackGrace: Duration = .milliseconds(500)
    public var playbackGapForGrace: Duration = .milliseconds(1000)
    /// Quiet samples kept for the noise-floor median.
    public var floorSamples = 200
    public var bargeUtteranceMax: Duration = .seconds(30)
    /// Microphone audio kept so a barge-in utterance starts at the first word.
    public var ringBuffer: Duration = .seconds(5)
    /// How much of the ring buffer a barge-in utterance is pre-fed.
    public var bargePreroll: Duration = .milliseconds(800)

    // MARK: Speech text and echo

    public var minSentenceCharacters = 24
    public var echoThreshold: Double = 0.6
    public var echoMinFragmentLength = 10

    // MARK: Tones (`thinking-sound`, earcons)

    public var tonesSampleRate = 24000
    public var thinkingFirstDelay: Duration = .milliseconds(400)
    public var thinkingIntervalMin: Duration = .milliseconds(800)
    public var thinkingIntervalMax: Duration = .milliseconds(1200)
    public var thinkingBlipDuration: Duration = .milliseconds(160)
    public var thinkingBlipGlide: Double = 0.72
    public var thinkingBlipPeakGain: Float = 0.08
    public var thinkingBlipFloorGain: Float = 0.0001
    public var thinkingBlipAttack: Duration = .milliseconds(20)
    public var thinkingPitchHigh: Double = 392
    public var thinkingPitchLow: Double = 329.6
    public var earconGain: Float = 0.06
    public var listeningEarconHz: Double = 880
    public var listeningEarconDuration: Duration = .milliseconds(80)
    public var endedEarconHz: Double = 440
    public var endedEarconDuration: Duration = .milliseconds(120)
    public var attentionEarconHz: Double = 660
    public var attentionEarconDuration: Duration = .milliseconds(80)
    public var attentionEarconGap: Duration = .milliseconds(60)
    public var errorEarconHz: Double = 220
    public var errorEarconDuration: Duration = .milliseconds(150)

    // MARK: Server streams

    /// Sample rate of microphone audio sent to recognizers.
    public var micSampleRate = 16000
    /// Sample rate assumed for server speech until its `start` frame says otherwise.
    public var defaultSpeechSampleRate: Double = 24000
    /// With no frame received this long, a ping goes out.
    public var keepaliveInterval: Duration = .seconds(10)
    /// Unanswered pings before the socket is closed.
    public var keepaliveMissedPings = 2
    /// Wait for the server's `final` transcript after `eos`.
    public var finalWait: Duration = .seconds(10)
    /// Audio kept for the upload fallback.
    public var keptAudio: Duration = .seconds(60)
    /// Consecutive sessions that ended on a lower rung before the speech ladder starts there.
    public var ladderStickyAfter = 2
    /// Bound for preparing on-device speech assets.
    public var assetPreparation: Duration = .seconds(15)
    public var socketMaxMessageBytes = 16 * 1024 * 1024
    /// On-device speech arrives in buffers of a few milliseconds; they are merged into chunks of at least this much audio
    /// before they reach the main actor.
    public var speechChunkMinimum: Duration = .milliseconds(100)

    // MARK: Chained conversation

    /// Level reports reach the conversation at most this often.
    public var levelReportInterval: Duration = .milliseconds(50)
    /// How often the reply text is fed to the speaker while a turn runs.
    public var replyPoll: Duration = .milliseconds(150)
    /// Polling while a previous turn still runs when the user speaks.
    public var busyPoll: Duration = .milliseconds(100)
    /// Give-up wait for the running turn before the words are parked in the message field.
    public var busyWait: Duration = .seconds(5)
    /// No speech and no turn for this long ends the conversation.
    public var idleEnd: Duration = .seconds(300)
    /// Delays before each attempt to resume audio after an interruption.
    public var resumeDelays: [Duration] = [.zero, .milliseconds(500), .seconds(1), .seconds(2)]
    /// Half-duplex tail after playback (route policy fallback).
    public var echoTail: Duration = .milliseconds(350)

    // MARK: GPT-Live

    public var liveRelayInterval: Duration = .milliseconds(200)
    /// A user utterance is judged (stop phrase) this long after its last fragment.
    public var liveUtteranceJudge: Duration = .milliseconds(1500)
    /// `session.close` waits this long for `session.closed` before the peer is closed anyway.
    public var liveCloseWait: Duration = .seconds(15)
    /// A delegation with no reply this long after submit counts as finished without a result.
    public var liveDelegationGrace: Duration = .seconds(15)
    /// A delegation whose turn stops running with nothing said counts as finished only after it has stayed idle this long: a
    /// turn that was submitted but has not reported its start yet looks idle for a moment, and ending the delegation then
    /// would lose its result and every approval it asks for.
    public var liveRelaySettle: Duration = .seconds(3)
    /// A hand-off Gemini makes while an approval waits is held this long for the user's words: it may be their answer
    /// ("approve") that the voice model handed to Hermes, and Gemini transcribes the user late.
    public var liveApprovalHold: Duration = .seconds(4)
    public var liveCommentaryLimit = 1400
    public var liveHistoryMaxMessages = 24
    public var liveHistoryMaxChars = 6000
    public var liveHistoryMessageChars = 1200
    /// Transcript fragments: trimmed from `liveBufferMax` to `liveBufferKeep` when exceeded.
    public var liveBufferMax = 2000
    public var liveBufferKeep = 1500
    public var liveContextWindow: Duration = .seconds(300)
    public var liveContextFragments = 80
    /// Speaking detection and the meter's levels through WebRTC statistics (20 Hz).
    public var liveStatsInterval: Duration = .milliseconds(50)
    public var liveSpeakingLevel: Double = 0.01
    public var liveSpeakingHangover: Duration = .milliseconds(400)
    /// Wait for ICE gathering before the offer is sent.
    public var liveIceWait: Duration = .seconds(3)

    // MARK: Audio engine

    /// Playback counts as stuck this long after the scheduled audio should have finished.
    public var drainGrace: Duration = .seconds(10)
    /// Route and configuration notifications arrive in bursts; one rebuild serves the burst.
    public var rebuildDebounce: Duration = .milliseconds(150)
    /// Callback buffer size, in frames, of the input and output taps.
    public var tapBufferSize: UInt32 = 1024

    public init() {}

    public static let standard = Self()
}
