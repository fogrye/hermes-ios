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
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// A phone on its side: too little height for a button floating over the rows, so the new-chat button is in the bar.
    private var isCompact: Bool { verticalSizeClass == .compact }

    var body: some View {
        content
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .animation(.default, value: projects.grouping)
            .connectionStatusTitle("Chats")
            // `.automatic`: the field is tucked under the large title and comes down with a pull (`.always` left the title
            // collapsed on every cold launch). The list, loading state included, is one scroll view for the life of the
            // screen, so the bar lays the title, the field and the view-options menu out once: the field no longer drops in when
            // the rows arrive (it did when the skeleton was a list of its own and the bar met a second scroll view).
            .searchable(
                text: $model.searchText, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search sessions"
            )
            .onChange(of: model.searchRequests) { isSearching = true }
            .toolbar {
                projectsButton
                groupingMenu
                if isCompact { newChatToolbarItem }
            }
            .overlay(alignment: .bottomTrailing) { if !isCompact { newChatButton } }
            .contentMargins(.bottom, isCompact ? 0 : 72, for: .scrollContent)
            .task { await model.revalidate() }
            .task { await projects.revalidate() }
            .minuteClock($now)
            .toast($model.toast)
            .toast($projects.toast)
            // Where the new-chat button floats at the trailing edge, the toast stays clear of it.
            .undoToast(model.undoWindow, sideClearance: isCompact ? Theme.Spacing.l : 72)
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

    /// "Group By → Date | Project": a view-options menu in the bar (as Files and Mail do) instead of a control under it, so
    /// the list never reserves a row for it. It is there from the first frame on every host with projects (`isSupported`,
    /// kept from the last launch), loading state included, so it never appears late.
    @ToolbarContentBuilder private var groupingMenu: some ToolbarContent {
        if projects.isSupported {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("Group By") {
                        Picker("Group By", selection: $projects.grouping) {
                            Text("Date").tag(ChatGrouping.date)
                                .accessibilityIdentifier("chats.group.date")
                            Text("Project").tag(ChatGrouping.project)
                                .accessibilityIdentifier("chats.group.project")
                        }
                        .pickerStyle(.inline)
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .accessibilityLabel("View Options")
                .accessibilityIdentifier("chats.group")
            }
        }
    }

    /// The new-chat button in the bar (a phone on its side), where it covers no row.
    @ToolbarContentBuilder private var newChatToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            newChatMenu { Image(systemName: "square.and.pencil") }
        }
    }

    /// A floating glass button above the tab bar, within thumb reach. A tap starts a chat (in the agent's default project,
    /// when it has one); a long press offers every agent and "Run In…". The overlay lives in the safe area, so it moves
    /// with the minimizing tab bar.
    private var newChatButton: some View {
        newChatMenu {
            Image(systemName: "square.and.pencil")
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .padding(.trailing, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.s)
    }

    private func newChatMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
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
            label()
        } primaryAction: {
            open(projects.newChatTarget(profile: nil))
        }
        .accessibilityLabel("New session")
        .accessibilityIdentifier("chats.new")
    }

    // MARK: States

    /// Whether the list is grouped by project: asked for, supported, and not while a search shows its own flat result.
    var groupsByProject: Bool {
        projects.isSupported && projects.grouping == .project && !model.isSearching
    }

    /// Which screen the list shows; a change crossfades (loading → rows), the first appearance never animates. Rows whose
    /// agents are not known yet (a cold start with nothing cached) stay in the loading state until the Bots list has
    /// answered, so no row ever draws an avatar that then changes. Grouped by project, the rows also wait for the project
    /// tree (cached from the last launch, so normally not at all).
    private var stateKey: Int {
        if !model.hasRows, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, !model.hasRows { return 1 }
        if model.hasRows, !bots.firstPaintReleased, !bots.avatarsReady(forProfiles: model.sessions.map(\.profile)) { return 0 }
        if model.hasRows, groupsByProject, projects.tree == nil, projects.loadState == .idle || projects.loadState == .loading { return 0 }
        return model.isEmpty ? 2 : 3
    }

    /// The loading state is the list itself with the last launch's rows (`placeholderRows`), so the list, its scroll view and
    /// the navigation bar's search field and large title stay the same objects when the answer replaces them.
    @ViewBuilder private var content: some View {
        switch stateKey {
        case 1:
            ContentUnavailableView {
                Label("Couldn't load sessions", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await model.refresh() } }
            }
            .transition(.opacity)
        case 2:
            emptyState.transition(.opacity)
        default:
            list.transition(.opacity)
        }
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
                    NavigationLink("New session", value: projects.newChatTarget(profile: nil))
                }
                .containerRelativeFrame(.vertical)
            }
            .refreshable { await model.refresh() }
        }
    }

    // MARK: List

    /// The rows, grouped by date or by project (when the tree is there); their ages follow `now`. While loading, the rows the
    /// last launch listed, in the same list (`Placeholder`).
    @ViewBuilder private var list: some View {
        let placeholder = stateKey == 0 ? Placeholder(model.placeholderRows(now: now)) : nil
        let layout = groupsByProject
            ? placeholder.map({ projects.layout(rows: $0.rows, pinned: $0.rows.filter(\.pinned)) })
                ?? projects.layout(rows: model.sessions, pinned: model.pinnedRows)
            : nil
        let sections = layout == nil ? placeholder.map { model.placeholderSections($0.rows, now: now) } ?? model.sections(now: now) : []
        // One list, one scroll view, for both groupings: switching the grouping from the view-options menu changes its rows
        // only, so the navigation bar's title and search field stay where they are (two lists made the bar re-lay out).
        List {
            if let layout {
                projectRows(layout, placeholder: placeholder)
            } else {
                dateRows(sections, placeholder: placeholder)
            }
        }
        .listStyle(.plain)
        .refreshable { await refreshAll() }
        // Changes whenever rows are inserted, removed, moved between sections or re-pinned, so those animate.
        .animation(
            .snappy,
            value: layout.map(layoutKey) ?? sections.flatMap { section in section.sessions.map { "\(section.key):\($0.key.storageKey)" } }
        )
        .tracksListWidth()
        .accessibilityIdentifier("chats.list")
    }

    /// The date-grouped rows; their ages and the date sections follow `now`.
    @ViewBuilder private func dateRows(_ sections: [SessionSection], placeholder: Placeholder?) -> some View {
        let trigger = placeholder == nil ? model.prefetchTrigger(in: sections) : []
        let forkTitles = placeholder?.forkTitles ?? model.forkParentTitles()
        ForEach(sections) { section in
            Section {
                ForEach(section.sessions, id: \.key) { session in
                    chatRow(
                        session, placeholder: placeholder, loadsMore: trigger.contains(session.key),
                        forkParentTitle: forkTitles[session.key]
                    )
                        .rowDivider(isLast: session.key == section.sessions.last?.key)
                }
            } header: {
                Text(section.title)
                    .pinnedHeader()
                    .accessibilityIdentifier("chats.section.\(section.key.identifier)")
            }
        }
        if model.isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
        }
    }

    /// What the loading state draws: the last launch's rows (or samples), and the fork titles among them.
    struct Placeholder {
        var rows: [SessionSummary]
        var forkTitles: [SessionKey: String]

        init(_ rows: [SessionSummary]) {
            self.rows = rows
            forkTitles = ChatListViewModel.forkParentTitles(in: rows)
        }
    }

    /// A row of the list: the live row, or while loading the same `SessionRow` with what is known now (the kept last
    /// message, the project chip), redacted and inert, so its height is that of the live row that replaces it in place.
    /// Loading rows keep no line counts (`shapes`): the live row works its own out when it appears.
    @ViewBuilder func chatRow(
        _ session: SessionSummary, placeholder: Placeholder?, loadsMore: Bool, forkParentTitle: String?
    ) -> some View {
        if let placeholder {
            SessionRow(
                session: session, now: now, agent: .placeholderAvatar, forkParentTitle: forkParentTitle,
                last: previews?.preview(for: session.key), workspace: groupsByProject ? nil : projects.workspaceInfo(for: session)
            )
            .placeholderRow(label: session.key == placeholder.rows.first?.key ? "Loading sessions" : nil, identifier: "chats.skeleton")
        } else {
            row(for: session, now: now, loadsMore: loadsMore, forkParentTitle: forkParentTitle)
        }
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
            model: model, renaming: $renaming, moving: $moving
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
    @Binding var moving: SessionSummary?

    /// Compares what `SessionRow` draws without building one: its initializer is main-actor isolated (it reads the
    /// environment), and equality runs off the main actor.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.loadsMore == rhs.loadsMore && lhs.canMove == rhs.canMove
            && lhs.session == rhs.session && lhs.agent == rhs.agent
            && SessionRow.age(of: lhs.session, now: lhs.now) == SessionRow.age(of: rhs.session, now: rhs.now)
            && lhs.awaitingInput == rhs.awaitingInput && lhs.isWorking == rhs.isWorking
            && lhs.forkParentTitle == rhs.forkParentTitle && lhs.last == rhs.last && lhs.workspace == rhs.workspace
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
        // Full swipe runs the first action, Delete: the row goes once, and "Chat deleted · Undo" offers it back.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                model.delete(session)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                model.archive(session)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(.indigo)
            if canMove {
                Button {
                    moving = session
                } label: {
                    Label("Move", systemImage: ChatMenuEntry.moveToProject.symbol)
                }
                .tint(.teal)
            }
        }
        .contextMenu {
            let menu = SessionRowMenu(isPinned: session.pinned, isUnread: session.unread, canMove: canMove)
            ForEach(menu.entries.filter { !$0.isDestructive }, id: \.self) { entry in
                Button(entry.title, systemImage: entry.symbol) { perform(entry) }
            }
            Divider()
            ForEach(menu.entries.filter(\.isDestructive), id: \.self) { entry in
                Button(entry.title, systemImage: entry.symbol, role: .destructive) { perform(entry) }
            }
        }
    }

    private func perform(_ entry: ChatMenuEntry) {
        switch entry {
        case .pin: Task { await model.togglePin(session) }
        case .markUnread: Task { await model.setUnread(!session.unread, for: session) }
        case .rename: renaming = session
        case .moveToProject: moving = session
        case .archive: model.archive(session)
        case .delete: model.delete(session)
        case .agentSettings, .files, .artifacts, .setGoal, .undoLastTurn, .contextUsage: break // the chat screen's entries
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
