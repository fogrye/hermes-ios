import HermesCore
import SwiftUI

/// Root of the Chats tab: pinned + date-grouped (or project-grouped) sessions with search, swipe actions and context menus.
struct ChatListView: View {
    @Bindable var model: ChatListViewModel
    /// Names, colors and pictures of the agents (badges and the "New Chat with…" menu).
    let bots: BotsViewModel
    /// The project tree behind "Group by → Project", the default project of new chats and moving chats.
    @Bindable var projects: ProjectsModel
    /// Pushes a chat screen on this tab's stack.
    var open: (ChatTarget) -> Void
    @State private var renaming: SessionSummary?
    @State private var deleting: SessionSummary?
    @State private var moving: SessionSummary?
    /// "New Chat in…": the agent whose chat is about to start (the Run In sheet is up).
    @State private var runInRequest: RunInRequest?
    /// Ages and date sections are recomputed every minute (and on midnight rollover) by `minuteClock`.
    @State var now = Date() // swiftlint:disable:this private_swiftui_state - read by the grouped rows in ChatListView+Projects
    @State private var isSearching = false
    /// The line counts of the rows on screen: a row keeps its height while it is visible.
    @State private var shapes = RowShapes<SessionKey, SessionRowShape>()
    @Environment(\.awaitingInput) var awaitingInput
    @Environment(\.chatPreviews) var previews
    @Environment(\.runningTools) var runningTools
    @Environment(\.openProject) var openProject

    var body: some View {
        content
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .navigationTitle("Chats")
            // `.always` plus a large title left the title collapsed (inline, the list 52 pt too high) on some cold launches;
            // the field under the large title scrolls away with the list instead.
            .searchable(
                text: $model.searchText, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search sessions"
            )
            .onChange(of: model.searchRequests) { isSearching = true }
            .toolbar { projectsButton }
            .safeAreaInset(edge: .top, spacing: 0) { groupingControl }
            .overlay(alignment: .bottomTrailing) { newChatButton }
            .contentMargins(.bottom, 72, for: .scrollContent)
            .task { await model.revalidate() }
            .task { await projects.revalidate() }
            .minuteClock($now)
            .toast($model.toast)
            .toast($projects.toast)
            .sheet(item: $renaming) { session in
                RenameSheet(session: session) { title in
                    Task { await model.rename(session, to: title) }
                }
            }
            .sheet(item: $moving) { session in
                WorkspacePickerSheet(
                    model: WorkspacePickerModel(projects: projects, profile: session.profile, mode: .move(currentFolder: session.cwd)),
                    title: "Move to Project"
                ) { choice in
                    guard let choice else { return }
                    Task { await projects.move(session, to: choice) }
                }
            }
            .sheet(item: $runInRequest) { request in
                WorkspacePickerSheet(
                    model: WorkspacePickerModel(projects: projects, profile: request.profile, mode: .runIn),
                    title: "Run In"
                ) { choice in
                    open(.newChat(profile: request.profile, workspace: choice))
                }
            }
            .confirmationDialog(
                "Delete session?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { session in
                Button("Delete", role: .destructive) {
                    Task { await model.delete(session) }
                }
            } message: { session in
                Text("This will permanently delete “\(session.displayTitle)”. This cannot be undone.")
            }
    }

    // MARK: Toolbar

    /// The Projects screen (stored projects, New Project, repositories on the host). Withdrawn on a host without projects.
    @ToolbarContentBuilder private var projectsButton: some ToolbarContent {
        if projects.isSupported {
            ToolbarItem(placement: .topBarTrailing) {
                Button { openProject(.projects) } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("Projects")
                .accessibilityIdentifier("chats.projects")
            }
        }
    }

    /// "Date | Projects": how the list is grouped, as a segmented control in reach instead of a menu item. It exists whenever the
    /// account has a project (known in the first frame from the cached tree) and never while a search shows its flat result.
    @ViewBuilder private var groupingControl: some View {
        if projects.hasProjects, !model.isSearching {
            Picker("Group by", selection: $projects.grouping) {
                Text("Date").tag(ChatGrouping.date)
                    .accessibilityIdentifier("chats.group.date")
                Text("Projects").tag(ChatGrouping.project)
                    .accessibilityIdentifier("chats.group.project")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.xs)
            .accessibilityIdentifier("chats.group")
        }
    }

    /// A floating glass button above the tab bar, within thumb reach. A tap starts a chat (in the agent's default project,
    /// when it has one); a long press offers every agent and "Run In…". The overlay lives in the safe area, so it moves
    /// with the minimizing tab bar.
    private var newChatButton: some View {
        Menu {
            Section("New Chat with…") {
                ForEach(newChatAgents) { bot in
                    Button(bot.title) { open(projects.newChatTarget(profile: bot.name)) }
                        .accessibilityIdentifier("chats.newWith.\(bot.name)")
                }
            }
            if projects.isSupported {
                Divider()
                Button("New Chat in…", systemImage: "folder") { runInRequest = RunInRequest(profile: nil) }
                    .accessibilityIdentifier("chats.newIn")
            }
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
                .contentShape(.circle)
        } primaryAction: {
            open(projects.newChatTarget(profile: nil))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .padding(.trailing, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.s)
        .accessibilityLabel("New session")
        .accessibilityIdentifier("chats.new")
    }

    // MARK: States

    /// Whether the list is grouped by project: asked for, supported, and not while a search shows its own flat result.
    var groupsByProject: Bool {
        projects.isSupported && projects.grouping == .project && !model.isSearching
    }

    /// Which screen the list shows; a change crossfades (skeleton → rows), the first appearance never animates. Rows whose
    /// agents are not known yet (a cold start with nothing cached) stay behind the skeleton until the Bots list has
    /// answered, so no row ever draws an avatar that then changes. Grouped by project, the rows also wait for the project
    /// tree (cached from the last launch, so normally not at all).
    private var stateKey: Int {
        if !model.hasRows, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, !model.hasRows { return 1 }
        if model.hasRows, !bots.firstPaintReleased, !bots.avatarsReady(forProfiles: model.sessions.map(\.profile)) { return 0 }
        if model.hasRows, groupsByProject, projects.tree == nil, projects.loadState == .idle || projects.loadState == .loading { return 0 }
        return model.isEmpty ? 2 : 3
    }

    @ViewBuilder private var content: some View {
        switch stateKey {
        case 0:
            skeleton.transition(.opacity)
        case 1:
            ContentUnavailableView {
                Label("Couldn't load sessions", systemImage: "wifi.exclamationmark")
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
            ForEach(0..<9, id: \.self) { index in
                SkeletonRow(titleWidth: [0.55, 0.4, 0.7, 0.5, 0.62][index % 5])
                    .rowDivider(isLast: index == 8)
            }
        }
        .listStyle(.plain)
        .scrollDisabled(true)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Loading sessions")
        .accessibilityIdentifier("chats.skeleton")
    }

    @ViewBuilder private var emptyState: some View {
        if model.isSearching {
            if model.isSearchingServer {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView.search(text: model.searchText)
                    .accessibilityIdentifier("chats.emptySearch")
            }
        } else {
            // A scroll container is required for pull-to-refresh to work on an empty state.
            ScrollView {
                ContentUnavailableView {
                    Label("No sessions yet.", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    NavigationLink(value: projects.newChatTarget(profile: nil)) {
                        Text("New session").onAccentLabel()
                    }
                    .buttonStyle(.glassProminent)
                }
                .containerRelativeFrame(.vertical)
            }
            .refreshable { await model.refresh() }
        }
    }

    // MARK: List

    /// The rows, grouped by date or by project (when the tree is there); their ages follow `now`.
    @ViewBuilder private var list: some View {
        if groupsByProject, let layout = projects.layout(rows: model.sessions, pinned: model.pinnedRows) {
            projectList(layout)
        } else {
            dateList
        }
    }

    /// The date-grouped rows; their ages and the date sections follow `now`.
    private var dateList: some View {
        let sections = model.sections(now: now)
        let trigger = model.prefetchTrigger(in: sections)
        let forkTitles = model.forkParentTitles()
        return List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.sessions, id: \.key) { session in
                        row(for: session, now: now, loadsMore: trigger.contains(session.key), forkParentTitle: forkTitles[session.key])
                            .rowDivider(isLast: session.key == section.sessions.last?.key)
                    }
                } header: {
                    Text(section.title)
                        .contentListHeader()
                        .accessibilityIdentifier("chats.section.\(section.key.identifier)")
                }
            }
            if model.isLoadingMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .refreshable { await refreshAll() }
        // Changes whenever rows are inserted, removed, moved between sections or re-pinned, so those animate.
        .animation(.snappy, value: sections.flatMap { section in section.sessions.map { "\(section.key):\($0.key.storageKey)" } })
        .accessibilityIdentifier("chats.list")
    }

    /// Pull to refresh reloads the chats and the project tree together.
    func refreshAll() async {
        async let chats: Void = model.refresh()
        async let tree: Void = projects.refresh()
        _ = await (chats, tree)
    }

    func row(for session: SessionSummary, now: Date, loadsMore: Bool, forkParentTitle: String?) -> some View {
        SessionListRow(
            session: session, now: now, agent: bots.avatarBadge(forProfile: session.profile),
            awaitingInput: awaitingInput?.isAwaiting(session.id) ?? false,
            isWorking: awaitingInput?.isWorking(session.id, serverActive: session.isActive) ?? session.isActive,
            forkParentTitle: forkParentTitle,
            last: previews?.preview(for: session.key),
            workspace: groupsByProject ? nil : projects.workspaceInfo(for: session),
            tools: runningTools, shapes: shapes, loadsMore: loadsMore,
            canMove: projects.isSupported,
            model: model, renaming: $renaming, deleting: $deleting, moving: $moving
        )
        .equatable()
    }

    /// Hermes first, then the other agents as the Bots tab orders them.
    private var newChatAgents: [BotProfile] {
        let defaultAgent = bots.bots.first(where: \.isDefault) ?? BotProfile(name: "default", isDefault: true)
        return [defaultAgent] + BotsViewModel.sorted(bots.bots.filter { !$0.isDefault })
    }
}

/// The agent whose new chat the "Run In" sheet is choosing a folder for.
struct RunInRequest: Identifiable {
    let id = UUID()
    var profile: String?
}

/// One list row with its navigation, swipe actions and context menu. Equatable on what it shows (the session and its age
/// text), so a refetch or the minute tick re-evaluates only the rows whose content changed; the model and the bindings
/// it holds are stable references, so skipping a body never leaves a stale action behind.
struct SessionListRow: View, Equatable {
    let session: SessionSummary
    let now: Date
    let agent: AgentBadge?
    /// The chat waits for an approval / clarify answer.
    let awaitingInput: Bool
    /// A turn of the chat runs now (the gateway's live status, `is_active` as the fallback).
    let isWorking: Bool
    /// The title of the chat this one was branched from, when known.
    let forkParentTitle: String?
    /// The last message of the chat when its transcript is cached.
    let last: ChatPreview?
    /// The project and branch the chat runs in (the date-grouped list only), drawn under the preview.
    let workspace: ChatWorkspaceInfo?
    /// What running turns do (the live line): a stable reference, read by the row only while the chat is active.
    let tools: RunningTools?
    /// Keeps the row's line counts while it is on screen (a reference, not part of what the row shows).
    let shapes: RowShapes<SessionKey, SessionRowShape>
    /// One of the last rows: its appearance loads the next page.
    let loadsMore: Bool
    /// The host has projects: the row offers "Move to Project…".
    let canMove: Bool
    let model: ChatListViewModel
    @Binding var renaming: SessionSummary?
    @Binding var deleting: SessionSummary?
    @Binding var moving: SessionSummary?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.loadsMore == rhs.loadsMore && lhs.canMove == rhs.canMove
            && SessionRow(
                session: lhs.session, now: lhs.now, agent: lhs.agent, awaitingInput: lhs.awaitingInput, isWorking: lhs.isWorking,
                forkParentTitle: lhs.forkParentTitle, last: lhs.last, workspace: lhs.workspace
            )
            == SessionRow(
                session: rhs.session, now: rhs.now, agent: rhs.agent, awaitingInput: rhs.awaitingInput, isWorking: rhs.isWorking,
                forkParentTitle: rhs.forkParentTitle, last: rhs.last, workspace: rhs.workspace
            )
    }

    var body: some View {
        NavigationLink(value: ChatTarget.session(session)) {
            SessionRow(
                session: session, now: now, agent: agent, awaitingInput: awaitingInput, isWorking: isWorking,
                forkParentTitle: forkParentTitle, last: last, workspace: workspace,
                tools: tools, shapes: shapes
            )
        }
        // Content lists have no disclosure chevron (Messages, Mail): the row is the control.
        .navigationLinkIndicatorVisibility(.hidden)
        .accessibilityIdentifier("chat.row.\(session.id)")
        .onAppear { if loadsMore { Task { await model.nearEndAppeared() } } }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await model.togglePin(session) }
            } label: {
                Label(session.pinned ? "Unpin" : "Pin", systemImage: session.pinned ? "pin.slash" : "pin")
            }
            .tint(.orange)
            Button {
                Task { await model.setUnread(!session.unread, for: session) }
            } label: {
                Label(session.unread ? "Read" : "Unread", systemImage: session.unread ? "envelope.open" : "envelope.badge")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleting = session
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                Task { await model.archive(session) }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(.indigo)
            if canMove {
                Button {
                    moving = session
                } label: {
                    Label("Move", systemImage: "folder")
                }
                .tint(.teal)
            }
        }
        .contextMenu {
            Button {
                Task { await model.togglePin(session) }
            } label: {
                Label(session.pinned ? "Unpin session" : "Pin session", systemImage: session.pinned ? "pin.slash" : "pin")
            }
            Button {
                renaming = session
            } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Button {
                Task { await model.setUnread(!session.unread, for: session) }
            } label: {
                Label(session.unread ? "Mark as read" : "Mark as unread", systemImage: session.unread ? "envelope.open" : "envelope.badge")
            }
            if canMove {
                Button {
                    moving = session
                } label: {
                    Label("Move to Project…", systemImage: "folder")
                }
            }
            Button {
                Task { await model.archive(session) }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            Divider()
            Button(role: .destructive) {
                deleting = session
            } label: {
                Label("Delete session", systemImage: "trash")
            }
        }
    }
}

extension SessionSectionKey {
    /// Stable identifier fragment for UI tests (`chats.section.pinned`, `chats.section.today`, …).
    nonisolated var identifier: String {
        switch self {
        case .pinned: "pinned"
        case .today: "today"
        case .yesterday: "yesterday"
        case .previous7Days: "previous7days"
        case .previous30Days: "previous30days"
        case let .month(year, month): "month-\(year)-\(month)"
        case let .year(year): "year-\(year)"
        case .earlier: "earlier"
        }
    }
}
