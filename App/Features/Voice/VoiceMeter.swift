import HermesVoice
import SwiftUI

/// The bar's level meter. Its own view, so the engine's level ticks (`VoiceLevels`) re-evaluate this and nothing else.
/// Shows the microphone while listening, the reply's audio while speaking, and stays flat otherwise.
struct VoiceMeter: View {
    let levels: VoiceLevels
    let phase: VoicePhase
    let isMuted: Bool

    var body: some View {
        LevelMeter(level: level)
            // A flat meter is a fresh one: `LevelMeter` only scrolls when its level changes, so a constant 0 would freeze the last ticks.
            .id(isFlat)
            .frame(height: 24)
            .accessibilityHidden(true)
    }

    private var isFlat: Bool {
        switch phase {
        case .listening: isMuted
        case .speaking: false
        default: true
        }
    }

    private var level: Float {
        switch phase {
        case .listening: isMuted ? 0 : levels.input
        case .speaking: levels.output
        default: 0
        }
    }
}
