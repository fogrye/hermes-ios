import ActivityKit
import SwiftUI
import WidgetKit

/// The Live Activity of a running turn: Lock Screen card and Dynamic Island (compact, minimal, expanded).
///
/// The Lock Screen gives an activity 160 pt of height: the card is a header row (avatar, chat title, one line under it,
/// the timer) and one content row, an approval's command with its two buttons included.
struct TurnLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TurnActivityAttributes.self) { context in
            TurnLockScreenView(context: context)
                .widgetURL(link(context))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TurnAvatar(state: context.state, size: 34)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TurnTrailing(context: context)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    TurnHeaderText(context: context, titleFont: .subheadline.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    TurnBody(context: context, compact: true)
                }
            } compactLeading: {
                TurnAvatar(state: context.state, size: 22, showsStatus: true)
            } compactTrailing: {
                TurnCompactTrailing(context: context)
            } minimal: {
                TurnMinimal(context: context)
            }
            .widgetURL(link(context))
            .keylineTint(context.state.phase.tint)
        }
    }

    private func link(_ context: ActivityViewContext<TurnActivityAttributes>) -> URL {
        LiveActivityShared.chatURL(storedSessionID: context.state.chatID, profile: context.state.profile)
    }
}

// MARK: - Lock Screen

struct TurnLockScreenView: View {
    let context: ActivityViewContext<TurnActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TurnAvatar(state: context.state, size: 36, showsStatus: true)
                TurnHeaderText(context: context, titleFont: .system(.subheadline, weight: .semibold), subtitleFont: .footnote)
                Spacer(minLength: 8)
                TurnTrailing(context: context)
            }
            TurnBody(context: context, compact: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .activityBackgroundTint(WidgetPalette.surface.opacity(0.85))
    }
}

// MARK: - Pieces

extension TurnActivityAttributes.ContentState.Phase {
    var tint: Color {
        switch self {
        case .thinking, .tool, .writing: WidgetPalette.working
        case .approval, .clarify: WidgetPalette.needsInput
        case .done: .green
        case .failed: .red
        case .stopped: .gray
        }
    }
}

/// The agent's avatar from the shared container, drawn as the app rendered it (its own shape, a photo in a rounded
/// square, transparent outside), or its initial on a color until the file is there.
struct TurnAvatar: View {
    let state: TurnActivityAttributes.ContentState
    let size: CGFloat
    /// The phase's dot on the avatar's corner (yellow while it waits for you, blue while it works).
    var showsStatus = false

    var body: some View {
        avatar
            .overlay(alignment: .bottomTrailing) {
                if showsStatus, !state.phase.isFinished {
                    // Lock Screen: 13 pt dot ringed in the card's gray; island's 22 pt avatar: 9 pt, ringed in black.
                    let small = size < 30
                    Circle()
                        .fill(state.phase.tint)
                        .frame(width: small ? 9 : 13, height: small ? 9 : 13)
                        .overlay {
                            Circle().strokeBorder(
                                small ? Color.black : Color(red: 0.165, green: 0.165, blue: 0.18), lineWidth: small ? 1.5 : 2.5
                            )
                        }
                        .offset(x: 2, y: 2)
                }
            }
    }

    private var avatar: some View {
        Group {
            if let image = Self.image(named: state.avatarFile) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ZStack {
                    WidgetPalette.fill
                    Text(state.agentName.first.map { String($0).uppercased() } ?? "H")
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

/// The chat title, and under it the agent, or what the agent waits for ("Needs your approval · recursive delete").
struct TurnHeaderText: View {
    let context: ActivityViewContext<TurnActivityAttributes>
    let titleFont: Font
    var subtitleFont: Font = .caption

    var body: some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 1) {
            Text(state.chatTitle)
                .font(titleFont)
                .lineLimit(1)
            if let request = state.request {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if state.phase.needsInput { Circle().fill(WidgetPalette.needsInput).frame(width: 7, height: 7) }
                    Text(Self.waitingLine(state, request))
                        .font(subtitleFont.weight(.regular))
                        .foregroundStyle(Color.primary.opacity(0.72))
                        // Two lines at most for a long step.
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(state.agentName)
                    .font(subtitleFont)
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func waitingLine(
        _ state: TurnActivityAttributes.ContentState, _ request: TurnActivityAttributes.ContentState.Request
    ) -> String {
        return state.step
    }
}

/// Elapsed time while the turn runs (it counts on its own, no update needed), the duration once it is over.
struct TurnTrailing: View {
    let context: ActivityViewContext<TurnActivityAttributes>

    var body: some View {
        let state = context.state
        if state.phase.isFinished {
            Label(Self.duration(state.duration), systemImage: state.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(state.phase.tint)
                .labelStyle(.titleAndIcon)
        } else {
            TurnTimer(startedAt: context.attributes.startedAt)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Color.primary.opacity(0.72))
        }
    }

    static func duration(_ seconds: TimeInterval?) -> String {
        Duration.seconds(max(seconds ?? 0, 0)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}

struct TurnTimer: View {
    let startedAt: Date

    var body: some View {
        Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 76, alignment: .trailing)
    }
}

/// The row under the header: the request with its buttons, or the step ("Running echo hi"), a note or the stale warning;
/// for a finished turn the start of the reply.
struct TurnBody: View {
    let context: ActivityViewContext<TurnActivityAttributes>
    let compact: Bool

    var body: some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 6) {
            if let request = state.request, !state.phase.isFinished {
                TurnRequestBlock(request: request, phase: state.phase, compact: compact)
                if let notice = state.notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(WidgetPalette.ink2)
                        .lineLimit(1)
                }
            } else {
                TurnStatusLine(context: context)
                if state.phase.isFinished, let excerpt = state.excerpt {
                    Text(excerpt)
                        .font(.footnote)
                        .foregroundStyle(WidgetPalette.ink2)
                        .lineLimit(compact ? 1 : 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Running echo hi", a note ("Allowed once · continuing") or the stale warning.
struct TurnStatusLine: View {
    let context: ActivityViewContext<TurnActivityAttributes>
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let state = context.state
        let stale = context.isStale && !state.phase.isFinished
        // The board's working step is blue text (#8FB0FF on the dark card); waiting phases keep primary ink.
        let blue = scheme == .dark ? Color(red: 0.561, green: 0.69, blue: 1) : WidgetPalette.working
        let step: Color = state.phase.needsInput ? .primary : blue
        let text = state.notice ?? (stale ? "Updates paused. Open Hermes to refresh." : state.step)
        HStack(spacing: 6) {
            Image(systemName: state.symbol)
                .foregroundStyle(state.phase.tint)
                .frame(width: 22)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(state.notice != nil || stale ? WidgetPalette.ink2 : step)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// An approval's command with Deny / Allow Once (only when the app says the Lock Screen may answer), or a question.
struct TurnRequestBlock: View {
    let request: TurnActivityAttributes.ContentState.Request
    let phase: TurnActivityAttributes.ContentState.Phase
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            commandText
                .padding(.horizontal, 12)
                .padding(.vertical, compact ? 4 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            if phase == .approval, request.canAnswerHere {
                HStack(spacing: 8) {
                    Button(intent: DenyApprovalIntent(
                        requestID: request.id, runtimeID: request.runtimeID,
                        storedSessionID: request.storedSessionID, profile: request.profile
                    )) {
                        pill("Deny", height: compact ? 36 : 42, fill: Color.white.opacity(0.16), label: .white)
                    }
                    Button(intent: AllowApprovalOnceIntent(
                        requestID: request.id, runtimeID: request.runtimeID,
                        storedSessionID: request.storedSessionID, profile: request.profile
                    )) {
                        pill(
                            "Allow Once", height: compact ? 36 : 42,
                            fill: Color(red: 1, green: 0.749, blue: 0.122), label: Color(red: 0.1, green: 0.075, blue: 0)
                        )
                    }
                }
                .buttonStyle(.plain)
            } else {
                Label(phase == .approval ? "Open Hermes to answer" : "Tap to answer in Hermes", systemImage: "arrow.up.forward.app")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WidgetPalette.ink2)
            }
        }
    }

    /// An approval's one-line command runs past the edge and fades out there (never "…"); a question wraps to three lines.
    /// The widget cannot use the app's `fadeTruncation`, so the fade is a trailing mask over the clipped, unwrapped line.
    @ViewBuilder private var commandText: some View {
        if phase == .approval {
            // The sizer gives the box its height and the card's width; the real line overflows from the leading edge.
            Text(verbatim: " ")
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) {
                    Text(request.text)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .clipped()
                .mask(
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                    }
                )
        } else {
            Text(request.text).font(.footnote).lineLimit(3)
        }
    }

    private func pill(_ title: String, height: CGFloat, fill: Color, label: Color) -> some View {
        Text(title)
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(label)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(fill, in: Capsule())
    }
}

// MARK: - Dynamic Island, compact and minimal

struct TurnCompactTrailing: View {
    let context: ActivityViewContext<TurnActivityAttributes>

    var body: some View {
        let state = context.state
        if state.phase.isFinished {
            Image(systemName: state.symbol)
                .foregroundStyle(state.phase.tint)
        } else {
            // The board's compact island: the timer in the phase's color (yellow while it waits for you).
            TurnTimer(startedAt: context.attributes.startedAt)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(state.phase.needsInput ? state.phase.tint : Color.primary)
                .frame(maxWidth: 44)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
    }
}

struct TurnMinimal: View {
    let context: ActivityViewContext<TurnActivityAttributes>

    var body: some View {
        let state = context.state
        if state.phase.needsInput || state.phase.isFinished {
            Image(systemName: state.symbol)
                .foregroundStyle(state.phase.tint)
        } else {
            TurnAvatar(state: state, size: 22)
        }
    }
}
