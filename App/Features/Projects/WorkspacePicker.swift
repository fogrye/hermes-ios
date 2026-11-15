import HermesCore
import Observation
import SwiftUI

/// Chooses where a chat runs: a stored project (its primary folder) or one of a git project's checkouts (a worktree or
/// branch), as Desktop's project rows do. Projects own the working directory: there is no arbitrary-folder picker.
/// Serves "Run In" (a new chat) and "Move to Project…" (a chat that exists).
@MainActor
@Observable
final class WorkspacePickerModel {
    enum Mode: Equatable {
        /// A new chat: "No project" is a choice, the agent's default project is marked.
        case runIn
        /// An existing chat: `currentFolder` is where it runs now.
        case move(currentFolder: String?)
    }

    /// The checkouts of one git project, read when its row is opened.
    enum Checkouts: Equatable {
        case loading
        case loaded([GitWorktree])
        case failed
    }

    struct Row: Identifiable, Equatable {
        var project: ProjectInfo
        var subtitle: String
        var isDefault: Bool
        var isGit: Bool
        /// The chat is in one of the project's folders already (Move).
        var isCurrent: Bool

        var id: String { project.id }
    }

    let mode: Mode
    let profile: String?
    let projects: ProjectsModel
    private(set) var checkouts: [String: Checkouts] = [:]
    /// The git project whose checkouts the Worktrees card lists: the one whose chevron was tapped, else the default or current
    /// git project, else the first.
    private var focusedID: String?
    private(set) var isLoading = false

    init(projects: ProjectsModel, profile: String?, mode: Mode) {
        self.projects = projects
        self.profile = ProfileScope.normalized(profile)
        self.mode = mode
    }

    var list: ProjectList? { projects.lists[ProjectsModel.key(profile)] }

    /// The agent's active projects, newest first as the server lists them (archived ones are not offered).
    var rows: [Row] {
        guard let list else { return [] }
        return list.projects.filter { !$0.archived }.map { project in
            Row(
                project: project,
                subtitle: project.workingDirectory.map(ProjectPath.lastComponent) ?? "No folder",
                isDefault: list.activeID == project.id,
                isGit: projects.isGit(project),
                isCurrent: isCurrent(project)
            )
        }
    }

    var hasDefault: Bool { list?.active != nil }

    /// The git project the Worktrees card is about (`nil` when no project is a git checkout).
    var worktreeRow: Row? {
        let git = rows.filter(\.isGit)
        return git.first { $0.id == focusedID } ?? git.first { $0.isCurrent || $0.isDefault } ?? git.first
    }

    /// A card is there for more than one git project: its title says which.
    var hasSeveralGitProjects: Bool { rows.filter(\.isGit).count > 1 }

    func isCurrentCheckout(_ worktree: GitWorktree) -> Bool {
        guard case let .move(folder) = mode, let folder else { return false }
        return ProjectPath.key(folder) == ProjectPath.key(worktree.path)
    }

    private func isCurrent(_ project: ProjectInfo) -> Bool {
        guard case let .move(folder) = mode, let folder else { return false }
        return project.folders.contains { ProjectPath.contains(folder: $0.path, path: folder) }
    }

    func load() async {
        guard list == nil else { return }
        isLoading = true
        await projects.ensureList(forProfile: profile)
        isLoading = false
    }

    /// Reads the checkouts of the project the Worktrees card shows (the first time it is shown, or after a failure).
    func loadCheckouts() async {
        guard let project = worktreeRow?.project, checkouts[project.id] == nil || checkouts[project.id] == .failed else { return }
        await readCheckouts(of: project)
    }

    /// Shows `project`'s checkouts in the Worktrees card.
    func focus(_ project: ProjectInfo) async {
        focusedID = project.id
        await loadCheckouts()
    }

    /// Reads the checkouts again (a worktree was just added).
    func reloadCheckouts() async {
        guard let project = worktreeRow?.project else { return }
        await readCheckouts(of: project, keepingShown: true)
    }

    private func readCheckouts(of project: ProjectInfo, keepingShown: Bool = false) async {
        guard let path = project.workingDirectory else { return }
        if !keepingShown { checkouts[project.id] = .loading }
        do {
            checkouts[project.id] = .loaded(try await projects.service.gitWorktrees(path: path))
        } catch {
            if !keepingShown { checkouts[project.id] = .failed }
        }
    }

    /// The model behind "New Worktree…" for the Worktrees card's project.
    func newWorktree() -> ProjectCheckouts? {
        worktreeRow?.project.workingDirectory.map { ProjectCheckouts(projects: projects, repoPath: $0) }
    }

    /// What picking `project` (or one of its checkouts) stands for.
    func choice(project: ProjectInfo, checkout: GitWorktree? = nil) -> ChatWorkspace? {
        projects.workspace(of: project, folder: checkout?.path, branch: checkout?.branch)
    }

    /// Makes `project` where the agent's new chats start; `nil` clears that.
    func setDefault(_ project: ProjectInfo?) async {
        await projects.setActive(project?.id, profile: profile)
    }
}

/// The Run In / Move to Project sheet.
struct WorkspacePickerSheet: View {
    @State private var model: WorkspacePickerModel
    let title: String
    /// `nil` is "No project" (only offered by Run In).
    let pick: (ChatWorkspace?) -> Void
    @State private var addingWorktree: WorktreeRequest?
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspacePickerModel, title: String, pick: @escaping (ChatWorkspace?) -> Void) {
        _model = State(initialValue: model)
        self.title = title
        self.pick = pick
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.rows.isEmpty {
                        emptyRow
                    }
                    ForEach(model.rows) { row in
                        projectRow(row)
                    }
                    if model.mode == .runIn {
                        Button {
                            choose(nil)
                        } label: {
                            HStack(spacing: Theme.Spacing.m) {
                                ProjectAvatar(isNoProject: true, size: 30, tile: true)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("No project").font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                                    Text("default").font(Font.meta(.caption2)).foregroundStyle(Theme.ink3)
                                }
                                Spacer(minLength: 0)
                                if !model.hasDefault { Image(systemName: "checkmark").foregroundStyle(Theme.ink) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("runin.none")
                        .contextMenu {
                            if model.hasDefault {
                                Button("Make Default", systemImage: "star") { Task { await model.setDefault(nil) } }
                            }
                        }
                    }
                } header: {
                    // The description sits in the header (a row of its own left a blank band above it).
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        Text("A project is a folder on the Hermes host that chats run in.")
                            .font(.subheadline).foregroundStyle(Theme.ink2).textCase(nil).padding(.horizontal, 4)
                        GraphiteHeader("Project")
                    }
                } footer: {
                    if model.mode == .runIn, !model.rows.isEmpty {
                        Text("The checked project is where new chats start.").foregroundStyle(Theme.ink3)
                    }
                }
                .graphiteCard()
                worktreesSection
            }
            .listStyle(.insetGrouped)
            .graphiteForm()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("workspace.picker.done")
                }
            }
            .task {
                await model.load()
                await model.loadCheckouts()
            }
            .animation(.snappy, value: model.worktreeRow?.id)
            .sheet(
                item: $addingWorktree,
                onDismiss: { Task { await model.reloadCheckouts() } },
                content: { NewWorktreeSheet(checkouts: $0.model, projects: model.projects) }
            )
            .accessibilityIdentifier("workspace.picker")
        }
        .tint(Theme.ink)
        .presentationDetents([.medium, .large])
    }

    private func choose(_ choice: ChatWorkspace?) {
        dismiss()
        pick(choice)
    }

    @ViewBuilder private var emptyRow: some View {
        if model.isLoading {
            HStack {
                ProgressView()
                Text("Loading projects…").foregroundStyle(Theme.ink2)
            }
        } else {
            Text("No projects yet. Create one from the Chats menu → Projects.").foregroundStyle(Theme.ink2)
        }
    }

    private func projectRow(_ row: WorkspacePickerModel.Row) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Button {
                choose(model.choice(project: row.project))
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    ProjectAvatar(
                        color: row.project.color, glyph: row.project.icon, isGit: row.isGit, size: 30, tile: true
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.project.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(2)
                        Text(row.subtitle).font(Font.meta(.caption2)).foregroundStyle(Theme.ink3).lineLimit(1)
                            .fadeMiddleTruncation()
                    }
                    Spacer(minLength: 0)
                    if (row.isDefault && model.mode == .runIn) || row.isCurrent {
                        Image(systemName: "checkmark").foregroundStyle(Theme.ink)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("runin.project.\(row.id)")
            if row.isGit {
                Button {
                    Task { await model.focus(row.project) }
                } label: {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(model.worktreeRow?.id == row.id ? Theme.ink : Theme.ink3)
                        .frame(width: 32, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show worktrees")
                .accessibilityIdentifier("runin.lanes.\(row.id)")
            }
            if model.mode == .runIn {
                Menu {
                    if row.isDefault {
                        Button("Clear Default", systemImage: "star.slash") { Task { await model.setDefault(nil) } }
                    } else {
                        Button("Make Default", systemImage: "star") { Task { await model.setDefault(row.project) } }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 32, height: 32)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Project options")
                .accessibilityIdentifier("runin.menu.\(row.id)")
            }
        }
    }

    /// The Worktrees card of a git project: its main checkout, the worktrees it has and "New Worktree…" (amber).
    @ViewBuilder private var worktreesSection: some View {
        if let row = model.worktreeRow {
            Section {
                switch model.checkouts[row.id] {
                case .loaded(let trees):
                    ForEach(trees) { tree in checkoutRow(tree, of: row) }
                    newWorktreeRow
                case .failed:
                    Text("Couldn't read the worktrees.").font(.footnote).foregroundStyle(Theme.ink2)
                case .loading, nil:
                    ProgressView().frame(maxWidth: .infinity)
                }
            } header: {
                GraphiteHeader(model.hasSeveralGitProjects ? "Worktrees · \(row.project.name)" : "Worktrees")
            }
            .graphiteCard()
        }
    }

    private func checkoutRow(_ tree: GitWorktree, of row: WorkspacePickerModel.Row) -> some View {
        Button {
            choose(model.choice(project: row.project, checkout: tree))
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 30, height: 30)
                    .background(Theme.fill, in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    if tree.isMain {
                        Text("Main checkout").font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(tree.branch ?? "main").font(Font.meta(.caption2)).foregroundStyle(Theme.ink3).lineLimit(1)
                            .fadeMiddleTruncation()
                    } else {
                        Text(tree.title).font(Font.meta(.subheadline).weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                            .fadeMiddleTruncation()
                        Text("../\(ProjectPath.lastComponent(tree.path))")
                            .font(Font.meta(.caption2)).foregroundStyle(Theme.ink3).lineLimit(1)
                            .fadeMiddleTruncation()
                    }
                }
                Spacer(minLength: 0)
                if model.isCurrentCheckout(tree) { Image(systemName: "checkmark").foregroundStyle(Theme.ink) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("runin.checkout.\(tree.title)")
    }

    private var newWorktreeRow: some View {
        Button {
            if let checkouts = model.newWorktree() { addingWorktree = WorktreeRequest(model: checkouts) }
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.signalInk)
                    .frame(width: 30, height: 30)
                    .background(Theme.signal.opacity(0.18), in: .rect(cornerRadius: 8))
                Text("New Worktree…").font(.subheadline.weight(.medium)).foregroundStyle(Theme.signalInk)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("runin.newWorktree")
    }
}

/// "New Worktree…" from the Run In sheet: the checkouts model of the project it is for.
private struct WorktreeRequest: Identifiable {
    let id = UUID()
    let model: ProjectCheckouts
}

/// "Default" next to the project that is the agent's default for new chats.
struct DefaultTag: View {
    var body: some View {
        Text("Default")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.ink2)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.fill, in: .capsule)
    }
}
