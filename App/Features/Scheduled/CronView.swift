import HermesCore
import SwiftUI

/// Root of the Scheduled tab: the jobs of every agent as Active / Paused / Completed, with search, swipe actions and a
/// context menu. A job opens its page (`CronJobDetailView`).
struct CronView: View {
    @Bindable var model: CronViewModel
    /// Names, colors and pictures of the agents (badges).
    let bots: BotsViewModel
    let makeEditor: (CronEditorModel.Mode) -> CronEditorModel
    @State private var editor: CronEditorModel?
    /// Ages and relative times are recomputed every minute by `minuteClock`.
    @State private var now = Date()
    /// The line counts of the rows on screen: a row keeps its height while it is visible.
    @State private var shapes = RowShapes<String, CronRowShape>()
    /// The Active / Paused / Completed tab of the list.
    @State private var phase = CronJob.Phase.active

    var body: some View {
        content
            .background(Theme.ground)
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .connectionStatusTitle("Schedules")
            .navigationBarTitleDisplayMode(.large)
            // `cron.changed` keeps the list current; this loads it the first time, refreshes it when stale and backs the
            // push with a 30 s poll while the tab is on screen.
            .task { await model.watch() }
            .minuteClock($now)
            .toast($model.toast)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { editor = makeEditor(.create) } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New Job")
                        .accessibilityIdentifier("cron.new")
                }
            }
            .navigationDestination(for: CronRoute.self) { route in
                CronJobDetailView(model: model, bots: bots, jobID: route.jobID, makeEditor: makeEditor)
            }
            .cronEditorSheet($editor)
            .undoToast(model.undoWindow)
    }

    // MARK: States

    /// Which screen the tab shows; a change crossfades (loading → rows), the first appearance never animates. Rows whose
    /// agents are not known yet (a cold start with nothing cached) stay in the loading state until the Bots list has
    /// answered, so no row ever draws an avatar that then changes.
    private var stateKey: Int {
        if model.jobs.isEmpty, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, model.jobs.isEmpty { return 1 }
        if !model.jobs.isEmpty, !bots.firstPaintReleased, !bots.avatarsReady(forProfiles: model.jobs.map(\.profile)) { return 0 }
        return model.sections.isEmpty ? 2 : 3
    }

    /// The loading state is the list itself with the last launch's jobs, so the answer replaces them in place.
    @ViewBuilder private var content: some View {
        switch stateKey {
        case 1:
            EmptyStateView(
                symbol: "wifi.exclamationmark", title: "Couldn't load scheduled jobs", message: "Check your connection and try again.",
                primary: .init(title: "Try again", identifier: "cron.retry") { Task { await model.refresh() } }
            )
            .frame(maxHeight: .infinity)
            .transition(.opacity)
        case 2:
            emptyState.transition(.opacity)
        default:
            list.transition(.opacity)
        }
    }

    /// A scroll container is required for pull-to-refresh to work on an empty state.
    private var emptyState: some View {
        ScrollView {
            EmptyStateView(
                symbol: "clock", title: "No scheduled jobs yet",
                message: "Run any agent on a timer: a morning briefing, a weekly audit, a nightly backup check.",
                primary: .init(title: "New Job", identifier: "cron.empty.new") { editor = makeEditor(.create) }
            )
            .containerRelativeFrame(.vertical)
        }
        .refreshable { await model.refresh() }
        .accessibilityIdentifier("cron.empty")
    }

    // MARK: List

    /// The jobs in their sections; while loading, the last launch's jobs as `CronRow` lays them out, redacted and inert. Those
    /// rows keep no line counts (`shapes`): the live row works its own out when it replaces them in place.
    private var list: some View {
        let loading = stateKey == 0
        let sections = loading ? model.placeholderSections(now: now) : model.sections
        let groups = Self.groups(of: phase, in: sections, now: now)
        let first = groups.first?.jobs.first?.id
        return List {
            phaseBar(sections)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 4, trailing: 16))
            ForEach(groups) { group in
                if let title = group.title {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.ink2)
                        .listRowInsets(EdgeInsets(top: 18, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("cron.section.\(title.lowercased())")
                }
                ForEach(group.jobs) { job in
                    Group {
                        if loading {
                            CronRow(job: job, now: now, running: false, agent: .placeholderAvatar)
                                .placeholderRow(label: job.id == first ? "Loading scheduled jobs" : nil, identifier: "cron.skeleton")
                        } else {
                            row(for: job)
                        }
                    }
                    .rowDivider(isLast: job.id == group.jobs.last?.id, leadingInset: 68)
                    .listRowInsets(.vertical, 0)
                }
            }
            if groups.isEmpty {
                Text("No \(phase.title.lowercased()) jobs")
                    .font(.subheadline).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity).padding(.top, Theme.Spacing.xl)
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
                    .accessibilityIdentifier("cron.phase.empty")
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListHeaderHeight, 0)
        .scrollContentBackground(.hidden)
        .refreshable { await model.refresh() }
        .animation(.snappy, value: groups.flatMap { group in group.jobs.map { "\(group.id):\($0.id)" } })
        .tracksListWidth()
        .accessibilityIdentifier("cron.list")
    }

    /// Active 5 / Paused 2 / Completed: the counts are of the jobs in each phase.
    private func phaseBar(_ sections: [CronJobSection]) -> some View {
        let items = CronJob.Phase.allCases.map { phase -> (id: CronJob.Phase, title: String) in
            let count = sections.first { $0.phase == phase }?.jobs.count ?? 0
            return (phase, "\(phase.title) \(count)")
        }
        return GraphiteSegmented(items: items, selection: $phase, identifier: "cron.phase")
    }

    /// A tab's rows: the active ones by when they run (Today with what is overdue, This week, Later), the paused and
    /// completed ones as they come.
    private struct JobGroup: Identifiable {
        var id: String
        var title: String?
        var jobs: [CronJob]
    }

    private static func groups(of phase: CronJob.Phase, in sections: [CronJobSection], now: Date) -> [JobGroup] {
        let jobs = sections.first { $0.phase == phase }?.jobs ?? []
        guard phase == .active else { return jobs.isEmpty ? [] : [JobGroup(id: phase.title, title: nil, jobs: jobs)] }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        func days(_ job: CronJob) -> Int {
            guard let next = job.nextRunAt else { return .max }
            return calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: next)).day ?? .max
        }
        return [
            JobGroup(id: "today", title: "Today", jobs: jobs.filter { days($0) <= 0 }),
            JobGroup(id: "week", title: "This week", jobs: jobs.filter { (1...6).contains(days($0)) }),
            JobGroup(id: "later", title: "Later", jobs: jobs.filter { days($0) > 6 })
        ].filter { !$0.jobs.isEmpty }
    }

    private func row(for job: CronJob) -> some View {
        NavigationLink(value: CronRoute(jobID: job.id)) {
            CronRow(job: job, now: now, running: model.isRunning(job), agent: bots.avatarBadge(forProfile: job.profile), shapes: shapes)
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .accessibilityIdentifier("cron.row.\(job.id)")
        // Full swipe runs the first action, Delete: the row goes once, and "Job deleted · Undo" offers it back.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                model.delete(job)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(Theme.dynamic(light: 0xC4281C, dark: 0xC4281C))
            if !job.isCompleted {
                Button {
                    Task { await model.togglePause(job) }
                } label: {
                    Label(job.isPaused ? "Resume" : "Pause", systemImage: job.isPaused ? "play.fill" : "pause.fill")
                }
                .tint(.gray)
            }
        }
        .contextMenu {
            if !job.isCompleted {  // the server refuses to trigger a terminal job (409)
                Button {
                    Task { await model.runNow(job) }
                } label: {
                    Label("Run Now", systemImage: "play.circle")
                }
                .disabled(model.isRunning(job))
            }
            if !job.isCompleted {
                Button {
                    Task { await model.togglePause(job) }
                } label: {
                    Label(job.isPaused ? "Resume" : "Pause", systemImage: job.isPaused ? "play.fill" : "pause.fill")
                }
            }
            Button {
                editor = makeEditor(.edit(job))
            } label: {
                Label("Edit…", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive) {
                model.delete(job)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}

extension View {
    /// The job editor as a sheet over this screen.
    func cronEditorSheet(_ editor: Binding<CronEditorModel?>) -> some View {
        sheet(item: editor) { model in
            CronEditorView(model: model)
        }
    }
}

extension CronJob.Phase {
    var title: String {
        switch self {
        case .active: "Active"
        case .paused: "Paused"
        case .completed: "Completed"
        }
    }
}
