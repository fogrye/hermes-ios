import HermesCore
import SwiftUI
import UIKit

/// One stored project: its look, folders, checkouts (worktrees of a git project, added for a branch and removed) and the
/// actions on it (edit, default, archive, delete).
struct ProjectDetailView: View {
    /// A checkout the user asked to remove, with what removing it would lose.
    struct PendingRemoval: Identifiable, Equatable {
        var worktree: GitWorktree
        var plan: ProjectCheckouts.RemovalPlan

        var id: String { worktree.id }

        /// What the confirmation says. `GitStatus.changed` is every file git lists, untracked and conflicted ones included.
        var message: String {
            let folder = ProjectPath.lastComponent(worktree.path)
            switch plan {
            case .clean:
                return "The checkout in “\(folder)” is deleted from the host. Its branch stays."
            case let .dirty(status):
                let total = max(status.changed, status.untracked + status.conflicted)
                var detail: [String] = []
                if status.untracked > 0 { detail.append("\(status.untracked) untracked") }
                if status.conflicted > 0 { detail.append("\(status.conflicted) conflicted") }
                let suffix = detail.isEmpty ? "" : " (\(detail.joined(separator: ", ")))"
                return "“\(folder)” has \(total) changed file\(total == 1 ? "" : "s")\(suffix). Removing it discards them."
            case .refused:
                return "Hermes found changes in “\(folder)”. Removing it discards them."
            }
        }
    }

    /// A line of the worktree list: from the project tree on the first frame, from the host's checkout list once read.
    private struct CheckoutRow: Identifiable {
        var path: String
        var title: String
        var isMain: Bool
        var worktree: GitWorktree?

        var id: String { path }
        var canRemove: Bool { worktree.map { !$0.isMain && !$0.locked } ?? false }
    }

    let projectID: String
    let session: AppSession
    @State private var manager: ProjectsManager
    @State private var checkouts: ProjectCheckouts?
    @State private var editor: ProjectEditorRequest?
    @State private var addingWorktree = false
    @State private var removal: PendingRemoval?
    @State private var confirmingDelete = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openChat) private var openChat
    @Environment(\.openFiles) private var openFiles
    @Environment(\.filesStore) private var filesStore
    @Environment(\.chatPreviews) private var previews

    init(projectID: String, session: AppSession) {
        self.projectID = projectID
        self.session = session
        _manager = State(initialValue: ProjectsManager(projects: session.projects))
    }

    private var projects: ProjectsModel { session.projects }
    private var ref: ProjectsModel.ProjectRef? { manager.ref(forProjectID: projectID) }

    var body: some View {
        Group {
            if let ref {
                content(ref)
            } else {
                ContentUnavailableView("Project Not Found", systemImage: "folder.badge.questionmark")
            }
        }
        .navigationTitle(ref?.project.name ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .toast(Bindable(projects).toast)
        .sheet(item: $editor) { request in
            ProjectEditorView(request: request, manager: manager, projects: projects, agents: session.bots.bots)
        }
        .sheet(isPresented: $addingWorktree) {
            if let checkouts { NewWorktreeSheet(checkouts: checkouts, projects: projects) }
        }
        .confirmationDialog(
            removalTitle,
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            titleVisibility: .visible,
            presenting: removal
        ) { pending in
            Button(pending.plan == .clean ? "Remove Worktree" : "Remove and Discard Changes", role: .destructive) {
                remove(pending)
            }
        } message: { pending in
            Text(pending.message)
        }
        .confirmationDialog("Delete project?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Project", role: .destructive) { deleteProject() }
        } message: {
            Text("“\(ref?.project.name ?? "")” is removed from Hermes. Its folders and chats stay where they are.")
        }
        .task(id: gitPath) { await loadCheckouts() }
        .accessibilityIdentifier("project.detail")
    }

    // MARK: Content

    private func content(_ ref: ProjectsModel.ProjectRef) -> some View {
        let project = ref.project
        let isDefault = projects.lists[ProjectsModel.key(ref.profile)]?.activeID == project.id
        return List {
            Section {
                if !project.archived, let workspace = projects.workspace(of: project, folder: nil) {
                    Button("New Chat Here", systemImage: "square.and.pencil") {
                        openChat(.newChat(profile: ref.profile, workspace: workspace))
                    }
                    .accessibilityIdentifier("project.newChat")
                }
                if filesStore != nil, let folder = project.workingDirectory {
                    Button("Files", systemImage: "folder") {
                        openFiles(FilesLaunch(start: .folder(folder), profile: ref.profile, workingFolder: folder))
                    }
                    .accessibilityIdentifier("project.files")
                }
                if let nodeID = projects.nodeID(of: project) {
                    NavigationLink(value: ProjectRoute.chats(nodeID: nodeID)) {
                        Label("All Chats", systemImage: "bubble.left.and.bubble.right")
                            .badge(projects.chatCount(of: project))
                    }
                    .accessibilityIdentifier("project.chats.link")
                }
            } header: {
                header(project, isDefault: isDefault)
            }
            recentSection(project)
            foldersSection(project)
            if projects.isGit(project) { worktreesSection(ref) }
            actionsSection(ref, isDefault: isDefault)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .listRowBackground(Theme.surface)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editor = ProjectEditorRequest(kind: .edit(ref)) }
                    .accessibilityIdentifier("project.edit")
            }
        }
    }

    private func header(_ project: ProjectInfo, isDefault: Bool) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            ProjectAvatar(color: project.color, glyph: project.icon, isGit: projects.isGit(project), size: 56)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Text(project.name).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(3)
                    if isDefault { DefaultTag() }
                }
                if let description = project.description, !description.isEmpty {
                    Text(description).font(.subheadline).foregroundStyle(Theme.ink2)
                }
                if project.archived {
                    Label("Archived", systemImage: "archivebox").font(.footnote).foregroundStyle(Theme.ink2)
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .textCase(nil)
        .padding(.bottom, Theme.Spacing.s)
    }

    /// The project's newest chats (from the project tree, known in the first frame): what the page is for, before its folders and
    /// settings. A tap opens the chat.
    @ViewBuilder private func recentSection(_ project: ProjectInfo) -> some View {
        let recent = ProjectHome.recentChats(projects.nodeID(of: project).map { projects.chats(inNode: $0, rows: []) } ?? [])
        if !recent.isEmpty {
            Section {
                ForEach(recent, id: \.key) { chat in
                    NavigationLink(value: ChatTarget.session(chat)) {
                        SessionRow(
                            session: chat, now: Date(), agent: session.bots.avatarBadge(forProfile: chat.profile),
                            last: previews?.preview(for: chat.key)
                        )
                    }
                    .accessibilityIdentifier("project.recent.\(chat.id)")
                    .rowDivider(isLast: chat.key == recent.last?.key)
                }
            } header: {
                Text("Recent").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
            }
        }
    }

    private func foldersSection(_ project: ProjectInfo) -> some View {
        let primary = project.workingDirectory.map(ProjectPath.key)
        return Section {
            if project.folders.isEmpty {
                Text("No folders. Edit the project to add one.").foregroundStyle(Theme.ink2)
            }
            ForEach(project.folders) { folder in
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: "folder").foregroundStyle(Theme.ink2).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.displayName).font(.body.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(folder.path)
                            .font(Font.meta(.caption))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                            .truncationMode(.head).fadeTruncation()
                    }
                    Spacer(minLength: 0)
                    if ProjectPath.key(folder.path) == primary { Text("Primary").font(Font.meta(.caption)).foregroundStyle(Theme.ink3) }
                }
                .contextMenu {
                    Button("Copy Path", systemImage: "doc.on.doc") { UIPasteboard.general.string = folder.path }
                }
            }
        } header: {
            Text("Folders").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
        }
    }

    // MARK: Worktrees

    /// The project's git folder: where its checkouts are read and added.
    private var gitPath: String? {
        guard let project = ref?.project, projects.isGit(project) else { return nil }
        return project.workingDirectory
    }

    private func loadCheckouts() async {
        guard let path = gitPath else {
            checkouts = nil
            return
        }
        let model = ProjectCheckouts(projects: projects, repoPath: path)
        checkouts = model
        await model.load()
    }

    private func checkoutRows(_ project: ProjectInfo) -> [CheckoutRow] {
        if case let .loaded(trees)? = checkouts?.phase {
            return trees.map { CheckoutRow(path: $0.path, title: $0.title, isMain: $0.isMain, worktree: $0) }
        }
        guard let nodeID = projects.nodeID(of: project), let node = projects.node(id: nodeID) else { return [] }
        return node.lanes.filter { !$0.isKanban && $0.path != nil }.map {
            CheckoutRow(path: $0.path ?? $0.id, title: $0.label, isMain: $0.isMain, worktree: nil)
        }
    }

    private func worktreesSection(_ ref: ProjectsModel.ProjectRef) -> some View {
        let project = ref.project
        let rows = checkoutRows(project)
        return Section {
            ForEach(rows) { row in
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.ink2).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(Font.meta(.callout).weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(row.isMain ? "Main checkout" : ProjectPath.lastComponent(row.path))
                            .font(Font.meta(.caption))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if row.worktree?.locked == true { Image(systemName: "lock.fill").font(.caption).foregroundStyle(Theme.ink3) }
                }
                .swipeActions(edge: .trailing) {
                    if row.canRemove, let worktree = row.worktree {
                        Button("Remove", systemImage: "trash", role: .destructive) { requestRemoval(worktree) }
                    }
                }
                .contextMenu {
                    if let workspace = projects.workspace(of: project, folder: row.path, branch: row.worktree?.branch ?? row.title) {
                        Button("New Chat Here", systemImage: "square.and.pencil") {
                            openChat(.newChat(profile: ref.profile, workspace: workspace))
                        }
                    }
                    Button("Copy Path", systemImage: "doc.on.doc") { UIPasteboard.general.string = row.path }
                    if row.canRemove, let worktree = row.worktree {
                        Button("Remove Worktree", systemImage: "trash", role: .destructive) { requestRemoval(worktree) }
                    }
                }
                .accessibilityIdentifier("project.worktree.\(row.title)")
            }
            if checkouts != nil {
                Button("New Worktree…", systemImage: "plus") { addingWorktree = true }
                    .accessibilityIdentifier("project.worktree.new")
            }
        } header: {
            Text("Worktrees").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
        }
    }

    private func requestRemoval(_ worktree: GitWorktree) {
        guard let checkouts else { return }
        Task { removal = PendingRemoval(worktree: worktree, plan: await checkouts.plan(removing: worktree)) }
    }

    private func remove(_ pending: PendingRemoval) {
        guard let checkouts else { return }
        Task {
            let force = pending.plan != .clean
            if await checkouts.remove(pending.worktree, force: force) == .needsForce {
                removal = PendingRemoval(worktree: pending.worktree, plan: .refused)
            }
        }
    }

    private var removalTitle: String {
        guard let removal else { return "Remove worktree?" }
        return "Remove “\(removal.worktree.title)”?"
    }

    // MARK: Actions

    private func actionsSection(_ ref: ProjectsModel.ProjectRef, isDefault: Bool) -> some View {
        let archived = ref.project.archived
        return Section {
            if !archived {
                Button(isDefault ? "Clear Default" : "Make Default", systemImage: isDefault ? "star.slash" : "star") {
                    Task { await manager.setDefault(ref, isDefault: !isDefault) }
                }
                .accessibilityIdentifier("project.default")
            }
            Button(archived ? "Restore" : "Archive", systemImage: archived ? "arrow.uturn.backward" : "archivebox") {
                Task { await manager.setArchived(ref, archived: !archived) }
            }
            .accessibilityIdentifier("project.archive")
            Button("Delete Project", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                .accessibilityIdentifier("project.delete")
        }
    }

    private func deleteProject() {
        guard let ref else { return }
        Task {
            if await manager.delete(ref) { dismiss() }
        }
    }
}
