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
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .overlay(alignment: .bottom) {
                        VoiceBottomBar(model: model, phase: phase, compact: compact)
                            .padding(.bottom, compact ? 11 : 10)
                            .ignoresSafeArea(.container, edges: .bottom)
                    }
            }
        }
        .containerBackground(.black, for: .navigation)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Settings")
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
        // Every row sits at the boards' y (46 mm: heading 50, state 76, waveform 102, caption 132, or 104 without a
        // waveform; 40 mm: 50, 70, 92, 118), shifted by `top` because the system's toolbar row ends a little lower. Fixed
        // places, not a flowing stack: nothing moves when a state swaps the waveform row or the caption's length changes.
        let top: CGFloat = compact ? 0 : 8
        let rows: (state: CGFloat, wave: CGFloat, caption: CGFloat) = compact
            ? (20, 42, hasWaveformRow ? 68 : 44)
            : (26, 52, hasWaveformRow ? 82 : 54)
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                heading(voice)
                Text(stateTitle)
                    .font(.system(size: compact ? 18 : 20, weight: .semibold))
                    .foregroundStyle(phase == .offline ? WatchTheme.red : WatchTheme.text)
                    .lineLimit(1)
                    .padding(.top, rows.state)
                if hasWaveformRow {
                    waveformRow
                        .frame(height: 26)
                        .padding(.top, rows.wave)
                }
                VoiceCaption(model: model, phase: phase, compact: compact)
                    .padding(.top, rows.caption)
            }
            .padding(.horizontal, inset)
            .padding(.top, 50 + top)
            if phase == .speaking {
                volumeIndicator
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 4)
                    .padding(.top, 70 + top)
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
            LiveWaveform(model: model, style: .listening)
        case .speaking:
            LiveWaveform(model: model, style: .speaking)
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
}

/// The caption reads the streaming text itself, so text deltas re-evaluate only this view.
private struct VoiceCaption: View {
    let model: WatchAppModel
    let phase: WatchVoicePhase
    let compact: Bool

    var body: some View {
        // The boards: 2 lines (Offline 3) at 46 mm; 1 line at 40 mm, 2 where no waveform row sits above it.
        let hasWaveformRow = phase != .paused && phase != .offline
        let lines = compact ? (hasWaveformRow ? 1 : 2) : (phase == .offline ? 3 : 2)
        let height = CGFloat(lines) * 20
        let tone: Color = switch model.voice?.captionTone ?? .tertiary {
        case .primary: WatchTheme.text
        case .secondary: WatchTheme.secondary
        case .tertiary: WatchTheme.tertiary
        }
        // The newest words stay at the bottom; what runs over the top is cut by the fade, never by an ellipsis.
        Text(model.voice?.caption ?? "")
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
}
