import HermesVoice
import SwiftUI

/// Replaces the composer's field row during a voice conversation: End, the state, what the user said (several lines, the
/// newest words at the bottom) and a level meter, Mute, and the primary round button. The bar has one height in every phase
/// (the state line, the text region and the meter are always laid out), so nothing moves when the phase changes or the text grows.
struct VoiceBar: View {
    let voice: VoiceChatController
    let haptics: ComposerHaptics

    /// The finger is on the hold-to-talk button.
    @State private var isHolding = false
    /// The last phase of a running session: the bar fades out after the session ends (its own phase is `.idle` by then), and
    /// must keep showing what it showed instead of flashing "Connecting…".
    @State private var lastPhase: VoicePhase = .connecting
    /// "Connecting…" shows only when connecting takes a moment: the bar opens on a blank state line instead of flashing it.
    @State private var showsConnecting = false
    /// The same for the user's text: it is empty once the session is over, and the fading bar keeps what it showed.
    @State private var lastText = ""
    /// Landscape on iPhone: the composer is short there, so the bar has two lines of text instead of three and the meter
    /// sits beside the state.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isCompact: Bool { verticalSizeClass == .compact }
    /// The hit area of every button, and the round buttons inside it: the composer's own control sizes.
    private var hit: CGFloat { isCompact ? 38 : 44 }
    private var circle: CGFloat { isCompact ? 34 : 40 }
    private var primaryCircle: CGFloat { isCompact ? 32 : 38 }
    private var textLines: Int { isCompact ? 2 : 3 }

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            endButton
            VStack(alignment: .leading, spacing: 2) {
                if isCompact {
                    HStack(spacing: Theme.Spacing.s) {
                        stateText
                        meter.frame(width: 72, height: 16)
                    }
                } else {
                    stateText
                }
                userTextRegion
                if !isCompact { meter.frame(height: 24).padding(.top, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            muteButton
            primaryButton
        }
        .padding(.vertical, isCompact ? 0 : Theme.Spacing.xs)
        .task(id: voice.phase == .connecting) {
            guard voice.phase == .connecting else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled { showsConnecting = true }
        }
        .onChange(of: voice.phase) { _, phase in
            if phase != .idle { lastPhase = phase }
        }
        .onChange(of: voice.userText) { _, text in
            // The text is cleared when the session ends, a moment before the bar leaves: the fading bar keeps what it showed.
            if voice.isActive, !text.isEmpty { lastText = text }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.bar")
    }

    private var meter: some View {
        VoiceMeter(levels: voice.levels, phase: voice.phase, isMuted: voice.isMuted)
    }

    // MARK: What the user said

    /// The recognised words: live while the user speaks, then kept until their next words. The region is as tall as
    /// `textLines` lines (plus the fade zone) whatever is in it; text that does not fit keeps its newest lines and its oldest
    /// ones fade out at the top.
    private var userTextRegion: some View {
        let shown = voice.isActive ? voice.userText : lastText
        return NewestWords(fade: Self.fadeZone) {
            Text(shown)
                .font(.footnote)
                .foregroundStyle(isTextLive ? Theme.ink2 : Theme.ink3)
                .accessibilityIdentifier("voice.caption")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.fadeZone + lineHeight * CGFloat(textLines))
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fadeZone)
                Rectangle()
            }
        }
        // New words replace the old without any animation: no cross-fade, nothing slides when a line wraps.
        .animation(nil, value: shown)
    }

    private static let fadeZone: CGFloat = 10

    /// One line of `.footnote` text at the current Dynamic Type size.
    private var lineHeight: CGFloat {
        _ = dynamicTypeSize
        return ceil(UIFont.preferredFont(forTextStyle: .footnote).lineHeight)
    }

    /// The words on screen are what the user is saying now, not the previous turn's text waiting to be replaced.
    private var isTextLive: Bool {
        if case .listening = shownPhase { return voice.hasHeardSpeech }
        if case .waitingForUser = shownPhase { return voice.hasHeardSpeech }
        return true
    }

    private var stateText: some View {
        stateLine
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .fadeTruncation()
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("voice.state")
            // The word that arrives after the bar has opened (the blank line becomes "Listening") fades in instead of popping;
            // later changes of the word are instant.
            .contentTransition(.opacity)
            .animation(.smooth(duration: 0.2), value: stateWord.isEmpty)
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
        case .idle, .connecting: showsConnecting ? "Connecting…" : ""
        case .listening:
            if voice.isMuted { "Muted" } else if voice.talkMode == .holdToTalk && !isHolding { "Hold to talk" } else { "Listening" }
        case .transcribing: "Transcribing"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .waitingForUser: voice.awaitsVoiceApproval ? "Say approve or deny" : "Waiting for your answer"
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
            roundButton(symbol: "arrow.up", label: "Send now", id: "voice.send", isEnabled: voice.hasHeardSpeech && isListening)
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

/// Lays one text out under a fade zone at the top of a fixed-height region: text that fits starts right under the zone,
/// longer text is pushed up so its newest (last) lines stay at the bottom and the oldest ones run into the fade.
private struct NewestWords: Layout {
    let fade: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        let size = text.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let fits = size.height <= bounds.height - fade
        let top = fits ? bounds.minY + fade : bounds.maxY - size.height
        text.place(
            at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: size.height)
        )
    }
}
