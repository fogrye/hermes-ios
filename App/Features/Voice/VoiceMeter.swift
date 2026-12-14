import HermesCore
import HermesVoice
import SwiftUI

/// The bar's level meter: a fixed row of bars that stays in place and moves with whoever is speaking. The user's microphone
/// while listening (ink), Hermes' voice while a reply is spoken (blue); at rest (3 pt dots) otherwise, and for a muted microphone.
///
/// Levels arrive a few times a second in bursts, so the bars are not drawn from them directly: `MeterBars` follows the level
/// with a quick rise and a slow fall, gives every bar its own share and wobble, and a `TimelineView` redraws it every frame.
/// The view is one instance for the life of the bar (nothing is rebuilt when the level goes flat: the bars settle), and the
/// timeline stops by itself once they have, so a silent bar costs no frames.
/// Level ticks re-evaluate this view's body and nothing around it (`VoiceLevels` is read only here).
struct VoiceMeter: View {
    let levels: VoiceLevels
    let phase: VoicePhase
    let isMuted: Bool

    @State private var bars = MeterBars()
    /// The timeline runs while there is sound and for `MeterBars.settleTime` after it.
    @State private var isAnimating = false

    var body: some View {
        let source = source
        let isQuiet = source.level < MeterBars.quietLevel
        MeterCanvas(bars: bars, target: source.level, isHermes: source.isHermes, isAnimating: isAnimating)
            .task(id: isQuiet) {
                if isQuiet {
                    try? await Task.sleep(for: MeterBars.settleTime)
                    if !Task.isCancelled { isAnimating = false }
                } else {
                    isAnimating = true
                }
            }
            .accessibilityHidden(true)
    }

    private var source: (level: Float, isHermes: Bool) {
        switch phase {
        case .speaking: (levels.output, true)
        case .listening, .waitingForUser, .transcribing, .thinking: (isMuted ? 0 : levels.input, false)
        default: (0, false)
        }
    }
}

/// Draws the bars once per frame while `isAnimating`.
private struct MeterCanvas: View {
    let bars: MeterBars
    let target: Float
    let isHermes: Bool
    let isAnimating: Bool

    var body: some View {
        GeometryReader { proxy in
            let count = min(MeterBars.capacity, max(1, Int((proxy.size.width + MeterBars.gap) / (MeterBars.barWidth + MeterBars.gap))))
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !isAnimating)) { context in
                let heights = bars.frame(at: context.date, target: target, count: count, isRunning: isAnimating)
                Canvas { graphics, size in
                    let pitch = MeterBars.barWidth + MeterBars.gap
                    // The row is centred and keeps its place whatever the level is.
                    let left = (size.width - (CGFloat(count) * pitch - MeterBars.gap)) / 2
                    let color = isHermes ? Theme.working : Theme.ink
                    for index in 0..<count {
                        let height = max(MeterBars.barWidth, CGFloat(heights[index]) * size.height)
                        let bar = CGRect(
                            x: left + CGFloat(index) * pitch, y: (size.height - height) / 2, width: MeterBars.barWidth, height: height
                        )
                        graphics.fill(Path(roundedRect: bar, cornerRadius: MeterBars.barWidth / 2), with: .color(color))
                    }
                }
            }
        }
    }
}

/// The bars' heights (0…1): one smoothed level shared by all, then per bar a share (tallest in the middle) and a wobble of its
/// own, each followed with a quick rise and a slower fall. A plain reference (not observable): only the timeline's frames
/// read and advance it.
final class MeterBars {
    static let barWidth: CGFloat = 3
    static let gap: CGFloat = 3
    static let capacity = 64
    /// Below this the meter counts as silent.
    static let quietLevel: Float = 0.01
    /// How long after the last sound the timeline keeps running: the bars fall back to rest in about this time.
    static let settleTime: Duration = .milliseconds(1200)
    private static let levelRise: TimeInterval = 0.04
    private static let levelFall: TimeInterval = 0.16
    private static let barRise: TimeInterval = 0.035
    private static let barFall: TimeInterval = 0.12

    private var heights = [Float](repeating: 0, count: MeterBars.capacity)
    private var level: Float = 0
    private var last: Date?

    /// The heights at `date`. Advances them when `isRunning`; a stopped timeline draws what it had.
    func frame(at date: Date, target: Float, count: Int, isRunning: Bool) -> [Float] {
        if isRunning { advance(to: date, target: target, count: count) } else { last = nil }
        return heights
    }

    private func advance(to date: Date, target: Float, count: Int) {
        defer { last = date }
        guard let last else { return }
        let elapsed = min(max(date.timeIntervalSince(last), 0), 0.25)
        guard elapsed > 0 else { return }
        let goal = Self.display(target)
        level += (goal - level) * Self.blend(elapsed, goal > level ? Self.levelRise : Self.levelFall)
        let time = date.timeIntervalSinceReferenceDate
        for index in 0..<min(count, heights.count) {
            let wanted = level * Self.share(index, of: count) * Self.wobble(index, at: time)
            heights[index] += (wanted - heights[index]) * Self.blend(elapsed, wanted > heights[index] ? Self.barRise : Self.barFall)
        }
    }

    private static func blend(_ elapsed: TimeInterval, _ time: TimeInterval) -> Float {
        Float(1 - exp(-elapsed / time))
    }

    /// Speech sits low on the 0…1 scale; this lifts it so ordinary talking moves the bars visibly.
    private static func display(_ level: Float) -> Float {
        guard level.isFinite, level > 0 else { return 0 }
        return min(1, pow(min(1, level), 0.5) * 1.3)
    }

    /// Each bar's share of the level: a bell, so the middle of the row moves most.
    private static func share(_ index: Int, of count: Int) -> Float {
        let position = (Float(index) + 0.5) / Float(count) - 0.5
        return 0.5 + 0.5 * exp(-position * position * 14)
    }

    /// Each bar's own flicker (0.4…1), at a rate and phase of its own.
    private static func wobble(_ index: Int, at time: TimeInterval) -> Float {
        let rate = 7 + Double((index * 7) % 11)
        let phase = Double((index * 13) % 17)
        return 0.7 + 0.3 * Float(sin(time * rate + phase))
    }
}
