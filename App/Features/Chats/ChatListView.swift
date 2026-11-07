import HermesCore
import SwiftUI

/// Root of the Chats tab: pinned + date-grouped sessions with search, swipe actions and context menus.
struct ChatListView: View {
    @Bindable var model: ChatListViewModel
    /// Names, colors and pictures of the agents (badges and the "New Chat with…" menu).
    let bots: BotsViewModel
    /// Pushes a chat screen on this tab's stack.
    var open: (ChatTarget) -> Void
    @State private var renaming: SessionSummary?
    @State private var deleting: SessionSummary?
    /// Ages and date sections are recomputed every minute (and on midnight rollover) by `minuteClock`.
    @State private var now = Date()
    @State private var isSearching = false
    /// The line counts of the rows on screen: a row keeps its height while it is visible.
    @State private var shapes = RowShapes<SessionKey, SessionRowShape>()
    @Environment(\.awaitingInput) private var awaitingInput
    @Environment(\.chatPreviews) private var previews
    @Environment(\.runningTools) private var runningTools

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
            .overlay(alignment: .bottomTrailing) { newChatButton }
            .contentMargins(.bottom, 72, for: .scrollContent)
            .task { await model.revalidate() }
            .minuteClock($now)
            .toast($model.toast)
            .sheet(item: $renaming) { session in
                RenameSheet(session: session) { title in
                    Task { await model.rename(session, to: title) }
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

    /// A floating glass button above the tab bar, within thumb reach. A tap starts a chat with Hermes; a long press
    /// offers every agent. The overlay lives in the safe area, so it moves with the minimizing tab bar.
    private var newChatButton: some View {
        Menu {
            Section("New Chat with…") {
                ForEach(newChatAgents) { bot in
                    Button(bot.title) { open(.newChat(profile: bot.name)) }
                        .accessibilityIdentifier("chats.newWith.\(bot.name)")
                }
            }
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
                .contentShape(.circle)
        } primaryAction: {
            open(.newChat(profile: nil))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .padding(.trailing, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.s)
        .accessibilityLabel("New session")
        .accessibilityIdentifier("chats.new")
    }

    // MARK: States

    /// Which screen the list shows; a change crossfades (skeleton → rows), the first appearance never animates. Rows whose
    /// agents are not known yet (a cold start with nothing cached) stay behind the skeleton until the Bots list has
    /// answered, so no row ever draws an avatar that then changes.
    private var stateKey: Int {
        if !model.hasRows, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, !model.hasRows { return 1 }
        if model.hasRows, !bots.firstPaintReleased, !bots.avatarsReady(forProfiles: model.sessions.map(\.profile)) { return 0 }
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
                    NavigationLink(value: ChatTarget.newChat(profile: nil)) {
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

    /// The grouped rows; their ages and the date sections follow `now`.
    private var list: some View {
        let sections = model.sections(now: now)
        let trigger = model.prefetchTrigger(in: sections)
        let forkTitles = model.forkParentTitles()
        return List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.sessions, id: \.key) { session in
                        row(for: session, now: now, loadsMore: trigger.contains(session.key), forkParentTitle: forkTitles[session.key])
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
        .refreshable { await model.refresh() }
        // Changes whenever rows are inserted, removed, moved between sections or re-pinned, so those animate.
        .animation(.snappy, value: sections.flatMap { section in section.sessions.map { "\(section.key):\($0.key.storageKey)" } })
        .accessibilityIdentifier("chats.list")
    }

    private func row(for session: SessionSummary, now: Date, loadsMore: Bool, forkParentTitle: String?) -> some View {
        SessionListRow(
            session: session, now: now, agent: bots.avatarBadge(forProfile: session.profile),
            awaitingInput: awaitingInput?.isAwaiting(session.id) ?? false,
            isWorking: awaitingInput?.isWorking(session.id, serverActive: session.isActive) ?? session.isActive,
            forkParentTitle: forkParentTitle,
            last: previews?.preview(for: session.key), tools: runningTools, shapes: shapes, loadsMore: loadsMore,
            model: model, renaming: $renaming, deleting: $deleting
        )
        .equatable()
    }

    /// Hermes first, then the other agents as the Bots tab orders them.
    private var newChatAgents: [BotProfile] {
        let defaultAgent = bots.bots.first(where: \.isDefault) ?? BotProfile(name: "default", isDefault: true)
        return [defaultAgent] + BotsViewModel.sorted(bots.bots.filter { !$0.isDefault })
    }
}

/// One list row with its navigation, swipe actions and context menu. Equatable on what it shows (the session and its age
/// text), so a refetch or the minute tick re-evaluates only the rows whose content changed; the model and the bindings
/// it holds are stable references, so skipping a body never leaves a stale action behind.
private struct SessionListRow: View, Equatable {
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
    /// What running turns do (the live line): a stable reference, read by the row only while the chat is active.
    let tools: RunningTools?
    /// Keeps the row's line counts while it is on screen (a reference, not part of what the row shows).
    let shapes: RowShapes<SessionKey, SessionRowShape>
    /// One of the last rows: its appearance loads the next page.
    let loadsMore: Bool
    let model: ChatListViewModel
    @Binding var renaming: SessionSummary?
    @Binding var deleting: SessionSummary?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.loadsMore == rhs.loadsMore
            && SessionRow(
                session: lhs.session, now: lhs.now, agent: lhs.agent, awaitingInput: lhs.awaitingInput, isWorking: lhs.isWorking,
                forkParentTitle: lhs.forkParentTitle, last: lhs.last
            )
            == SessionRow(
                session: rhs.session, now: rhs.now, agent: rhs.agent, awaitingInput: rhs.awaitingInput, isWorking: rhs.isWorking,
                forkParentTitle: rhs.forkParentTitle, last: rhs.last
            )
    }

    var body: some View {
        NavigationLink(value: ChatTarget.session(session)) {
            SessionRow(
                session: session, now: now, agent: agent, awaitingInput: awaitingInput, isWorking: isWorking,
                forkParentTitle: forkParentTitle, last: last,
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
