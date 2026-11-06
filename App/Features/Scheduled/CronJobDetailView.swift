import HermesCore
import SwiftUI

/// One scheduled job: its facts, the actions on it, the prompt and the history of its runs. A run that left a transcript
/// opens in the normal chat screen.
struct CronJobDetailView: View {
    @Bindable var model: CronViewModel
    let bots: BotsViewModel
    let jobID: String
    let makeEditor: (CronEditorModel.Mode) -> CronEditorModel
    @State private var editor: CronEditorModel?
    @State private var deleting: CronJob?
    @State private var promptExpanded = false
    @State private var now = Date()
    @Environment(\.dismiss) private var dismiss

    private var job: CronJob? { model.job(id: jobID) }

    var body: some View {
        Group {
            if let job {
                content(job)
            } else {
                ContentUnavailableView(
                    "This job no longer exists", systemImage: "clock.arrow.circlepath",
                    description: Text("It may have been deleted elsewhere.")
                )
            }
        }
        .navigationTitle(job?.displayName ?? "Job")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: jobID) {
            if let job { await model.loadRuns(for: job) }
        }
        .task { await model.watch() }
        .minuteClock($now)
        .toast($model.toast)
        .cronEditorSheet($editor)
        .cronDeleteConfirmation($deleting) { job in
            Task {
                if await model.delete(job) { dismiss() }
            }
        }
        .accessibilityIdentifier("cron.detail")
    }

    private func content(_ job: CronJob) -> some View {
        List {
            facts(job)
            actions(job)
            promptSection(job)
            history(job)
        }
        .refreshable {
            await model.refresh()
            await model.loadRuns(for: job)
        }
    }

    // MARK: Facts

    private func facts(_ job: CronJob) -> some View {
        let running = model.isRunning(job)
        return Section {
            LabeledContent("Status") {
                Text(running ? "Running" : Self.stateTitle(job))
                    .foregroundStyle(running ? Color.accentColor : .secondary)
            }
            .accessibilityIdentifier("cron.detail.state")
            LabeledContent("Schedule") {
                Text(job.scheduleText).multilineTextAlignment(.trailing)
            }
            .accessibilityIdentifier("cron.detail.schedule")
            LabeledContent("Next run") {
                Text(nextRunText(job)).foregroundStyle(job.nextRunLine(now: now)?.overdue == true ? .orange : .secondary)
            }
            LabeledContent("Last run") {
                HStack(spacing: Theme.Spacing.xs) {
                    if let status = job.lastStatus {
                        StatusDot(color: status.color, pulsing: status == .running, size: 7)
                    }
                    Text(lastRunText(job)).multilineTextAlignment(.trailing)
                }
            }
            .accessibilityIdentifier("cron.detail.lastRun")
            if job.lastStatus == .error, let failure = job.failureText {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("cron.detail.error")
            }
            LabeledContent("Deliver to") { Text(Self.deliverTitle(job.deliver)) }
            if !job.isScriptOnly {
                LabeledContent("Model") {
                    Text(job.model.map(ModelDisplayName.displayName) ?? "Default (global model)")
                        .multilineTextAlignment(.trailing)
                }
            }
            if let name = ProfileScope.normalized(job.profile) {
                LabeledContent("Agent") { Text(bots.bot(named: name)?.title ?? name) }
            }
        }
    }

    private func nextRunText(_ job: CronJob) -> String {
        if job.isCompleted { return "Completed" }
        if job.isPaused { return "Paused" }
        guard let next = job.nextRunAt else { return "None scheduled" }
        guard let line = job.nextRunLine(now: now) else { return "—" }
        if line.overdue || model.isRunning(job) { return line.text }
        return "\(RelativeTimeFormatter().until(next, now: now)) · \(CronText.clock(next, now: now))"
    }

    private func lastRunText(_ job: CronJob) -> String {
        guard let last = job.lastRunAt else { return "No runs yet" }
        let when = RelativeTimeFormatter().string(for: last, now: now, style: .ago)
        guard let status = job.lastStatus, status != .running else { return when }
        return "\(status.title) · \(when)"
    }

    // MARK: Actions

    private func actions(_ job: CronJob) -> some View {
        let running = model.isRunning(job)
        return Section {
            if running {
                HStack(spacing: Theme.Spacing.m) {
                    ProgressView()
                    Text("Running now…").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("cron.detail.running")
                Button(role: .destructive) {
                    Task { await model.cancel(job) }
                } label: {
                    Label("Cancel Run", systemImage: "stop.circle")
                }
                .disabled(model.cancelling.contains(job.id))
                .accessibilityIdentifier("cron.detail.cancel")
            } else {
                Button {
                    Task { await model.runNow(job) }
                } label: {
                    Label("Run Now", systemImage: "play.circle")
                }
                .accessibilityIdentifier("cron.detail.runNow")
            }
            Button {
                Task { await model.togglePause(job) }
            } label: {
                Label(job.isPaused ? "Resume" : "Pause", systemImage: job.isPaused ? "play.fill" : "pause.fill")
            }
            .disabled(model.changing.contains(job.id))
            .accessibilityIdentifier("cron.detail.pause")
            Button {
                editor = makeEditor(.edit(job))
            } label: {
                Label("Edit…", systemImage: "pencil")
            }
            .accessibilityIdentifier("cron.detail.edit")
            Button(role: .destructive) {
                deleting = job
            } label: {
                Label("Delete…", systemImage: "trash")
            }
            .accessibilityIdentifier("cron.detail.delete")
        }
    }

    // MARK: Prompt

    @ViewBuilder private func promptSection(_ job: CronJob) -> some View {
        let prompt = job.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty || job.script != nil {
            Section("Prompt") {
                if job.isScriptOnly, let script = job.script {
                    LabeledContent("Script") { Text(script).font(.footnote.monospaced()) }
                }
                if !prompt.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        Text(prompt)
                            .lineLimit(promptExpanded ? nil : 4)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("cron.detail.prompt")
                        if prompt.count > 160 || prompt.contains("\n") {
                            Button(promptExpanded ? "Show less" : "Show more") {
                                withAnimation(.snappy) { promptExpanded.toggle() }
                            }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("cron.detail.promptToggle")
                        }
                    }
                }
            }
        }
    }

    // MARK: History

    @ViewBuilder private func history(_ job: CronJob) -> some View {
        let history = model.runHistory(for: job.id)
        Section {
            if history.isLoading && !history.loaded {
                ForEach(0..<3, id: \.self) { _ in CronRunSkeletonRow() }
            } else if history.failed {
                HStack {
                    Text("Couldn't load the runs.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Try again") { Task { await model.loadRuns(for: job) } }
                        .buttonStyle(.borderless)
                }
            } else if history.runs.isEmpty {
                Text(history.loaded ? "No runs yet" : " ")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cron.runs.empty")
            } else {
                ForEach(history.runs) { run in runRow(run) }
            }
        } header: {
            Text("Run history")
        } footer: {
            if history.runs.contains(where: { !$0.hasTranscript }) {
                Text("Script runs have no transcript; the list shows the start of their output.")
            }
        }
    }

    @ViewBuilder private func runRow(_ run: CronRun) -> some View {
        if run.hasTranscript {
            NavigationLink(value: ChatTarget.session(run.session)) {
                CronRunRow(run: run, now: now)
            }
            .accessibilityIdentifier("cron.run.\(run.id)")
        } else {
            CronRunRow(run: run, now: now)
                .accessibilityIdentifier("cron.run.\(run.id)")
        }
    }

    // MARK: Text

    private static func stateTitle(_ job: CronJob) -> String {
        if job.isCompleted { return "Completed" }
        if job.isPaused { return "Paused" }
        return job.state == "error" ? "Error" : "Scheduled"
    }

    static func deliverTitle(_ id: String) -> String {
        switch id {
        case "local": return "Local (save only)"
        case "origin": return "Origin chat"
        default:
            if id.hasPrefix("bot-chat:") { return "Bot Chat (\(id.dropFirst("bot-chat:".count)))" }
            return id
        }
    }
}

extension CronRunStatus {
    var color: Color {
        switch self {
        case .completed: .green
        case .failed: .red
        case .cancelled, .missed: .orange
        case .running: Theme.working
        case .unknown: .gray
        }
    }

    var title: String {
        switch self {
        case .completed: "Completed"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .missed: "Missed"
        case .running: "Running"
        case .unknown: "Unknown"
        }
    }
}

/// One run: status dot, start time, outcome and duration; script runs show the start of their output.
struct CronRunRow: View {
    let run: CronRun
    let now: Date

    @ScaledMetric(relativeTo: .body) private var dotSize = 8
    @ScaledMetric(relativeTo: .body) private var gutterWidth = 14
    @ScaledMetric(relativeTo: .body) private var gutterHeight = 22

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            StatusDot(color: run.status.color, pulsing: run.isRunning, size: dotSize)
                .frame(width: gutterWidth, height: gutterHeight)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(startText)
                    .font(.body)
                Text(detailText)
                    .font(.subheadline)
                    .foregroundStyle(run.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                if !run.hasTranscript, let output = run.output {
                    Text(output)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var startText: String {
        guard let started = run.startedAt else { return "Run" }
        return "\(CronText.clock(started, now: now)) · \(RelativeTimeFormatter().string(for: started, now: now, style: .ago))"
    }

    private var detailText: String {
        var parts = [run.status.title]
        if let duration = run.duration { parts.append(CronText.duration(duration)) }
        if !run.hasTranscript { parts.append("script output") }
        return parts.joined(separator: " · ")
    }
}

/// Placeholder run row with the text styles (and so the height) of `CronRunRow`.
struct CronRunSkeletonRow: View {
    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            Color.clear.frame(width: 14, height: 22)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("Nov 5, 23:01 · 5m ago").font(.body)
                Text("Completed · 5s").font(.subheadline)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .redacted(reason: .placeholder)
        .shimmering()
        .accessibilityHidden(true)
    }
}
