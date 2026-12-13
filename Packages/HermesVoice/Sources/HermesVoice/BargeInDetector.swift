import Foundation

/// Full-duplex VAD trigger: the `updateTrigger` / `onLevel` / `captureLevel` logic of Desktop's `voice-barge-in.ts`
/// as a pure state machine fed `(level, isPlaying, now)`.
///
/// The noise floor is calibrated from quiet samples only (no reply audio flowing) and held through playback. During
/// playback the trigger is clamped up so speaker bleed alone cannot trip it, and capped so speech stays reachable. A
/// short grace window after playback onset suppresses the start transient. Detection is a windowed majority.
/// After `.tripped`, quiet for `silenceHold` (or `bargeUtteranceMax`) yields `.utteranceEnded`.
public struct BargeInDetector: Sendable {
    public enum Event: Hashable, Sendable {
        case tripped(duringPlayback: Bool)
        case utteranceEnded
    }

    private struct Sample: Sendable {
        var above: Bool
        var at: ContinuousClock.Instant
    }

    private let silenceHold: Duration
    private let tuning: VoiceTuning
    private var floorSamples: [Float] = []
    private var recentAbove: [Sample] = []
    private var calibratedSince: ContinuousClock.Instant?
    private var floorLocked = false
    private var quietFloor: Float = 0
    private var wasPlaying = false
    private var playbackSeen = false
    private var lastPlayingAt: ContinuousClock.Instant?
    private var playbackStoppedAt: ContinuousClock.Instant?
    private var graceUntil: ContinuousClock.Instant?
    private var tripped = false
    private var trippedAt: ContinuousClock.Instant?
    private var quietSince: ContinuousClock.Instant?
    private var finished = false

    public init(silenceHold: Duration, tuning: VoiceTuning = .standard) {
        self.silenceHold = silenceHold
        self.tuning = tuning
    }

    /// (Re)arms the detector; calibration starts over.
    public mutating func reset(at now: ContinuousClock.Instant) {
        self = Self(silenceHold: silenceHold, tuning: tuning)
    }

    public mutating func level(_ level: Float, isPlaying: Bool, at now: ContinuousClock.Instant) -> Event? {
        guard !finished else { return nil }
        if tripped { return captureLevel(level, at: now) }
        let trigger = updateTrigger(level, at: now, playing: isPlaying)
        let above = floorLocked && level >= trigger && graceUntil.map { now >= $0 } != false
        recentAbove.append(Sample(above: above, at: now))
        while let first = recentAbove.first, now - first.at > tuning.bargeSustained {
            recentAbove.removeFirst()
        }
        let aboveCount = recentAbove.filter(\.above).count
        let span = recentAbove.first.map { now - $0.at } ?? .zero
        guard above,
              span >= tuning.bargeSustained * tuning.bargeSustainedMajority,
              Double(aboveCount) >= Double(recentAbove.count) * tuning.bargeSustainedMajority
        else { return nil }
        tripped = true
        trippedAt = now
        quietSince = nil
        return .tripped(duringPlayback: isPlaying || playbackStoppedAt.map { now <= $0 } == true)
    }

    private mutating func pushFloorSample(_ level: Float) {
        floorSamples.append(level)
        if floorSamples.count > tuning.floorSamples { floorSamples.removeFirst() }
        quietFloor = floorSamples.sorted()[floorSamples.count >> 1]
    }

    private mutating func updateTrigger(_ level: Float, at now: ContinuousClock.Instant, playing: Bool) -> Float {
        if !playing && wasPlaying { playbackStoppedAt = now }
        // Delayed speaker bleed must not become quiet-room speech just because playback stopped before the queue drained.
        let capturedDuringPlayback = playing || playbackStoppedAt.map { now <= $0 } == true
        // Calibrate from quiet samples, then hold the floor through playback.
        if !floorLocked {
            if !capturedDuringPlayback {
                if calibratedSince == nil { calibratedSince = now }
                pushFloorSample(level)
            }
            if capturedDuringPlayback || calibratedSince.map({ now - $0 >= tuning.bargeCalibration }) == true {
                floorLocked = true
            }
        }
        // Sentence gaps must not chain playback-onset grace windows.
        if playing && !wasPlaying {
            let gap = lastPlayingAt.map { now - $0 >= tuning.playbackGapForGrace } ?? true
            if !playbackSeen || gap { graceUntil = now + tuning.playbackGrace }
            playbackSeen = true
        }
        wasPlaying = playing
        if playing { lastPlayingAt = now }
        var trigger = max(tuning.bargeMinTrigger, quietFloor * tuning.bargeFloorMultiplier)
        if capturedDuringPlayback {
            trigger = min(max(trigger, tuning.playbackMinTrigger), tuning.triggerCeiling)
        }
        // Track ambient drift while quiet and below trigger.
        if floorLocked && !capturedDuringPlayback && level < trigger { pushFloorSample(level) }
        return trigger
    }

    /// Playback was already cut; silence ends the captured turn.
    private mutating func captureLevel(_ level: Float, at now: ContinuousClock.Instant) -> Event? {
        if level >= tuning.bargeMinTrigger {
            quietSince = nil
        } else if quietSince == nil {
            quietSince = now
        }
        let quietLongEnough = quietSince.map { now - $0 >= silenceHold } == true
        let tooLong = trippedAt.map { now - $0 >= tuning.bargeUtteranceMax } == true
        guard quietLongEnough || tooLong else { return nil }
        finished = true
        return .utteranceEnded
    }
}
