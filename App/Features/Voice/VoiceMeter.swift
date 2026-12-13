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
            .frame(height: 24)
            .accessibilityHidden(true)
    }

    private var level: Float {
        switch phase {
        case .listening: isMuted ? 0 : levels.input
        case .speaking: levels.output
        default: 0
        }
    }
}
