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
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let job {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") { editor = makeEditor(.edit(job)) }
                        .accessibilityIdentifier("cron.detail.edit")
                }
            }
        }
        .task(id: jobID) {
            if let job { await model.loadRuns(for: job) }
        }
        .task { await model.watch() }
        .minuteClock($now)
        .toast($model.toast)
        .cronEditorSheet($editor)
        .accessibilityIdentifier("cron.detail")
    }

    private func content(_ job: CronJob) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero(job)
                tiles(job)
                actions(job)
                facts(job)
                promptSection(job)
                history(job)
                dangerZone(job)
            }
            .frame(maxWidth: Theme.Layout.columnWidth)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, 10)
            .padding(.bottom, Theme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.ground)
        .refreshable {
            await model.refresh()
            await model.loadRuns(for: job)
        }
    }

    // MARK: Hero and tiles

    /// The agent's chip with its handle and the job's state, the name and the schedule in words.
    private func hero(_ job: CronJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RowAvatar(badge: bots.avatarBadge(forProfile: job.profile), baseSize: 18)
                Text("\(handle(of: job)) · \(stateWord(job))")
                    .font(Font.meta(.caption)).foregroundStyle(Theme.ink2)
                    .accessibilityIdentifier("cron.detail.state")
            }
            Text(job.displayName)
                .font(.system(.title, weight: .bold))
                .tracking(-0.6)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(job.scheduleText)
                .font(.callout)
                .foregroundStyle(Theme.ink2)
                .accessibilityIdentifier("cron.detail.schedule")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func handle(of job: CronJob) -> String {
        let bot = ProfileScope.normalized(job.profile).flatMap { bots.bot(named: $0) } ?? bots.bots.first(where: \.isDefault)
        return bot.map { BotMentions.handle(of: $0) } ?? "hermes"
    }

    private func stateWord(_ job: CronJob) -> String {
        if model.isRunning(job) { return "running" }
        if job.isCompleted { return "completed" }
        return job.isPaused ? "paused" : "active"
    }

    private func tiles(_ job: CronJob) -> some View {
        let failed = job.lastStatus == .error
        let overdue = job.nextRunLine(now: now)?.overdue == true
        let next = nextRunParts(job)
        let last = lastRunParts(job)
        return HStack(alignment: .top, spacing: 10) {
            tile(
                "Next run", value: next.value, valueMono: next.mono, sub: next.sub, subMono: false,
                tint: overdue ? Theme.dangerInk : (job.isPaused ? Theme.ink2 : nil),
                glyph: job.isPaused && !job.isCompleted ? "pause.fill" : nil
            )
            tile(
                "Last run", value: last.value, valueMono: false, sub: last.sub, subMono: true,
                tint: failed ? Theme.dangerInk : nil, failed: failed,
                dot: job.isCompleted && !failed ? job.lastStatus?.color : nil
            )
                .accessibilityIdentifier("cron.detail.lastRun")
        }
    }

    private func tile(
        _ title: String,
        value: String,
        valueMono: Bool,
        sub: String,
        subMono: Bool,
        tint: Color?,
        failed: Bool = false,
        glyph: String? = nil,
        dot: Color? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(tint ?? Theme.ink2)
            HStack(spacing: 8) {
                if let glyph { Image(systemName: glyph).font(.footnote).accessibilityHidden(true) }
                if let dot { Circle().fill(dot).frame(width: 8, height: 8).accessibilityHidden(true) }
                Text(value)
                    .font(valueMono ? Font.meta(.title3).weight(.medium) : Font.title3.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(tint ?? Theme.ink)
            Text(sub)
                .font(subMono ? Font.meta(.caption) : Font.footnote)
                .foregroundStyle(Theme.ink2)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(14)
        .background(failed ? Theme.failedTile : Theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(failed ? Theme.failedTileBorder : Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    /// The next run as a time (SF Mono) with the day under it, or the word that says why there is none.
    private func nextRunParts(_ job: CronJob) -> (value: String, mono: Bool, sub: String) {
        if model.isRunning(job) { return ("Running", false, "now") }
        if job.isCompleted { return ("None", false, "Schedule completed") }
        if job.isPaused {
            guard let next = job.nextRunAt else { return ("Paused", false, "Runs on resume") }
            let calendar = Calendar.current
            let clock = String(format: "%02d:%02d", calendar.component(.hour, from: next), calendar.component(.minute, from: next))
            return ("Paused", false, "Runs \(clock) on resume")
        }
        guard let next = job.nextRunAt else { return ("None", false, "scheduled") }
        let slot = CronText.slot(next, now: now)
        let calendar = Calendar.current
        let clock = String(format: "%02d:%02d", calendar.component(.hour, from: next), calendar.component(.minute, from: next))
        if job.nextRunLine(now: now)?.overdue == true { return (clock, true, "Overdue") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: next)).day ?? 0
        switch days {
        case 0: return (clock, true, "Today")
        case 1: return (clock, true, "Tomorrow")
        default: return (clock, true, slot)
        }
    }

    /// "Failed" / "Succeeded" with the start and duration under it.
    private func lastRunParts(_ job: CronJob) -> (value: String, sub: String) {
        guard let last = job.lastRunAt else { return ("No runs yet", " ") }
        let status = model.isRunning(job) ? CronJob.LastStatus.running : job.lastStatus
        let when = CronText.dayClock(last, now: now)
        let duration = model.runHistory(for: job.id).runs.first?.duration.map { " · " + CronText.duration($0) } ?? ""
        return (status?.title ?? "Ran", when + duration)
    }

    // MARK: Actions

    @ViewBuilder private func actions(_ job: CronJob) -> some View {
        let running = model.isRunning(job)
        HStack(spacing: 8) {
            if running {
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView().tint(Theme.working)
                    Text("Running now…").foregroundStyle(Theme.ink2)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("cron.detail.running")
            } else if job.isCompleted {
                // The dashboard API cannot re-arm a terminal job (trigger refuses it, an edit returns 400;
                // `rearm_oneshot` is CLI-only), so the board's Run Again / Reschedule… would always fail.
                Text("Completed jobs can be re-armed on the host with `hermes cron resume`.")
                    .font(.footnote).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("cron.detail.completedNote")
            } else if job.isPaused {
                resumeButton(job, signal: true)
                runButton(job, title: "Run Now", symbol: "play.circle", signal: false)
            } else {
                runButton(job, title: "Run Now", symbol: "play.fill", signal: true)
                resumeButton(job, signal: false)
            }
        }
    }

    private func runButton(_ job: CronJob, title: String, symbol: String, signal: Bool) -> some View {
        Button {
            Task { await model.runNow(job) }
        } label: {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(.graphite(signal ? .signal : .fill))
        .accessibilityIdentifier("cron.detail.runNow")
    }

    /// Pause, or Resume for a paused job.
    private func resumeButton(_ job: CronJob, signal: Bool) -> some View {
        Button {
            Task { await model.togglePause(job) }
        } label: {
            Label(job.isPaused ? "Resume" : "Pause", systemImage: job.isPaused ? "play.fill" : "pause.fill")
        }
        .buttonStyle(.graphite(signal ? .signal : .fill))
        .disabled(model.changing.contains(job.id))
        .accessibilityIdentifier("cron.detail.pause")
    }

    /// Cancel Run (while it runs) and Delete: the page's destructive actions, under everything else.
    @ViewBuilder private func dangerZone(_ job: CronJob) -> some View {
        let running = model.isRunning(job)
        GraphiteCard {
            if running {
                Button(role: .destructive) {
                    Task { await model.cancel(job) }
                } label: {
                    GraphiteRow(title: "Cancel Run", titleColor: Theme.dangerInk) {}
                }
                .buttonStyle(.plain)
                .disabled(model.cancelling.contains(job.id))
                .accessibilityIdentifier("cron.detail.cancel")
            }
            Button(role: .destructive) {
                // The page closes, and the list offers the job back ("Job deleted · Undo") before the server is asked.
                model.delete(closing: job)
                dismiss()
            } label: {
                GraphiteRow(title: "Delete Job", titleColor: Theme.dangerInk) {}
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cron.detail.delete")
        }
    }

    // MARK: Facts

    private func facts(_ job: CronJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            GraphiteCard {
                if !job.isScriptOnly {
                    factRow("Model", job.model.map(ModelDisplayName.displayName) ?? "Server default", mono: true)
                }
                factRow("Deliver to", Self.deliverTitle(job.deliver), mono: false)
                if job.isScriptOnly, let script = job.script { factRow("Script", script, mono: true) }
            }
            if job.lastStatus == .error, let failure = job.failureText {
                Text(failure)
                    .font(.footnote).foregroundStyle(Theme.dangerInk)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("cron.detail.error")
            }
        }
    }

    private func factRow(_ label: String, _ value: String, mono: Bool) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.subheadline).foregroundStyle(Theme.ink2).frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .font(mono ? Font.meta(.footnote) : Font.subheadline)
                .foregroundStyle(Theme.ink)
                .lineLimit(1).fadeTruncation()
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 46)
    }

    // MARK: Prompt

    @ViewBuilder private func promptSection(_ job: CronJob) -> some View {
        let prompt = job.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    GraphiteHeader("Prompt")
                    Spacer()
                    if prompt.count > 80 || prompt.contains("\n") {
                        Button(promptExpanded ? "Show less" : "Show all") {
                            withAnimation(.snappy) { promptExpanded.toggle() }
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.signalInk)
                        .accessibilityIdentifier("cron.detail.promptToggle")
                    }
                }
                .padding(.horizontal, 4)
                Text(prompt)
                    .font(.subheadline)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(promptExpanded ? nil : 2)
                    .fadeTruncation()
                    .textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairline, lineWidth: 1))
                    .accessibilityIdentifier("cron.detail.prompt")
            }
        }
    }

    // MARK: History

    @ViewBuilder private func history(_ job: CronJob) -> some View {
        let history = model.runHistory(for: job.id)
        VStack(alignment: .leading, spacing: 8) {
            GraphiteHeader("Run history").padding(.horizontal, 4)
            GraphiteCard {
                if history.isLoading && !history.loaded {
                    ForEach(0..<3, id: \.self) { _ in CronRunSkeletonRow() }
                } else if history.failed {
                    HStack {
                        Text("Couldn't load the runs.").foregroundStyle(Theme.ink2)
                        Spacer()
                        Button("Try again") { Task { await model.loadRuns(for: job) } }
                            .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 46)
                } else if history.runs.isEmpty {
                    Text(history.loaded ? "No runs yet" : " ")
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                        .accessibilityIdentifier("cron.runs.empty")
                } else {
                    ForEach(history.runs) { run in runRow(run) }
                }
            }
            if history.runs.contains(where: { !$0.hasTranscript }) {
                Text("Script runs have no transcript; the list shows the start of their output.")
                    .font(.caption).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder private func runRow(_ run: CronRun) -> some View {
        if run.hasTranscript {
            NavigationLink(value: ChatTarget.session(run.session)) {
                CronRunRow(run: run, now: now)
            }
            .buttonStyle(.plain)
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
        case .completed: Color(red: 0.247, green: 0.725, blue: 0.314)
        case .failed: Color(red: 1, green: 0.42, blue: 0.369)
        case .cancelled, .missed: .orange
        case .running: Theme.working
        case .unknown: .gray
        }
    }

    var title: String {
        switch self {
        case .completed: "Succeeded"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .missed: "Missed"
        case .running: "Running"
        case .unknown: "Unknown"
        }
    }
}

/// One run: status dot, outcome with its duration, the start time and a chevron when it opens a transcript; script runs
/// show the start of their output under it.
struct CronRunRow: View {
    let run: CronRun
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Circle().fill(run.status.color).frame(width: 8, height: 8)
                Text(detailText).font(.subheadline).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
                Text(startText).font(Font.meta(.caption)).foregroundStyle(Theme.ink3).lineLimit(1)
                if run.hasTranscript { GraphiteChevron() }
            }
            if !run.hasTranscript, let output = run.output {
                Text(output).font(Font.meta(.caption)).foregroundStyle(Theme.ink3).lineLimit(3).textSelection(.enabled)
                    .padding(.leading, 18)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var startText: String {
        guard let started = run.startedAt else { return "Run" }
        return CronText.stamp(started)
    }

    private var detailText: String {
        var parts = [run.status.title]
        if let duration = run.duration { parts.append(CronText.duration(duration)) }
        return parts.joined(separator: " · ")
    }
}

/// Placeholder run row with the height of `CronRunRow`.
struct CronRunSkeletonRow: View {
    var body: some View {
        HStack(spacing: 10) {
            Circle().frame(width: 8, height: 8)
            Text("Succeeded · 52s").font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Text("Nov 13 07:30").font(Font.meta(.caption))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 46)
        .redacted(reason: .placeholder)
        .shimmering()
        .accessibilityHidden(true)
    }
}
