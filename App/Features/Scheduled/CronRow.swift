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

/// One scheduled job: status dot, name (+ agent badge), schedule, next run, age of the last run.
struct CronRow: View {
    var job: CronJob
    var now: Date
    var running: Bool
    var agent: AgentBadge?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if isLargeText {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    HStack(alignment: .center) {
                        avatar
                        Spacer(minLength: Theme.Spacing.s)
                        ageLine
                    }
                    textColumn(titleLimit: 3)
                }
            } else {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    avatar
                    textColumn(titleLimit: 1)
                    ageLine
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        // The separator starts at the text column, whatever the avatar holds (see `BotRow`).
        .alignmentGuide(.listRowSeparatorLeading) { [inset = separatorInset] _ in inset }
    }

    private var separatorInset: CGFloat { isLargeText ? 0 : RowAvatar.size(base: 48, scale: avatarScale) + Theme.Spacing.m }

    /// The agent's avatar (Hermes when `agent` is nil) with the last run's status on it.
    private var avatar: some View {
        RowAvatar(
            badge: agent, status: status.map { RowStatus(color: $0.color, pulsing: $0 == .running) },
            identifier: status.map { "cron.row.status.\($0.title.lowercased())" } ?? ""
        )
    }

    private func textColumn(titleLimit: Int) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            Text(job.displayName)
                .font(.body.weight(.semibold))
                .foregroundStyle(job.isPaused ? .secondary : .primary)
                .lineLimit(titleLimit)
            scheduleLine
            nextRunLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var scheduleLine: some View {
        Text(job.scheduleText)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var nextLine: (text: String, overdue: Bool)? {
        running ? ("Running now", false) : job.nextRunLine(now: now)
    }

    @ViewBuilder private var nextRunLine: some View {
        // Always one line tall, so rows keep their height while a value comes and goes.
        Text(nextLine?.text ?? " ")
            .font(.footnote)
            .foregroundStyle(nextLine?.overdue == true ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .lineLimit(1)
    }

    @ViewBuilder private var ageLine: some View {
        if let age {
            Text(age)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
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
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            RowAvatar(badge: AgentBadge(name: " ", image: nil, color: Color(.systemGray5)))
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text("Morning briefing").font(.body.weight(.semibold))
                Text("Weekdays at 9:00").font(.subheadline)
                Text("Next run in 2h").font(.footnote)
            }
            Spacer(minLength: Theme.Spacing.s)
            Text("5m ago").font(.footnote)
        }
        .padding(.vertical, Theme.Spacing.xs)
        .redacted(reason: .placeholder)
        .shimmering()
        .accessibilityHidden(true)
    }
}
