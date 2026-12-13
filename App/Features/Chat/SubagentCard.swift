import HermesCore
import SwiftUI

/// What the transcript shows for one delegation (`delegate_task`): a card with a header and one row per agent, or, once every
/// agent completed, a single fold row in the style of "Ran 3 tools". Every agent of the delegation has its row from the first
/// frame (queued), so the card never changes size when the agents start.
///
/// Open or folded is the transcript's disclosure set: `RowPresentation.agentsFoldKey` in `expansion` flips the phase's
/// default (open while live and after a failure, folded when everything completed), so the cell grows and shrinks through
/// the controller's animated update.
struct SubagentCard: View, Equatable {
    let group: SubagentGroup
    /// The group's own disclosure key when it is expanded.
    let expansion: Set<String>
    let onToggle: (String) -> Void
    /// A tap on an agent's row (the detail sheet; nothing opens it yet).
    var onOpen: (DelegateAgent) -> Void = { _ in }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.group == rhs.group && lhs.expansion == rhs.expansion }

    private var key: String { RowPresentation.agentsFoldKey(group) }
    private var flipped: Bool { expansion.contains(key) }
    private var isOpen: Bool { group.phase == .folded ? flipped : !flipped }

    @ScaledMetric(relativeTo: .subheadline) private var glyphWidth: CGFloat = 18

    var body: some View {
        Group {
            if isOpen { card } else { foldRow }
        }
        .animation(.smooth(duration: FoldRow.duration), value: isOpen)
    }

    // MARK: Card

    private var card: some View {
        VStack(spacing: 0) {
            Button { onToggle(key) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink2)
                        .frame(width: glyphWidth)
                    Text(Self.title(group))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .fadeTruncation()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Self.status(group, now: .now))
                        .font(Font.meta(.caption))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                    Image(systemName: "chevron.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.ink3)
                }
                .padding(.leading, 14)
                .padding(.trailing, Theme.Spacing.m)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.title(group))
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("chat.agents.header")

            ForEach(group.agents) { agent in
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                SubagentRow(agent: agent, count: group.count, onOpen: onOpen)
            }
        }
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.agentCardLine, lineWidth: 1) }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.agents")
    }

    // MARK: Fold

    private var foldRow: some View {
        Button { onToggle(key) } label: {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .frame(width: glyphWidth)
                Text(Self.title(group))
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fadeTruncation()
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(Self.status(group, now: .now, folded: true))
                    .font(Font.meta(.caption))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.ink3)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(ToolCard(failed: false))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.title(group))
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows the agents")
        .accessibilityIdentifier("chat.agents.fold")
    }

    // MARK: Words

    /// "Delegated 3 tasks" while any agent is queued or running, "Ran 3 agents" once all settled.
    static func title(_ group: SubagentGroup) -> String {
        group.activeCount > 0
            ? String(localized: "Delegated \(group.count) tasks") : String(localized: "Ran \(group.count) agents")
    }

    /// Right side of the header: "1 of 3 done" while live; settled: the total time, "1 failed · " first when any failed; the
    /// fold row also says how many are done ("2 done · 46s").
    static func status(_ group: SubagentGroup, now: Date, folded: Bool = false) -> String {
        if group.activeCount > 0 { return String(localized: "\(group.settledCount) of \(group.count) done") }
        let time = ChatFormat.elapsed(group.elapsed(now: now))
        if folded, group.failedCount == 0 { return String(localized: "\(group.count) done · \(time)") }
        if group.failedCount > 0 { return String(localized: "\(group.failedCount) failed · \(time)") }
        return time
    }
}

/// One agent: a status mark, the goal and one swapping line under it, the timer and a chevron.
struct SubagentRow: View, Equatable {
    let agent: DelegateAgent
    /// Agents in the delegation (an agent that has not said its goal yet is "Agent 2 of 3").
    let count: Int
    let onOpen: (DelegateAgent) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.agent == rhs.agent && lhs.count == rhs.count }

    @ScaledMetric(relativeTo: .subheadline) private var markSize: CGFloat = 22
    @ScaledMetric(relativeTo: .footnote) private var secondLine: CGFloat = 18

    private var goal: String {
        agent.goal.isEmpty ? String(localized: "Agent \(agent.taskIndex + 1) of \(count)") : agent.goal
    }

    var body: some View {
        Button { onOpen(agent) } label: {
            HStack(spacing: 12) {
                SubagentMark(status: agent.status, size: markSize)
                VStack(alignment: .leading, spacing: 3) {
                    Text(goal)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(agent.status == .queued ? Theme.ink2 : Theme.ink)
                        .lineLimit(1)
                        .fadeTruncation()
                    detail
                        .frame(maxWidth: .infinity, minHeight: secondLine, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    timer
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.ink3)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Self.prefix(agent.status)) \(goal)")
        .accessibilityIdentifier("chat.agent")
    }

    /// Line two swaps in place: the tool it runs, its summary, why it failed, "Stopped" or "Queued".
    @ViewBuilder
    private var detail: some View {
        switch agent.status {
        case .running:
            Text(agent.currentTool ?? "")
                .font(Font.meta(.caption))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .fadeTruncation()
        case .completed:
            Text(agent.summary.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Done"))
                .font(.footnote)
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
                .fadeTruncation()
        case .failed:
            Text(agent.failureReason.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Failed"))
                .font(.footnote)
                .foregroundStyle(Theme.agentFailed)
                .lineLimit(1)
                .fadeTruncation()
        case .interrupted:
            Text("Stopped").font(.footnote).foregroundStyle(Theme.ink2).lineLimit(1)
        case .queued:
            Text("Queued").font(.footnote).foregroundStyle(Theme.ink3).lineLimit(1)
        }
    }

    /// Live: m:ss in blue; finished: "38s" / "2m 00s". A queued agent has none.
    @ViewBuilder
    private var timer: some View {
        switch agent.status {
        case .queued:
            EmptyView()
        case .running:
            if let start = agent.startedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(ChatFormat.clock(context.date.timeIntervalSince(start)))
                        .font(Font.meta(.caption)).monospacedDigit().foregroundStyle(Theme.working)
                }
            }
        case .completed, .failed, .interrupted:
            if let start = agent.startedAt, let end = agent.finishedAt {
                Text(ChatFormat.elapsed(end.timeIntervalSince(start)))
                    .font(Font.meta(.caption)).monospacedDigit().foregroundStyle(Theme.ink3)
            }
        }
    }

    static func prefix(_ status: DelegateAgent.Status) -> String {
        switch status {
        case .completed: String(localized: "Done:")
        case .running: String(localized: "Running:")
        case .queued: String(localized: "Queued:")
        case .failed: String(localized: "Failed:")
        case .interrupted: String(localized: "Stopped:")
        }
    }
}

/// The 22 pt status mark of an agent row.
struct SubagentMark: View {
    let status: DelegateAgent.Status
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    /// The board draws on a 24-unit grid.
    private var unit: CGFloat { size / 24 }

    var body: some View {
        Group {
            switch status {
            case .queued:
                Circle()
                    .strokeBorder(Theme.ink3, style: StrokeStyle(lineWidth: 2 * unit, dash: [3 * unit, 3.3 * unit]))
                    .frame(width: 16 * unit, height: 16 * unit)
            case .running:
                ZStack {
                    Circle().stroke(Theme.agentRingTrack, lineWidth: 2.6 * unit)
                    Circle().trim(from: 0, to: 0.25)
                        .stroke(Theme.working, style: StrokeStyle(lineWidth: 2.6 * unit, lineCap: .round))
                        .rotationEffect(.degrees(spinning ? 270 : -90))
                }
                .frame(width: 16 * unit, height: 16 * unit)
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spinning = true }
                }
            case .completed:
                filled(Theme.agentMarkFill) {
                    Image(systemName: "checkmark").font(.system(size: 9 * size / 22, weight: .heavy)).foregroundStyle(Theme.ink)
                }
            case .failed:
                filled(Theme.agentFailedFill) {
                    Text("!").font(.system(size: 13 * size / 22, weight: .heavy)).foregroundStyle(Theme.agentFailed)
                }
            case .interrupted:
                filled(Theme.agentMarkFill) {
                    RoundedRectangle(cornerRadius: 2 * size / 22).fill(Theme.ink2).frame(width: 8 * size / 22, height: 8 * size / 22)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func filled(_ fill: Color, @ViewBuilder _ glyph: () -> some View) -> some View {
        Circle().fill(fill).overlay { glyph() }
    }
}

/// "Waiting on 2 agents" with the turn timer, in a pill under the card (the status line's pill).
struct AgentWaitingLine: View {
    let text: String
    let startedAt: Date?

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(Theme.working)
            Text(text).font(.subheadline).foregroundStyle(Theme.ink).lineLimit(1).fadeTruncation()
            if let startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text(ChatFormat.clock(context.date.timeIntervalSince(startedAt)))
                        .font(Font.meta(.caption)).monospacedDigit().foregroundStyle(Theme.ink3)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(minHeight: 38)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).strokeBorder(Theme.agentCardLine, lineWidth: 1) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityIdentifier("chat.status")
    }
}
