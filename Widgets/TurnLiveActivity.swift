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
                    TurnAvatar(state: context.state, size: 40)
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
                TurnAvatar(state: context.state, size: 22)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TurnAvatar(state: context.state, size: 34)
                TurnHeaderText(context: context, titleFont: .headline)
                Spacer(minLength: 8)
                TurnTrailing(context: context)
            }
            TurnBody(context: context, compact: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .activityBackgroundTint(Color(.systemBackground).opacity(0.6))
    }
}

// MARK: - Pieces

extension TurnActivityAttributes.ContentState.Phase {
    var tint: Color {
        switch self {
        case .thinking, .tool, .writing: .blue
        case .approval, .clarify: .yellow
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

    var body: some View {
        Group {
            if let image = Self.image(named: state.avatarFile) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ZStack {
                    Color.indigo
                    Text(state.agentName.first.map { String($0).uppercased() } ?? "H")
                        .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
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

    var body: some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 1) {
            Text(state.chatTitle)
                .font(titleFont)
                .lineLimit(1)
            if let request = state.request {
                Text(Self.waitingLine(state, request))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    // The flagged reason can be long ("… world/other-writable permissions"): two lines, not "world/ot…".
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(state.agentName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func waitingLine(
        _ state: TurnActivityAttributes.ContentState, _ request: TurnActivityAttributes.ContentState.Request
    ) -> String {
        if let reason = request.reason, state.phase == .approval { return "\(state.step) · \(reason)" }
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
                .font(.title3.weight(.semibold))
                .foregroundStyle(state.phase.needsInput ? Color.orange : Color.primary)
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
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                TurnStatusLine(context: context)
                if state.phase.isFinished, let excerpt = state.excerpt {
                    Text(excerpt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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

    var body: some View {
        let state = context.state
        let stale = context.isStale && !state.phase.isFinished
        let text = state.notice ?? (stale ? "Updates paused. Open Hermes to refresh." : state.step)
        HStack(spacing: 6) {
            Image(systemName: state.symbol)
                .foregroundStyle(state.phase.tint)
                .frame(width: 22)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(state.notice != nil || stale ? Color.secondary : Color.primary)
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
        VStack(alignment: .leading, spacing: 8) {
            Text(request.text)
                .font(phase == .approval ? .system(.caption2, design: .monospaced) : .footnote)
                .lineLimit(phase == .approval ? 2 : 3)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            if phase == .approval, request.canAnswerHere {
                HStack(spacing: 10) {
                    Button(intent: DenyApprovalIntent(
                        requestID: request.id, runtimeID: request.runtimeID,
                        storedSessionID: request.storedSessionID, profile: request.profile
                    )) {
                        pill("Deny", symbol: "xmark", color: .red)
                    }
                    Button(intent: AllowApprovalOnceIntent(
                        requestID: request.id, runtimeID: request.runtimeID,
                        storedSessionID: request.storedSessionID, profile: request.profile
                    )) {
                        pill("Allow Once", symbol: "checkmark", color: .green)
                    }
                }
                .buttonStyle(.plain)
            } else {
                Label(phase == .approval ? "Open Hermes to answer" : "Tap to answer in Hermes", systemImage: "arrow.up.forward.app")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
    }

    private func pill(_ title: String, symbol: String, color: Color) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(color, in: Capsule())
    }
}

// MARK: - Dynamic Island, compact and minimal

struct TurnCompactTrailing: View {
    let context: ActivityViewContext<TurnActivityAttributes>

    var body: some View {
        let state = context.state
        if state.phase.isFinished || state.phase.needsInput {
            Image(systemName: state.symbol)
                .foregroundStyle(state.phase.tint)
        } else {
            TurnTimer(startedAt: context.attributes.startedAt)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: 44)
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
