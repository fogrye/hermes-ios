import HermesWatchKit
import SwiftUI

/// The voice screen's bottom row, at the boards' sizes: Mute and End are 44 pt glass circles 14 pt from the edges, the
/// centre action a 64 × 48 amber glass capsule (40 mm: 38 pt circles, a 52 × 40 capsule). The system's bottom bar sizes its
/// buttons itself (a tall pill for the centre one), so the row is drawn here; it is chrome, so it is glass, and only it.
struct VoiceBottomBar: View {
    var model: WatchAppModel
    var phase: WatchVoicePhase
    var compact: Bool

    private var side: CGFloat { compact ? 38 : 44 }
    private var centre: CGSize { compact ? CGSize(width: 52, height: 40) : CGSize(width: 64, height: 48) }

    var body: some View {
        HStack(spacing: 0) {
            muteButton
            Spacer(minLength: 0)
            centreButton
            Spacer(minLength: 0)
            Button { model.endVoice() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: compact ? 15 : 17, weight: .semibold))
                    .foregroundStyle(WatchTheme.red)
                    .frame(width: side, height: side)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End")
        }
        // 14 pt from the screen's edges, as on the boards (the row's safe area already starts 2 pt in).
        .padding(.horizontal, 12)
    }

    @ViewBuilder private var muteButton: some View {
        let muted = phase == .muted
        let mutable = phase != .paused && phase != .offline
        Button { model.toggleMute() } label: {
            Group {
                if muted {
                    // Unmute: solid white, so the muted state reads at a glance.
                    Image(systemName: "mic.slash.fill")
                        .foregroundStyle(Color.black)
                        .frame(width: side, height: side)
                        .background(WatchTheme.text, in: Circle())
                } else {
                    Image(systemName: "mic.slash")
                        .foregroundStyle(WatchTheme.text)
                        .frame(width: side, height: side)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
            }
            .font(.system(size: compact ? 15 : 17, weight: .semibold))
        }
        .buttonStyle(.plain)
        .opacity(mutable ? 1 : 0.4)
        .disabled(!mutable)
        .accessibilityLabel(muted ? "Unmute" : "Mute")
    }

    @ViewBuilder private var centreButton: some View {
        switch phase {
        case .listening:
            centre("arrow.up", "Send now", enabled: model.voice?.canSendNow == true)
        case .thinking, .speaking:
            centre("stop.fill", "Interrupt", enabled: true)
        case .paused:
            centre("play.fill", "Resume", enabled: true)
        case .offline:
            centre("arrow.clockwise", "Try again", enabled: true)
        case .muted, .connecting:
            centre("arrow.up", "Send now", enabled: false)
        }
    }

    /// Enabled: the one prominent glass button, amber with a dark glyph. Disabled: plain glass with a dim glyph.
    private func centre(_ glyph: String, _ label: String, enabled: Bool) -> some View {
        Button { model.primaryAction() } label: {
            Image(systemName: glyph)
                .font(.system(size: compact ? 17 : 20, weight: .bold))
                .foregroundStyle(enabled ? WatchTheme.onAmber : WatchTheme.text.opacity(0.4))
                .frame(width: centre.width, height: centre.height)
                .glassEffect(enabled ? .regular.tint(WatchTheme.amber).interactive() : .regular, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}
