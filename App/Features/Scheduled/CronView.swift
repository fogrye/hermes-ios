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
    @State private var deleting: CronJob?
    /// Ages and relative times are recomputed every minute by `minuteClock`.
    @State private var now = Date()
    /// The line counts of the rows on screen: a row keeps its height while it is visible.
    @State private var shapes = RowShapes<String, CronRowShape>()

    var body: some View {
        content
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .navigationTitle("Schedules")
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
            .cronDeleteConfirmation($deleting) { job in
                Task { await model.delete(job) }
            }
    }

    // MARK: States

    /// Which screen the tab shows; a change crossfades (skeleton → rows), the first appearance never animates. Rows whose
    /// agents are not known yet (a cold start with nothing cached) stay behind the skeleton until the Bots list has
    /// answered, so no row ever draws an avatar that then changes.
    private var stateKey: Int {
        if model.jobs.isEmpty, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, model.jobs.isEmpty { return 1 }
        if !model.jobs.isEmpty, !bots.firstPaintReleased, !bots.avatarsReady(forProfiles: model.jobs.map(\.profile)) { return 0 }
        return model.sections.isEmpty ? 2 : 3
    }

    @ViewBuilder private var content: some View {
        switch stateKey {
        case 0:
            skeleton.transition(.opacity)
        case 1:
            ContentUnavailableView {
                Label("Couldn't load scheduled jobs", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await model.refresh() } }
                    .buttonStyle(.glass)
            }
            .transition(.opacity)
        case 2:
            emptyState.transition(.opacity)
        default:
            list.transition(.opacity)
        }
    }

    private var skeleton: some View {
        List {
            ForEach(0..<8, id: \.self) { index in
                CronSkeletonRow().rowDivider(isLast: index == 7)
            }
        }
        .listStyle(.plain)
        .scrollDisabled(true)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Loading scheduled jobs")
        .accessibilityIdentifier("cron.skeleton")
    }

    /// A scroll container is required for pull-to-refresh to work on an empty state.
    private var emptyState: some View {
        ScrollView {
            ContentUnavailableView {
                Label("No scheduled jobs yet", systemImage: "clock.arrow.circlepath")
            } description: {
                Text("Jobs run Hermes on a schedule: a morning briefing, a weekly review, a check every 15 minutes.")
            } actions: {
                Button { editor = makeEditor(.create) } label: { Text("New Job").onAccentLabel() }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("cron.empty.new")
            }
            .containerRelativeFrame(.vertical)
        }
        .refreshable { await model.refresh() }
        .accessibilityIdentifier("cron.empty")
    }

    // MARK: List

    private var list: some View {
        let sections = model.sections
        return List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.jobs) { job in
                        row(for: job)
                            .rowDivider(isLast: job.id == section.jobs.last?.id)
                    }
                } header: {
                    Text(section.title)
                        .contentListHeader()
                        .accessibilityIdentifier("cron.section.\(section.title.lowercased())")
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await model.refresh() }
        .animation(.snappy, value: sections.flatMap { section in section.jobs.map { "\(section.phase):\($0.id)" } })
        .accessibilityIdentifier("cron.list")
    }

    private func row(for job: CronJob) -> some View {
        NavigationLink(value: CronRoute(jobID: job.id)) {
            CronRow(job: job, now: now, running: model.isRunning(job), agent: bots.avatarBadge(forProfile: job.profile), shapes: shapes)
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .accessibilityIdentifier("cron.row.\(job.id)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleting = job
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                Task { await model.togglePause(job) }
            } label: {
                Label(job.isPaused ? "Resume" : "Pause", systemImage: job.isPaused ? "play.fill" : "pause.fill")
            }
            .tint(job.isPaused ? .green : .orange)
        }
        .contextMenu {
            Button {
                Task { await model.runNow(job) }
            } label: {
                Label("Run Now", systemImage: "play.circle")
            }
            .disabled(model.isRunning(job))
            Button {
                Task { await model.togglePause(job) }
            } label: {
                Label(job.isPaused ? "Resume" : "Pause", systemImage: job.isPaused ? "play.fill" : "pause.fill")
            }
            Button {
                editor = makeEditor(.edit(job))
            } label: {
                Label("Edit…", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive) {
                deleting = job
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

    /// "Delete cron job?" before a job is removed.
    func cronDeleteConfirmation(_ job: Binding<CronJob?>, delete: @escaping (CronJob) -> Void) -> some View {
        confirmationDialog(
            "Delete cron job?",
            isPresented: Binding(get: { job.wrappedValue != nil }, set: { if !$0 { job.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: job.wrappedValue
        ) { job in
            Button("Delete", role: .destructive) { delete(job) }
                .accessibilityIdentifier("cron.delete.confirm")
        } message: { job in
            Text("This will remove \(job.displayName) permanently. It will stop firing immediately.")
        }
    }
}
