import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The Live Activity of a voice conversation: Lock Screen card and Dynamic Island.
struct VoiceLiveActivity: Widget {
    private static let link = URL(string: "hermes://voice-session")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceActivityAttributes.self) { context in
            VoiceLockScreenView(context: context)
                .widgetURL(Self.link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VoiceAvatar(attributes: context.attributes, size: 34)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VoiceTimer(startedAt: context.state.startedAt)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VoiceHeaderText(context: context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VoiceButtons(state: context.state)
                }
            } compactLeading: {
                Image(systemName: context.state.symbol)
                    .foregroundStyle(context.state.phase.tint)
            } compactTrailing: {
                VoiceTimer(startedAt: context.state.startedAt)
                    .frame(maxWidth: 44)
                    .minimumScaleFactor(0.5)
            } minimal: {
                Image(systemName: "waveform")
                    .foregroundStyle(context.state.phase.tint)
            }
            .widgetURL(Self.link)
            .keylineTint(context.state.phase.tint)
        }
    }
}

// MARK: - Lock Screen

struct VoiceLockScreenView: View {
    let context: ActivityViewContext<VoiceActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VoiceAvatar(attributes: context.attributes, size: 36)
                VoiceHeaderText(context: context)
                Spacer(minLength: 8)
                VoiceTimer(startedAt: context.state.startedAt)
            }
            VoiceButtons(state: context.state)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .activityBackgroundTint(WidgetPalette.surface.opacity(0.85))
    }
}

// MARK: - Pieces

extension VoiceActivityAttributes.ContentState {
    var symbol: String {
        switch phase {
        case .connecting: "ellipsis"
        case .listening: isMuted ? "mic.slash.fill" : "waveform"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        case .waiting: "hand.raised.fill"
        case .paused: "pause.fill"
        }
    }

    var word: String {
        switch phase {
        case .connecting: "Connecting"
        case .listening: isMuted ? "Muted" : "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .waiting: "Needs your answer"
        case .paused: "Paused"
        }
    }
}

extension VoiceActivityAttributes.ContentState.Phase {
    var tint: Color {
        switch self {
        case .waiting: WidgetPalette.needsInput
        case .thinking, .speaking: WidgetPalette.working
        case .connecting, .listening: WidgetPalette.signal
        case .paused: .gray
        }
    }
}

/// The agent's avatar from the shared container, or its initial on a color until the file is there.
struct VoiceAvatar: View {
    let attributes: VoiceActivityAttributes
    let size: CGFloat

    var body: some View {
        Group {
            if let image = Self.image(named: attributes.avatarFile) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ZStack {
                    WidgetPalette.fill
                    Text(attributes.agentName.first.map { String($0).uppercased() } ?? "H")
                        .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                }
                .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func image(named file: String?) -> UIImage? {
        guard let file, let directory = LiveActivityShared.avatarDirectory else { return nil }
        return UIImage(contentsOfFile: directory.appendingPathComponent(file).path)
    }
}

/// The chat title, and under it the state symbol and word.
struct VoiceHeaderText: View {
    let context: ActivityViewContext<VoiceActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(context.attributes.title)
                .font(.system(.subheadline, weight: .semibold))
                .lineLimit(1)
            Label(context.state.word, systemImage: context.state.symbol)
                .font(.footnote)
                .foregroundStyle(context.state.phase.tint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Elapsed time; it counts on its own, no update needed.
struct VoiceTimer: View {
    let startedAt: Date

    var body: some View {
        Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
            .font(.system(.caption, design: .monospaced).weight(.semibold))
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 76, alignment: .trailing)
            .lineLimit(1)
    }
}

/// Mute / Unmute and End, run in the app's process by the system.
struct VoiceButtons: View {
    let state: VoiceActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            Button(intent: ToggleVoiceMuteIntent()) {
                Label(state.isMuted ? "Unmute" : "Mute", systemImage: state.isMuted ? "mic.slash" : "mic")
                    .frame(maxWidth: .infinity)
            }
            Button(intent: EndVoiceSessionIntent()) {
                Label("End", systemImage: "xmark")
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .font(.footnote.weight(.semibold))
    }
}
