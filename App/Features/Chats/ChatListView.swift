import HermesCore
import SwiftUI

/// Root of the Chats tab: pinned + date-grouped sessions with search, swipe actions and context menus.
struct ChatListView: View {
    @Bindable var model: ChatListViewModel
    /// Whether this tab is the selected one (the search field is shown again when it is selected).
    var isActive = true
    @State private var renaming: SessionSummary?
    @State private var deleting: SessionSummary?
    /// Ages and date sections are recomputed every minute (and on midnight rollover) by `minuteClock`.
    @State private var now = Date()

    var body: some View {
        content
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .navigationTitle("Chats")
            .lateSearchable(text: $model.searchText, prompt: "Search sessions", isActive: isActive, settleKey: stateKey == 0 ? 0 : 1)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink(value: ChatTarget.newChat(profile: nil)) {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New session")
                    .accessibilityIdentifier("chats.new")
                }
            }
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

    // MARK: States

    /// Which screen the list shows; a change crossfades (skeleton → rows), the first appearance never animates.
    private var stateKey: Int {
        if model.sessions.isEmpty, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, model.sessions.isEmpty { return 1 }
        return model.isEmpty ? 2 : 3
    }

    @ViewBuilder private var content: some View {
        switch stateKey {
        case 0:
            skeleton.transition(.opacity)
        case 1:
            ContentUnavailableView {
                Label("Could not load sessions", systemImage: "wifi.exclamationmark")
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
        return List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.sessions) { session in
                        row(for: session, now: now)
                    }
                } header: {
                    Text(section.title)
                        .font(.subheadline.weight(.semibold))
                        // Explicit colour: list headers are already secondary, and `.secondary` on top dims them twice.
                        .foregroundStyle(Color(.secondaryLabel))
                        .textCase(nil)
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
        .animation(.snappy, value: sections.flatMap { section in section.sessions.map { "\(section.key):\($0.id)" } })
        .accessibilityIdentifier("chats.list")
    }

    private func row(for session: SessionSummary, now: Date) -> some View {
        SessionListRow(session: session, now: now, model: model, renaming: $renaming, deleting: $deleting).equatable()
    }
}

/// One list row with its navigation, swipe actions and context menu. Equatable on what it shows (the session and its age
/// text), so a refetch or the minute tick re-evaluates only the rows whose content changed; the model and the bindings
/// it holds are stable references, so skipping a body never leaves a stale action behind.
private struct SessionListRow: View, Equatable {
    let session: SessionSummary
    let now: Date
    let model: ChatListViewModel
    @Binding var renaming: SessionSummary?
    @Binding var deleting: SessionSummary?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        SessionRow(session: lhs.session, now: lhs.now) == SessionRow(session: rhs.session, now: rhs.now)
    }

    var body: some View {
        NavigationLink(value: ChatTarget.session(session)) {
            SessionRow(session: session, now: now)
        }
        .accessibilityIdentifier("chat.row.\(session.id)")
        .onAppear { Task { await model.rowAppeared(session) } }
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
