import HermesCore
import SwiftUI

/// The chats of one project (or auto-discovered repo, or Home), split by branch and worktree: what a project's header or a
/// chat's project chip opens.
struct ProjectChatsView: View {
    let nodeID: String
    let session: AppSession
    @State private var renaming: SessionSummary?
    @State private var deleting: SessionSummary?
    @State private var moving: SessionSummary?
    @State private var now = Date()
    @State private var shapes = RowShapes<SessionKey, SessionRowShape>()
    @Environment(\.awaitingInput) private var awaitingInput
    @Environment(\.chatPreviews) private var previews
    @Environment(\.runningTools) private var runningTools
    @Environment(\.openChat) private var openChat

    private var projects: ProjectsModel { session.projects }
    private var chatList: ChatListViewModel { session.chatList }

    var body: some View {
        Group {
            if let node = projects.node(id: nodeID) {
                content(node)
            } else {
                ContentUnavailableView("This project is gone", systemImage: "folder.badge.questionmark")
            }
        }
        .navigationTitle(projects.node(id: nodeID)?.label ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .minuteClock($now)
        .toast(Bindable(chatList).toast)
        .sheet(item: $renaming) { chat in
            RenameSheet(session: chat) { title in Task { await chatList.rename(chat, to: title) } }
        }
        .sheet(item: $moving) { chat in
            WorkspacePickerSheet(
                model: WorkspacePickerModel(projects: projects, profile: chat.profile, mode: .move(currentFolder: chat.cwd)),
                title: "Move to Project"
            ) { choice in
                guard let choice else { return }
                Task { await projects.move(chat, to: choice) }
            }
        }
        .confirmationDialog(
            "Delete session?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { chat in
            Button("Delete", role: .destructive) { Task { await chatList.delete(chat) } }
        } message: { chat in
            Text("This will permanently delete “\(chat.displayTitle)”. This cannot be undone.")
        }
        .task {
            await chatList.loadMore(until: { complete })
        }
    }

    /// Every chat of the node that the chat list can know is loaded.
    private var complete: Bool {
        guard let node = projects.node(id: nodeID) else { return true }
        return projects.chats(inNode: nodeID, rows: chatList.sessions).count >= node.sessionCount
    }

    private func content(_ node: ProjectTreeNode) -> some View {
        let chats = projects.chats(inNode: nodeID, rows: chatList.sessions)
        let lanes = ProjectGrouping.lanes(of: node, rows: chats)
        let forkTitles = chatList.forkParentTitles()
        return List {
            if chats.isEmpty {
                ContentUnavailableView {
                    Label("No chats yet", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    if let workspace = projects.workspace(forNode: nodeID) {
                        Button("New Chat Here") { openChat(.newChat(profile: nil, workspace: workspace)) }
                            .buttonStyle(.glass)
                    }
                }
                .listRowSeparator(.hidden)
            }
            ForEach(lanes) { lane in
                Section {
                    ForEach(lane.rows, id: \.key) { chat in
                        row(chat, forkTitle: forkTitles[chat.key])
                    }
                } header: {
                    if lanes.count > 1 {
                        Label(lane.lane.label, systemImage: lane.lane.isMain ? "arrow.triangle.branch" : "arrow.triangle.pull")
                            .contentListHeader()
                            .accessibilityIdentifier("project.lane.\(lane.lane.label)")
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await chatList.refresh() }
        .animation(.snappy, value: lanes.flatMap { lane in lane.rows.map { "\(lane.id):\($0.key.storageKey)" } })
        .toolbar {
            if let workspace = projects.workspace(forNode: nodeID) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Chat Here", systemImage: "square.and.pencil") {
                        openChat(.newChat(profile: nil, workspace: workspace))
                    }
                    .accessibilityIdentifier("project.newChat")
                }
            }
        }
        .accessibilityIdentifier("project.chats")
    }

    private func row(_ chat: SessionSummary, forkTitle: String?) -> some View {
        SessionListRow(
            session: chat, now: now, agent: session.bots.avatarBadge(forProfile: chat.profile),
            awaitingInput: awaitingInput?.isAwaiting(chat.id) ?? false,
            isWorking: awaitingInput?.isWorking(chat.id, serverActive: chat.isActive) ?? chat.isActive,
            forkParentTitle: forkTitle, last: previews?.preview(for: chat.key), workspace: nil, tools: runningTools, shapes: shapes,
            loadsMore: false, canMove: true, model: chatList, renaming: $renaming, deleting: $deleting, moving: $moving
        )
        .equatable()
    }
}
