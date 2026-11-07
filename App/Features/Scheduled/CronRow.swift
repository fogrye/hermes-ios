import HermesCore
import SwiftUI

/// Route to a job's page on the Scheduled stack.
struct CronRoute: Hashable {
    var jobID: String
}

extension CronJob {
    /// "Next run in 2h" / "Overdue since 9:00" / "Paused".
    func nextRunLine(now: Date) -> (text: String, overdue: Bool)? {
        if isCompleted { return ("Completed", false) }
        if isPaused { return ("Paused", false) }
        switch CronTiming.nextRun(for: self, now: now) {
        case nil: return nil
        case .running?: return ("Running now", false)
        case let .overdue(since)?: return ("Overdue since \(CronText.clock(since, now: now))", true)
        case let .upcoming(date)?: return ("Next run \(RelativeTimeFormatter().until(date, now: now))", false)
        }
    }
}

extension CronJob.LastStatus {
    var color: Color {
        switch self {
        case .ok: .green
        case .error: .red
        case .cancelled: .orange
        case .running: Theme.working
        }
    }

    var title: String {
        switch self {
        case .ok: "Succeeded"
        case .error: "Failed"
        case .cancelled: "Cancelled"
        case .running: "Running"
        }
    }
}

/// The line counts that decide a job row's height: the lines of "schedule · next run". Worked out once from what is known
/// when the row is drawn and kept while it is on screen (`RowShapes`): the next run's text changes every minute, and the
/// line may not start wrapping (or stop) when it does.
struct CronRowShape: Equatable {
    var detail = 1
}

/// One scheduled job, laid out like the chat rows: the agent's avatar with the last run's status on it, the name with
/// the age of the last run on its baseline, and the schedule with the next run behind it on one line (wrapping to a
/// second only when it does not fit).
struct CronRow: View {
    var job: CronJob
    var now: Date
    var running: Bool
    var agent: AgentBadge?
    /// Keeps the row's line count while it is on screen. Without one the row is laid out for what it holds. Not part of
    /// what the row shows (a reference).
    var shapes: RowShapes<String, CronRowShape>?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let shape = shape
        return Group {
            if isLargeText {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    HStack(alignment: .center) {
                        avatar
                        Spacer(minLength: Theme.Spacing.s)
                        ageLine
                    }
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        name.lineLimit(3)
                        detail.lineLimit(shape.detail, reservesSpace: true)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    avatar
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            name.lineLimit(1)
                            Spacer(minLength: 0)
                            ageLine
                        }
                        detail.lineLimit(shape.detail, reservesSpace: true)
                    }
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        // The separator starts at the text column, whatever the avatar holds (see `BotRow`).
        .alignmentGuide(.listRowSeparatorLeading) { [inset = separatorInset] _ in inset }
        .onAppear { shapes?.appeared(job.id, size: dynamicTypeSize) }
        .onDisappear { shapes?.disappeared(job.id, size: dynamicTypeSize) }
    }

    private var separatorInset: CGFloat { isLargeText ? 0 : RowAvatar.separatorInset(scale: avatarScale) }

    /// The row's line count: the one it is pinned to while on screen, else that of what it holds now.
    private var shape: CronRowShape {
        guard let shapes else { return idealShape }
        return shapes.shape(for: job.id, size: dynamicTypeSize) { idealShape }
    }

    /// The lines "schedule · next run" needs at the width beside the avatar.
    private var idealShape: CronRowShape {
        let text = nextLine.map { "\(job.scheduleText) · \($0.text)" } ?? job.scheduleText
        let beside = isLargeText ? 0 : RowAvatar.size(base: RowAvatar.defaultSize, scale: avatarScale) + Theme.Spacing.m
        let lines = RowText.lines(text, font: RowText.subheadline(), width: RowText.rowWidth - beside, limit: isLargeText ? 4 : 2)
        return CronRowShape(detail: max(lines, 1))
    }

    /// The agent's avatar (Hermes when `agent` is nil) with the last run's status on it.
    private var avatar: some View {
        RowAvatar(
            badge: agent, status: status.map { RowStatus(color: $0.color, pulsing: $0 == .running) },
            identifier: status.map { "cron.row.status.\($0.title.lowercased())" } ?? ""
        )
    }

    private var name: some View {
        Text(job.displayName)
            .font(.body.weight(.semibold))
            .foregroundStyle(job.isPaused ? .secondary : .primary)
            .fadeTruncation()
    }

    /// "Weekdays at 9:00 · in 2h": the next run is orange when overdue.
    @ViewBuilder private var detail: some View {
        if let nextLine {
            let next = Text(nextLine.text).foregroundStyle(nextLine.overdue ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            Text("\(job.scheduleText) · \(next)").font(.subheadline).foregroundStyle(.secondary).fadeTruncation()
        } else {
            Text(job.scheduleText).font(.subheadline).foregroundStyle(.secondary).fadeTruncation()
        }
    }

    private var nextLine: (text: String, overdue: Bool)? {
        running ? ("Running now", false) : job.nextRunLine(now: now)
    }

    @ViewBuilder private var ageLine: some View {
        if let age {
            Text(age)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    private var age: String? {
        job.lastRunAt.map { RelativeTimeFormatter().string(for: $0, now: now, style: .ago) }
    }

    private var status: CronJob.LastStatus? {
        running ? .running : job.lastStatus
    }

    private var accessibilityText: String {
        var parts = [job.displayName, job.scheduleText]
        if let nextLine { parts.append(nextLine.text) }
        if let status { parts.append("Last run: \(status.title)") }
        if let age { parts.append(age) }
        if let agent { parts.append("Agent \(agent.name)") }
        return parts.joined(separator: ", ")
    }
}

/// Placeholder row with the geometry of `CronRow`: the same text styles, redacted, so the real row takes its place
/// without moving anything (at any text size).
struct CronSkeletonRow: View {
    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            RowAvatar(badge: AgentBadge(name: " ", image: nil, color: Color(.systemGray5)))
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    Text("Morning briefing").font(.body.weight(.semibold))
                    Spacer(minLength: 0)
                    Text("5m ago").font(.subheadline)
                }
                Text("Weekdays at 9:00 · in 2h").font(.subheadline)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .redacted(reason: .placeholder)
        .shimmering()
        .accessibilityHidden(true)
    }
}
