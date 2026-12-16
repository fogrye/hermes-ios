import HermesWatchKit
import SwiftUI

/// The full-screen voice conversation. Leave with End.
struct VoiceView: View {
    @Bindable var model: WatchAppModel
    @State private var showsSettings = false

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 180
            if let voice = model.voice {
                content(voice, compact: compact)
            }
        }
        .containerBackground(.black, for: .navigation)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Settings")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                bottomBar
            }
        }
        .sheet(isPresented: $showsSettings) { SettingsSheet(model: model) }
        .fullScreenCover(isPresented: approvalBinding) {
            if let approval = model.voice?.approval {
                ApprovalSheet(model: model, approval: approval)
            }
        }
    }

    private var approvalBinding: Binding<Bool> {
        Binding(
            get: { model.voice?.approval != nil && !model.approvalDismissed },
            set: { if !$0 { model.dismissApproval() } })
    }

    private var phase: WatchVoicePhase { model.voice?.phase ?? .connecting }

    // MARK: Content

    private func content(_ voice: WatchVoiceState, compact: Bool) -> some View {
        let inset: CGFloat = compact ? 12 : 16
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                heading(voice)
                Text(stateTitle)
                    .font(.system(size: compact ? 18 : 20, weight: .semibold))
                    .foregroundStyle(phase == .offline ? WatchTheme.red : WatchTheme.text)
                    .padding(.top, compact ? 0 : 6)
                if hasWaveformRow {
                    waveformRow
                        .frame(height: 26)
                        .padding(.top, compact ? 0 : 6)
                }
                caption(voice, compact: compact)
                    .padding(.top, compact ? 0 : 4)
            }
            .padding(.horizontal, inset)
            // Right under the toolbar row (the boards' y = 50; the system's row ends a little lower), not under the bar's
            // whole safe area.
            .padding(.top, compact ? 48 : 58)
            if phase == .speaking {
                volumeIndicator
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 2)
                    .padding(.top, 70)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: .top)
        .focusable(phase == .speaking)
        .digitalCrownRotation(
            $model.volume, from: 0, through: 1, by: 0.05, sensitivity: .medium,
            isContinuous: false, isHapticFeedbackEnabled: true)
    }

    private func heading(_ voice: WatchVoiceState) -> some View {
        HStack(spacing: 6) {
            AgentAvatarView(look: voice.agent.look, size: 22)
            Text(voice.agent.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(WatchTheme.text)
                .lineLimit(1)
            Spacer(minLength: 4)
            TimelineView(.periodic(from: voice.startedAt, by: 1)) { context in
                Text(Self.clock(from: voice.startedAt, to: model.demoClock ?? context.date))
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(WatchTheme.tertiary)
                    .monospacedDigit()
            }
        }
    }

    private static func clock(from start: Date, to now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private var stateTitle: String {
        switch phase {
        case .connecting: "Connecting"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .muted: "Muted"
        case .paused: "Paused"
        case .offline: "Offline"
        }
    }

    private var hasWaveformRow: Bool {
        switch phase {
        case .paused, .offline: false
        default: true
        }
    }

    @ViewBuilder private var waveformRow: some View {
        switch phase {
        case .listening:
            Waveform(style: .listening, levels: model.waveform)
        case .speaking:
            Waveform(style: .speaking, levels: model.waveform)
        case .muted:
            Waveform(style: .muted, levels: [])
        case .thinking(let tool):
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle().fill(WatchTheme.blue).frame(width: 6, height: 6)
                    }
                }
                if let tool {
                    let name = Text(tool).font(.system(size: 13, design: .monospaced))
                    Text("Running \(name)")
                        .font(.system(size: 14))
                        .foregroundStyle(WatchTheme.lightBlue)
                        .lineLimit(1)
                        .fadeTruncation()
                }
            }
        default:
            Color.clear
        }
    }

    private func caption(_ voice: WatchVoiceState, compact: Bool) -> some View {
        let lines = phase == .offline ? (compact ? 2 : 3) : (compact ? 1 : 2)
        let height = CGFloat(lines) * 20
        let tone: Color = switch voice.captionTone {
        case .primary: WatchTheme.text
        case .secondary: WatchTheme.secondary
        case .tertiary: WatchTheme.tertiary
        }
        // The newest words stay at the bottom; what runs over the top is cut by the fade, never by an ellipsis.
        return Text(voice.caption)
            .font(.system(size: 15))
            .lineSpacing(20 - 18)
            .foregroundStyle(tone)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
            .frame(height: height, alignment: .bottomLeading)
            .mask(alignment: .top) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                    Rectangle().fill(.black)
                }
            }
            .clipped()
    }

    private var volumeIndicator: some View {
        VStack(spacing: 6) {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 10))
                .foregroundStyle(WatchTheme.text)
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 6, height: 72)
                .overlay(alignment: .bottom) {
                    Capsule().fill(WatchTheme.text).frame(width: 6, height: 72 * min(max(model.volume, 0), 1))
                }
        }
        .accessibilityHidden(true)
    }

    // MARK: Bottom bar

    @ViewBuilder private var bottomBar: some View {
        let muted = phase == .muted
        let mutable = phase != .paused && phase != .offline
        if muted {
            // Unmute: solid white, so the muted state reads at a glance.
            Button { model.toggleMute() } label: {
                Image(systemName: "mic.slash.fill").foregroundStyle(Color.black)
            }
            .tint(WatchTheme.text)
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Unmute")
        } else {
            Button { model.toggleMute() } label: {
                Image(systemName: "mic.slash").foregroundStyle(WatchTheme.text)
            }
            .opacity(mutable ? 1 : 0.4)
            .disabled(!mutable)
            .accessibilityLabel("Mute")
        }

        centreButton

        Button { model.endVoice() } label: {
            Image(systemName: "xmark").foregroundStyle(WatchTheme.red)
        }
        .accessibilityLabel("End")
    }

    @ViewBuilder private var centreButton: some View {
        switch phase {
        case .listening:
            prominent("arrow.up", "Send now", enabled: model.voice?.canSendNow == true)
        case .thinking, .speaking:
            prominent("stop.fill", "Interrupt", enabled: true)
        case .paused:
            prominent("play.fill", "Resume", enabled: true)
        case .offline:
            prominent("arrow.clockwise", "Try again", enabled: true)
        case .muted, .connecting:
            Button {} label: { Image(systemName: "arrow.up") }
                .disabled(true)
                .accessibilityLabel("Send now")
        }
    }

    private func prominent(_ glyph: String, _ label: String, enabled: Bool) -> some View {
        Button { model.primaryAction() } label: {
            Image(systemName: glyph).foregroundStyle(WatchTheme.onAmber)
        }
        .buttonStyle(.glassProminent)
        .tint(WatchTheme.amber)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}
