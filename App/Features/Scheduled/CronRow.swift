import HermesCore
import SwiftUI

/// Route to a job's page on the Scheduled stack.
struct CronRoute: Hashable {
    var jobID: String
}

extension CronJob {
    /// The agent badge of a job that belongs to an agent other than the default one.
    func agentBadge(in bots: BotsViewModel) -> AgentBadge? {
        guard let name = ProfileScope.normalized(profile) else { return nil }
        let bot = bots.bot(named: name)
        return AgentBadge(name: bot?.title ?? name, image: bots.avatarImage(named: name), color: bot?.meta?.color.flatMap(Color.init(hex:)))
    }

    /// "Next run in 2h" / "Overdue since 9:00" / "Paused".
    func nextRunLine(now: Date) -> (text: String, overdue: Bool)? {
        if isCompleted { return ("Completed", false) }
        if isPaused { return ("Paused", false) }
        guard let text = CronTiming.nextRunText(for: self, now: now) else { return nil }
        if text.hasPrefix("in ") { return ("Next run \(text)", false) }
        return (text, text.hasPrefix("Overdue"))
    }
}

extension CronJob.LastStatus {
    var color: Color {
        switch self {
        case .ok: .green
        case .error: .red
        case .cancelled: .orange
        case .running: .accentColor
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
    @ScaledMetric(relativeTo: .body) private var dotSize = 8
    @ScaledMetric(relativeTo: .body) private var badgeSize = 18
    @ScaledMetric(relativeTo: .body) private var gutterWidth = 14
    @ScaledMetric(relativeTo: .body) private var gutterHeight = 22

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            gutter
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    titleLine(lineLimit: 3)
                    scheduleLine
                    nextRunLine
                    ageLine
                }
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    titleLine(lineLimit: 1)
                    scheduleLine
                    nextRunLine
                }
                Spacer(minLength: Theme.Spacing.s)
                ageLine
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private func titleLine(lineLimit: Int) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(job.displayName)
                .font(.body.weight(.semibold))
                .foregroundStyle(job.isPaused ? .secondary : .primary)
                .lineLimit(lineLimit)
            if let agent {
                AvatarView(name: agent.name, image: agent.image, color: agent.color, size: badgeSize)
                    .accessibilityIdentifier("cron.row.agent")
            }
        }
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
        job.lastRunAt.map { CronTiming.ago($0, now: now) }
    }

    private var status: CronJob.LastStatus? {
        running ? .running : job.lastStatus
    }

    private var gutter: some View {
        ZStack {
            if let status {
                StatusDot(color: status.color, pulsing: status == .running, size: dotSize)
                    .accessibilityIdentifier("cron.row.status.\(status.title.lowercased())")
            }
        }
        .frame(width: gutterWidth, height: gutterHeight)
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
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            Color.clear.frame(width: 14, height: 22)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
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
