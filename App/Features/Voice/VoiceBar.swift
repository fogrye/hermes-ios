import HermesVoice
import SwiftUI

/// Replaces the composer's field row during a voice conversation: End, the state and live caption with a level meter, Mute,
/// and the primary round button. Every phase lays out the same two text lines and the meter, so nothing moves when the phase changes.
struct VoiceBar: View {
    let voice: VoiceChatController
    let haptics: ComposerHaptics

    /// The finger is on the hold-to-talk button.
    @State private var isHolding = false
    /// The last phase of a running session: the bar fades out after the session ends (its own phase is `.idle` by then), and
    /// must keep showing what it showed instead of flashing "Connecting…".
    @State private var lastPhase: VoicePhase = .connecting
    /// Landscape on iPhone: the composer is one 38 pt row there, so the bar is too (the meter sits beside the text).
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isCompact: Bool { verticalSizeClass == .compact }
    /// The hit area of every button, and the round buttons inside it: the composer's own control sizes.
    private var hit: CGFloat { isCompact ? 38 : 44 }
    private var circle: CGFloat { isCompact ? 34 : 40 }
    private var primaryCircle: CGFloat { isCompact ? 32 : 38 }

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            endButton
            VStack(alignment: .leading, spacing: 2) {
                stateLine
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fadeTruncation()
                    .accessibilityIdentifier("voice.state")
                Text(voice.caption)
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .fadeTruncation()
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                    .accessibilityIdentifier("voice.caption")
                if !isCompact { meter }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isCompact { meter.frame(width: 72) }
            muteButton
            primaryButton
        }
        .frame(minHeight: isCompact ? 38 : 80)
        .onChange(of: voice.phase) { _, phase in
            if phase != .idle { lastPhase = phase }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.bar")
    }

    private var meter: some View {
        VoiceMeter(levels: voice.levels, phase: voice.phase, isMuted: voice.isMuted)
    }

    // MARK: State

    @ViewBuilder
    private var stateLine: some View {
        HStack(spacing: 0) {
            if case .thinking = shownPhase {
                ShimmerText("Thinking")
            } else {
                Text(stateWord)
            }
            if let engine = voice.engineLabel { Text(" · \(engine)") }
        }
    }

    private var stateWord: String {
        switch shownPhase {
        case .idle, .connecting: "Connecting…"
        case .listening:
            if voice.isMuted { "Muted" } else if voice.talkMode == .holdToTalk && !isHolding { "Hold to talk" } else { "Listening" }
        case .transcribing: "Transcribing"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .waitingForUser: "Waiting for your answer"
        case .paused(.offline): "Offline"
        case .paused: "Paused"
        }
    }

    // MARK: Buttons

    private var endButton: some View {
        Button {
            haptics.recordStop()
            voice.end()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: circle, height: circle)
                .background(Theme.fill, in: Circle())
                .frame(width: hit, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("End voice mode")
        .accessibilityIdentifier("voice.end")
    }

    private var muteButton: some View {
        Button(action: voice.toggleMute) {
            Image(systemName: voice.isMuted ? "mic.slash" : "mic")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: circle, height: circle)
                .background(Theme.fill, in: Circle())
                .frame(width: hit, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(voice.isMuted ? "Unmute" : "Mute")
        .accessibilityIdentifier("voice.mute")
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch shownPhase {
        case .paused(let reason):
            // A lost connection comes back by itself; only an interruption or an audio failure has something to resume.
            roundButton(symbol: "play.fill", label: "Resume", id: "voice.resume", isEnabled: reason != .offline)
        case .thinking, .speaking, .waitingForUser:
            roundButton(symbol: "stop.fill", label: "Interrupt", id: "voice.interrupt")
        case .listening where voice.talkMode == .holdToTalk:
            holdButton
        default:
            roundButton(symbol: "arrow.up", label: "Send now", id: "voice.send", isEnabled: !voice.caption.isEmpty && isListening)
        }
    }

    private var isListening: Bool {
        if case .listening = shownPhase { true } else { false }
    }

    private var shownPhase: VoicePhase { voice.phase == .idle ? lastPhase : voice.phase }

    private func roundButton(symbol: String, label: String, id: String, isEnabled: Bool = true) -> some View {
        Button(action: voice.primaryTapped) {
            glyph(symbol)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    /// Press and hold to speak; releasing sends. A drag with no minimum distance reports the touch down and the release.
    private var holdButton: some View {
        glyph("mic.fill")
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isHolding else { return }
                        isHolding = true
                        voice.holdBegan()
                    }
                    .onEnded { _ in
                        isHolding = false
                        voice.holdEnded()
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Hold to talk")
            .accessibilityIdentifier("voice.hold")
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Theme.ground)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: primaryCircle, height: primaryCircle)
            .background(Theme.ink, in: Circle())
            .frame(width: hit, height: hit)
            .contentShape(Rectangle())
    }
}
