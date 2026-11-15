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
        case .ok: Color(red: 0.247, green: 0.725, blue: 0.314)
        case .error: Color(red: 1, green: 0.42, blue: 0.369)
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

/// One scheduled job as a line of a timetable: the next run's time with its countdown under it in a column of fixed width,
/// then the name and the schedule in words (with the agent's badge), and on the trailing edge the last run's result and age.
/// Paused and completed jobs say so where the countdown goes.
struct CronRow: View {
    var job: CronJob
    @Environment(\.listWidth) private var listWidth
    var now: Date
    var running: Bool
    var agent: AgentBadge?
    /// Keeps the row's line count while it is on screen. Without one the row is laid out for what it holds. Not part of
    /// what the row shows (a reference).
    var shapes: RowShapes<String, CronRowShape>?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var slotWidth: CGFloat = 54

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let shape = shape
        return Group {
            if isLargeText {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                        slot
                        Spacer(minLength: Theme.Spacing.s)
                        trailing
                    }
                    name.lineLimit(3)
                    detail.lineLimit(shape.detail, reservesSpace: true)
                }
            } else {
                HStack(alignment: .center, spacing: 14) {
                    slot.frame(width: slotWidth, alignment: .leading)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        name.lineLimit(1)
                        detail.lineLimit(shape.detail, reservesSpace: true)
                    }
                    Spacer(minLength: 0)
                    trailing
                }
            }
        }
        .frame(minHeight: 68)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .onAppear { shapes?.appeared(job.id, size: dynamicTypeSize) }
        .onDisappear { shapes?.disappeared(job.id, size: dynamicTypeSize) }
    }

    /// The row's line count: the one it is pinned to while on screen, else that of what it holds now.
    private var shape: CronRowShape {
        guard let shapes else { return idealShape }
        return shapes.shape(for: job.id, size: dynamicTypeSize) { idealShape }
    }

    /// The lines the schedule in words needs at the width beside the time column.
    private var idealShape: CronRowShape {
        _ = listWidth
        let beside = isLargeText ? 0 : slotWidth + 14
        let width = RowText.rowWidth - beside
        let lines = RowText.lines(job.scheduleText, font: RowText.footnote(), width: width, limit: isLargeText ? 4 : 2)
        return CronRowShape(detail: max(lines, 1))
    }

    /// The next run: its time and the countdown under it ("overdue" in red). Without a time (paused, completed, running) the
    /// line that says why stands under a dash.
    private var slot: some View {
        let late = nextLine?.overdue == true
        let (top, bottom) = slotTexts
        return VStack(alignment: isLargeText ? .trailing : .leading, spacing: 0) {
            Text(top)
                .font(Font.meta(.callout).weight(.medium))
                .foregroundStyle(late ? Theme.dangerInk : (dimmed ? Theme.ink3 : Theme.ink))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                // A paused job puts a pause glyph where the time goes; the hidden dash keeps the line's height.
                .opacity(pausedGlyph ? 0 : 1)
                .overlay(alignment: .leading) {
                    if pausedGlyph {
                        Image(systemName: "pause.fill").font(.caption).foregroundStyle(Theme.ink3)
                            .accessibilityHidden(true)
                    }
                }
            Text(bottom)
                .font(Font.meta(.caption2))
                .foregroundStyle(late ? Theme.dangerInk : Theme.ink3)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    /// Paused and completed jobs have no time: their column is dim.
    private var dimmed: Bool { !running && (job.isPaused || job.isCompleted) }
    private var pausedGlyph: Bool { !running && job.isPaused && !job.isCompleted }

    private var slotTexts: (String, String) {
        if running { return ("—", "running") }
        if job.isCompleted { return ("—", "done") }
        if job.isPaused { return ("—", "paused") }
        switch CronTiming.nextRun(for: job, now: now) {
        case let .overdue(since)?: return (CronText.slot(since, now: now), "overdue")
        case let .upcoming(date)?:
            // Later than today: the day leads, the time of day stands under it.
            if Calendar.current.isDate(date, inSameDayAs: now) {
                return (CronText.slot(date, now: now), RelativeTimeFormatter().until(date, now: now))
            }
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            return (CronText.slot(date, now: now), String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0))
        case .running?: return ("—", "running")
        case nil: return ("—", " ")
        }
    }

    private var name: some View {
        Text(job.displayName)
            .font(.callout.weight(.semibold))
            .tracking(-0.15)
            .foregroundStyle(job.isPaused && !job.isCompleted ? Theme.ink2 : Theme.ink)
            .fadeTruncation()
    }

    /// "Weekdays at 9:00" with the agent's badge before it.
    private var detail: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.xs) {
            RowAvatar(badge: agent, baseSize: 16)
            Text(job.scheduleText).font(.footnote).foregroundStyle(Theme.ink2).fadeTruncation()
        }
    }

    /// The last run's result as a dot (green / red, the existing colors) and its age.
    @ViewBuilder private var trailing: some View {
        HStack(spacing: 6) {
            if let status {
                StatusDot(color: status.color, pulsing: status == .running, size: 7)
                    .accessibilityIdentifier("cron.row.status.\(status.title.lowercased())")
            }
            if let age {
                Text(age)
                    .font(Font.meta(.caption2))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
            }
        }
    }

    private var nextLine: (text: String, overdue: Bool)? {
        running ? ("Running now", false) : job.nextRunLine(now: now)
    }

    private var age: String? {
        job.lastRunAt.map { Self.age(of: $0, now: now) }
    }

    /// "now", "5m", "3h", then "3d" and "2w" (the board's compact ages), not dates.
    private static func age(of date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 86_400 else { return RelativeTimeFormatter().string(for: date, now: now) }
        let days = Int(seconds / 86_400)
        return days >= 7 ? "\(days / 7)w" : "\(days)d"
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
