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
    @FocusState private var searchFocused: Bool
    /// The idle list's scroll offset, kept while search shows its own results, and put back on close (the reader's place).
    @State private var scroll = ScrollPosition()
    /// The idle list's (offset, top inset), taken when search opens; put back once the bar's inset is back too.
    @State private var idleScroll: CGPoint?
    @State private var scrollNow = CGPoint.zero
    /// The status chip above the rows and the project chip ("infra/"): `projects.filter`, kept per server and read in the first
    /// frame. Exclusive: a chip of one kind switches the other off.
    var filter: ChatFilter { projects.filter.status }
    var projectFilter: String? { projects.activeProjectFilter }
    /// 0...1, in steps of 1/20, as the header row's "Chats" scrolls under the bar: the big title fades out while the bar's own
    /// fades in and slides up (`TitleCollapse`), following the finger. Read only by those two small views, not by this body.
    @State private var titleProgress: CGFloat = 0
    /// The line counts of the rows on screen: a row keeps its height while it is visible.
    @State private var shapes = RowShapes<SessionKey, SessionRowShape>()
    @Environment(\.awaitingInput) var awaitingInput
    @Environment(\.chatPreviews) var previews
    @Environment(\.runningTools) var runningTools
    @Environment(\.openProject) var openProject
    @Environment(\.connectionStatus) var connectionStatus

    var body: some View {
        content
            .background(Theme.ground)
            .overlay(alignment: .bottomTrailing) { if !isSearching { newChatButton } }
            // Opening and closing search swaps the whole list content at once: no cross-fade (two lists would draw on top of each other).
            .transaction(value: isSearching) { $0.animation = nil }
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .animation(.default, value: projects.grouping)
            // The other grouping is another list, with no place of the reader's in it: it opens at its top, not wherever the offset
            // happens to land in it.
            .onChange(of: projects.grouping) { scroll.scrollTo(edge: .top) }
            // The title stays "Chats" whatever the connection does. It is drawn by `titleHeader`, the first row of the list,
            // because the connection sits on its baseline, on the right, which no system title offers; the bar's inline "Chats"
            // (the principal item) fades in once that row has scrolled under the bar, as the system's does. The navigation
            // title itself stays "Chats" (back buttons, VoiceOver).
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: model.searchRequests) { openSearch() }
            // Another query is another list of rows: the line counts decided for the last one (an agent's name under a result,
            // a message's snippet) are decided again, instead of keeping a row on screen as it was before the typing.
            .onChange(of: model.searchText) { shapes = RowShapes() }
            // Open, search is its own screen (the Search board): no navigation bar, no tab bar, the field row directly under the
            // status bar (custom glass, not `.searchable`, whose minimized field cannot be closed).
            .toolbar(isSearching ? .hidden : .automatic, for: .navigationBar)
            .toolbar(isSearching ? .hidden : .automatic, for: .tabBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                if isSearching {
                    ChatSearchBar(text: $model.searchText, focused: $searchFocused, close: closeSearch)
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    InlineTitle(progress: $titleProgress)
                }
                trailingButtons
            }
            .task { await model.revalidate() }
            .task { await projects.revalidate() }
            .minuteClock($now)
            .toast($model.toast)
            .toast($projects.toast)
            // Leading side, clear of the 56pt new-chat button (20pt in): its right edge is 88pt from the screen edge, centred on the button.
            .undoToast(model.undoWindow, sideClearance: 20, trailingClearance: 88, bottomInset: 18)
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

    /// The folder is a toggle: on, the list is grouped by project (the Projects board), off, by date; a tap switches it in
    /// place (kept per server, as the old Group By was). A long press offers the Projects screen (the projects, New Project,
    /// repositories on the host) and the grouping by name. Withdrawn on a host without projects.
    @ToolbarContentBuilder private var trailingButtons: some ToolbarContent {
        // One glass group: the folder toggle and the magnifier.
        ToolbarItemGroup(placement: .topBarTrailing) {
            if projects.isSupported {
                Menu {
                    Button("Projects…", systemImage: "folder.badge.gearshape") { openProject(.projects) }
                        .accessibilityIdentifier("chats.projectsScreen")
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
                    Image(systemName: projects.grouping == .project ? "folder.fill" : "folder")
                } primaryAction: {
                    projects.grouping = projects.grouping == .project ? .date : .project
                }
                .accessibilityLabel("Projects")
                .accessibilityAddTraits(projects.grouping == .project ? .isSelected : [])
                .accessibilityIdentifier("chats.projects")
            }
            if !isSearching {
                Button { openSearch() } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel("Search chats")
                    .accessibilityIdentifier("chats.search")
            }
        }
    }

    private func openSearch() {
        if !isSearching { idleScroll = scrollNow }
        isSearching = true
        titleProgress = 0
        searchFocused = true
    }

    /// × clears the text, puts the keyboard away and returns to the idle list.
    private func closeSearch() {
        model.searchText = ""
        searchFocused = false
        isSearching = false
        // The rows come back with estimated heights: keep putting the offset back while they settle.
        Task { try? await Task.sleep(for: .milliseconds(500)); idleScroll = nil }
    }

    /// The new-chat button: a 56pt glass circle floating above the tab bar at the trailing edge. A tap starts a chat (in the
    /// agent's default project, when it has one); a long press offers every agent and "New Chat in…".
    private var newChatButton: some View {
        newChatMenu {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Theme.ink)
                .frame(width: 56, height: 56)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .padding(.trailing, 20)
        .padding(.bottom, 14)
    }

    // MARK: Title

    /// The server (green dot) when connected, "connecting…" with a spinner while the socket is not (after the grace delay
    /// `ConnectionStatus` keeps, so a quick connect shows nothing). Present from the first frame.
    private var titleStatus: ChatTitleStatus? {
        if let shown = connectionStatus?.display {
            return shown == .connecting ? .connecting : .text(shown.text.lowercased())
        }
        return projects.serverHost.map { .server(host: $0, connected: connectionStatus?.state == .connected) }
    }

    /// "Chats" (34pt bold) with the connection on its baseline, trailing: the board's title row. The same height in every
    /// state, so nothing moves when the connection changes.
    private var titleHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text("Chats")
                .font(.system(.largeTitle, weight: .bold))
                .tracking(-0.8)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            titleStatus?.label.font(Font.meta(.caption)).lineLimit(1)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .frame(minHeight: 41)
    }

    private func newChatMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            Section("New Chat with…") {
                ForEach(newChatAgents) { bot in
                    Button(bot.title) { open(newChatTarget(profile: bot.name)) }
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
            open(newChatTarget(profile: nil))
        }
        .accessibilityLabel("New session")
        .accessibilityIdentifier("chats.new")
    }

    /// A new chat from the list: in the folder the project chip narrows the list to (the same place that project's own
    /// "New Chat Here" starts one), else in the agent's active project.
    private func newChatTarget(profile: String?) -> ChatTarget {
        guard let id = projectFilter else { return projects.newChatTarget(profile: profile) }
        return .newChat(profile: profile, workspace: projects.workspace(forNode: id))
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
        // A persisted Waiting / Running chip needs the live status (the server's flags would show the wrong rows for a
        // moment): the loading state, the last launch's rows, holds until `session.active_list` has answered.
        if model.hasRows, filter == .waiting || filter == .running, liveStatusPending { return 0 }
        // No chat at all: the full-screen empty state. A chip that leaves nothing in the plain list is a row of the list itself
        // (`filterEmptyRow`). The open search board never swaps its list for another screen when the results run out: the
        // field above it would lose the keyboard with it (reproduced: a query that only older chats answer, typed letter by
        // letter, dropped the keyboard at the second letter). Its empty states are drawn over the list (`searchEmptyState`).
        return isSearching ? 3 : (model.isEmpty ? 2 : 3)
    }

    /// "All, Waiting 2, Running 1, then the projects": a row of chips with the same height from the first frame on; counts change in
    /// place. Only chats the list has loaded are counted.
    private var filterChips: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            titleHeader.modifier(TitleFade(progress: $titleProgress))
            chipRow
        }
    }

    /// The loading state is the list itself with the last launch's rows (`placeholderRows`), so the list, its scroll view and
    /// the navigation bar's search field and large title stay the same objects when the answer replaces them.
    @ViewBuilder private var content: some View {
        switch stateKey {
        case 1:
            // The title row stays: "Chats" is the screen's only title (the bar's inline one shows only once the row scrolled away).
            VStack(alignment: .leading, spacing: 0) {
                if !isSearching { titleHeader.modifier(TitleFade(progress: $titleProgress)).padding(.vertical, Theme.Spacing.s) }
                EmptyStateView(
                    symbol: "wifi.exclamationmark", title: "Couldn't load sessions", message: "Check your connection and try again.",
                    primary: .init(title: "Try again", identifier: "chats.retry") { Task { await model.refresh() } }
                )
                .frame(maxHeight: .infinity)
            }
            .transition(.opacity)
        case 2:
            VStack(spacing: 0) {
                filterChips.padding(.vertical, Theme.Spacing.s)
                emptyState
            }
            .transition(.opacity)
        default:
            list.transition(.opacity)
        }
    }

    private var noChats: some View {
        EmptyStateView(
            symbol: "bubble.left", title: "No chats yet",
            message: "Start one with Hermes, or long-press the compose button to pick another agent.",
            primary: .init(title: "New Chat", identifier: "chats.emptyNew") { open(newChatTarget(profile: nil)) },
            mark: AnyView(AvatarView(badge: bots.avatarBadge(forProfile: nil), size: 56))
        )
    }

    @ViewBuilder private var emptyState: some View {
        // A scroll container is required for pull-to-refresh to work on an empty state.
        ScrollView { noChats.containerRelativeFrame(.vertical) }
            .refreshable { await model.refresh() }
    }

    /// What the search board says when it has no row to show, over its (empty) list: the search still on its way, a search the
    /// server could not do, a chip hiding the matches, nothing found, or (nothing typed yet) no chat at all.
    @ViewBuilder private var searchEmptyState: some View {
        if !model.isSearching {
            noChats
        } else if model.isSearchingServer {
            VStack(spacing: Theme.Spacing.m) {
                ProgressView()
                Text("Searching…").font(.subheadline).foregroundStyle(Theme.ink2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chats.searchProgress")
        } else if model.searchFailed {
            ContentUnavailableView {
                Label("Couldn't Search", systemImage: "wifi.exclamationmark")
            } description: {
                Text("No loaded chat matches “\(model.searchText)”, and the server did not answer.")
            } actions: {
                Button("Try Again") { model.retrySearch() }
                    .accessibilityIdentifier("chats.searchRetry")
            }
            .accessibilityIdentifier("chats.searchFailed")
        } else if let title = filterTitle, !model.visibleSessions.isEmpty {
            // Chats match the words, the chip hides them: say so and offer them (the board has no chips to turn off).
            ContentUnavailableView {
                Label("No Results for “\(model.searchText)”", systemImage: "magnifyingglass")
            } description: {
                Text("Only \(title) chats are searched.")
            } actions: {
                Button("Search All Chats") { clearFilter() }
                    .accessibilityIdentifier("chats.searchClearFilter")
            }
            .accessibilityIdentifier("chats.emptySearch")
        } else {
            ContentUnavailableView.search(text: model.searchText)
                .accessibilityIdentifier("chats.emptySearch")
        }
    }

    // MARK: List

    /// The rows, grouped by date or by project (when the tree is there); their ages follow `now`. While loading, the rows the
    /// last launch listed, in the same list (`Placeholder`).
    @ViewBuilder private var list: some View {
        let placeholder = stateKey == 0 ? Placeholder(model.placeholderRows(now: now)) : nil
        let layout = (groupsByProject
            ? placeholder.map({ projects.layout(rows: $0.rows, pinned: $0.rows.filter(\.pinned)) })
                ?? projects.layout(rows: filteredSessions(model.sessions), pinned: filteredSessions(model.pinnedRows), narrowing: narrowing)
            : nil).map(scoped)
        let sections = layout == nil
            ? placeholder.map { model.placeholderSections($0.rows, now: now) } ?? filteredSections(model.sections(now: now)) : []
        let nothingShown = placeholder == nil && isFiltering && !model.isSearching
            && (layout.map { $0.pinned.isEmpty && $0.sections.allSatisfy { $0.rows.isEmpty } } ?? sections.isEmpty)
        // Switching the grouping or a chip gives every row a new identity: the old rows fade out and the new ones fade in, in
        // place (rows that keep an identity slid across the rows that left, over one another). What changes within one grouping
        // and chip (a chat archived, a new message, a section opened) keeps its identities and animates as before.
        let epoch = "\(layout == nil ? "date" : "project")|\(filter.rawValue)|\(projectFilter ?? "")"
        // One list, one scroll view, for both groupings: switching the grouping from the view-options menu changes its rows
        // only, so the navigation bar's title and search field stay where they are (two lists made the bar re-lay out).
        List {
            // While the search field is open the board shows only the field, the status line and the results.
            if !isSearching {
                filterChips
                    .listRowInsets(.init(top: Theme.Spacing.xs, leading: 0, bottom: Theme.Spacing.s, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            // Typed, or open with a chip on (the board has no chips: the status line says what narrows it, and undoes it).
            if model.isSearching || (isSearching && isFiltering), placeholder == nil { searchStatusLine }
            Group {
                if nothingShown { filterEmptyRow }
                if let layout {
                    projectRows(layout, placeholder: placeholder)
                } else {
                    dateRows(sections, placeholder: placeholder)
                }
            }
            .id(epoch)
        }
        .listStyle(.plain)
        .environment(\.defaultMinListHeaderHeight, 0)
        .environment(\.defaultMinListRowHeight, 1)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: CGPoint.self) { CGPoint(x: $0.contentOffset.y, y: $0.contentInsets.top) } action: { _, now in
            if !isSearching { scrollNow = now }
            // Closed again: put the reader's place back (the distance from the top of the rows), whatever inset the bars have
            // right now; it runs again when the bars' inset changes, until `closeSearch` lets go of it.
            if !isSearching, let idle = idleScroll {
                let target = idle.x + idle.y - now.y
                // A new list starts at the top (a scroll position cannot go under the bars' inset), so only a place below it is put back.
                if target > 0, abs(now.x - target) > 1 { scroll.scrollTo(y: target) }
            }
        }
        // Not while the results are up: their scroll offset would leave the bar's title showing (and fading out) on close.
        .onScrollGeometryChange(for: CGFloat.self) {
            // The big title (41pt row, 4pt in) is gone under the bar at 44pt of scroll; it fades over the 24pt before that.
            (min(max(($0.contentOffset.y + $0.contentInsets.top - 20) / 24, 0), 1) * 20).rounded() / 20
        } action: { _, progress in
            if !isSearching { titleProgress = progress }
        }
        .scrollDismissesKeyboard(.interactively)
        // Rows scrolling up under the search field fade out like under a system bar (no washed-out band with a hard edge).
        .scrollEdgeEffectStyle(.soft, for: .top)
        .refreshable { await refreshAll() }
        // Inside the animation below (an animation modifier overrides a transaction set outside it): open/close search is a cut.
        .transaction(value: isSearching) { $0.animation = nil }
        // Changes whenever rows are inserted, removed, moved between sections or re-pinned, so those animate.
        .animation(
            .snappy,
            value: layout.map(layoutKey) ?? sections.flatMap { section in section.sessions.map { "\(section.key):\($0.key.storageKey)" } }
        )
        // Search and the idle list are two lists (a new scroll view starts at the top, not where the results were scrolled to).
        .id(isSearching)
        .overlay {
            // Under the status line: a search with no row to show says why, over the list that stays mounted.
            if isSearching, placeholder == nil, filteredSessions(model.visibleSessions).isEmpty {
                searchEmptyState.padding(.top, 44).padding(.horizontal, Theme.Spacing.l)
            }
        }
        .tracksListWidth()
        .accessibilityIdentifier("chats.list")
    }

    /// The grouped layout with only the chosen project chip's section (the sections carry the tree's own preview rows, which
    /// the row filters do not reach).
    private func scoped(_ layout: ProjectLayout) -> ProjectLayout {
        guard let id = projectFilter else { return layout }
        return ProjectLayout(pinned: layout.pinned.filter(inProject), sections: layout.sections.filter { $0.id == id })
    }

    /// "3 chats · 2 agents" above the results of a search; present from the search's first frame, so the rows never move.
    private var searchStatusLine: some View {
        let rows = filteredSessions(model.visibleSessions)
        return HStack(spacing: Theme.Spacing.s) {
            Text(ChatListViewModel.searchStatus(
                rows: rows, searching: model.isSearchingServer, filter: filterTitle, limit: model.configuration.searchLimit,
                failed: model.searchFailed
            ))
                .lineLimit(1)
            Spacer(minLength: 0)
            if model.searchFailed, !filteredSessions(model.visibleSessions).isEmpty {
                Button("Retry") { model.retrySearch() }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .accessibilityIdentifier("chats.searchRetry")
            }
            if isFiltering {
                Button("Show All") { clearFilter() }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .accessibilityIdentifier("chats.searchClearFilter")
            }
        }
            .font(Font.meta(.caption))
            .foregroundStyle(Theme.ink2)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.l)
            .listRowInsets(.init(top: Theme.Spacing.m, leading: 0, bottom: Theme.Spacing.xs, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("chats.searchStatus")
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
                        .listRowInsets(.vertical, Theme.Spacing.xs)
                }
            } header: {
                // Search results are one flat list under the status line (the Search board): no sticky date headers.
                if !isSearching {
                    Text(section.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.ink2)
                        .textCase(nil)
                        .padding(.top, Theme.Spacing.m)
                        .accessibilityIdentifier("chats.section.\(section.key.identifier)")
                }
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
        _ session: SessionSummary, placeholder: Placeholder?, loadsMore: Bool, forkParentTitle: String?, grouped: Bool = false
    ) -> some View {
        if let placeholder {
            SessionRow(
                session: session, now: now, agent: .placeholderAvatar, forkParentTitle: forkParentTitle,
                last: previews?.preview(for: session.key), workspace: groupsByProject ? nil : projects.workspaceInfo(for: session),
                avatarBase: grouped ? Self.groupedAvatar : RowAvatar.defaultSize
            )
            .padding(.leading, grouped ? Self.groupedIndent : 0)
            .placeholderRow(label: session.key == placeholder.rows.first?.key ? "Loading sessions" : nil, identifier: "chats.skeleton")
        } else {
            row(for: session, now: now, loadsMore: loadsMore, forkParentTitle: forkParentTitle, grouped: grouped)
        }
    }

    /// Pull to refresh reloads the chats and the project tree together; on the search board it asks the search again too.
    func refreshAll() async {
        model.retrySearch()
        async let chats: Void = model.refresh()
        async let tree: Void = projects.refresh()
        _ = await (chats, tree)
    }

    /// A chat under a project header (the board's grouped rows): 28pt avatars, the text column 52pt in from the margin.
    static let groupedAvatar: CGFloat = 28
    static let groupedIndent: CGFloat = 36

    func row(for session: SessionSummary, now: Date, loadsMore: Bool, forkParentTitle: String?, grouped: Bool = false) -> some View {
        let words = model.isSearching ? ChatSearch.words(model.searchText) : []
        return SessionListRow(
            session: session, now: now, agent: bots.avatarBadge(forProfile: session.profile),
            awaitingInput: awaitingInput?.isAwaiting(session.id) ?? false,
            isWorking: awaitingInput?.isWorking(session.id, serverActive: session.isActive) ?? session.isActive,
            forkParentTitle: forkParentTitle,
            last: ChatSearch.resultPreview(for: session, last: previews?.preview(for: session.key), words: words),
            query: model.isSearching ? model.searchText : nil,
            agentNote: agentNote(for: session, words: words),
            workspace: groupsByProject ? nil : projects.workspaceInfo(for: session),
            tools: runningTools, shapes: shapes, loadsMore: loadsMore,
            canMove: projects.isSupported, grouped: grouped,
            model: model, renaming: $renaming, moving: $moving
        )
        .equatable()
    }

    /// The name of the chat's agent while a search matched it, so a result found by "scout" says whose chat it is.
    private func agentNote(for session: SessionSummary, words: [String]) -> String? {
        guard !words.isEmpty else { return nil }
        let name = bots.agentName(forProfile: session.profile)
        return words.contains(where: { ChatSearch.matches(words: [$0], in: [name]) }) ? name : nil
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
    /// The text of an active search, whose matches the row marks.
    var query: String?
    /// The agent's name, while a search matched it (nothing else on the row says whose chat it is but the avatar).
    var agentNote: String?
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
    /// The row is under a project header: smaller avatar, indented.
    var grouped = false
    let model: ChatListViewModel
    @Binding var renaming: SessionSummary?
    @Binding var moving: SessionSummary?

    /// Compares what `SessionRow` draws without building one: its initializer is main-actor isolated (it reads the
    /// environment), and equality runs off the main actor.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.loadsMore == rhs.loadsMore && lhs.canMove == rhs.canMove && lhs.grouped == rhs.grouped
            && lhs.session == rhs.session && lhs.agent == rhs.agent
            && SessionRow.age(of: lhs.session, now: lhs.now) == SessionRow.age(of: rhs.session, now: rhs.now)
            && lhs.awaitingInput == rhs.awaitingInput && lhs.isWorking == rhs.isWorking
            && lhs.forkParentTitle == rhs.forkParentTitle && lhs.last == rhs.last && lhs.workspace == rhs.workspace
            && lhs.query == rhs.query && lhs.agentNote == rhs.agentNote
    }

    var body: some View {
        NavigationLink(value: ChatTarget.session(session.withoutSearchMatch)) {
            SessionRow(
                session: session, now: now, agent: agent, awaitingInput: awaitingInput, isWorking: isWorking,
                forkParentTitle: forkParentTitle, last: last, workspace: workspace,
                tools: tools, shapes: shapes, query: query, agentNote: agentNote,
                avatarBase: grouped ? ChatListView.groupedAvatar : RowAvatar.defaultSize
            )
            .padding(.leading, grouped ? ChatListView.groupedIndent : 0)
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
            .tint(Theme.ink)
            Button {
                Task { await model.setUnread(!session.unread, for: session) }
            } label: {
                Label(session.unread ? "Read" : "Unread", systemImage: session.unread ? "envelope.open" : "envelope.badge")
            }
            .tint(Theme.ink2)
        }
        // Full swipe runs the first action, Delete: the row goes once, and "Chat deleted · Undo" offers it back.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                model.delete(session)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(Theme.danger)
            Button {
                model.archive(session)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(Theme.ink2)
            if canMove {
                Button {
                    moving = session
                } label: {
                    Label("Move", systemImage: ChatMenuEntry.moveToProject.symbol)
                }
                .tint(Theme.ink2)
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

/// The bar's inline "Chats": opacity and a small slide follow the scroll (`progress`), reversed on the way down.
private struct InlineTitle: View {
    @Binding var progress: CGFloat

    var body: some View {
        Text("Chats").font(.headline).opacity(progress).offset(y: (1 - progress) * 5)
            .accessibilityHidden(true)
    }
}

/// The header row's big title (and the connection beside it) fades out as it reaches the bar: gone (at 0.7 of the range)
/// before the bar's own title is fully in.
private struct TitleFade: ViewModifier {
    @Binding var progress: CGFloat

    func body(content: Content) -> some View { content.opacity(max(0, 1 - progress / 0.7)) }
}
