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
    private let projects: ProjectsModel
    private(set) var checkouts: [String: Checkouts] = [:]
    private(set) var openProjects: Set<String> = []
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

    /// Opens or closes a git project's checkouts (reading them the first time).
    func toggleCheckouts(of project: ProjectInfo) async {
        if openProjects.contains(project.id) {
            openProjects.remove(project.id)
            return
        }
        openProjects.insert(project.id)
        guard checkouts[project.id] == nil || checkouts[project.id] == .failed, let path = project.workingDirectory else { return }
        checkouts[project.id] = .loading
        do {
            checkouts[project.id] = .loaded(try await projects.service.gitWorktrees(path: path))
        } catch {
            checkouts[project.id] = .failed
        }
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
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspacePickerModel, title: String, pick: @escaping (ChatWorkspace?) -> Void) {
        _model = State(initialValue: model)
        self.title = title
        self.pick = pick
    }

    var body: some View {
        NavigationStack {
            List {
                if model.mode == .runIn {
                    Section {
                        Button {
                            choose(nil)
                        } label: {
                            HStack(spacing: Theme.Spacing.m) {
                                ProjectAvatar(isNoProject: true, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("No project").foregroundStyle(.primary)
                                    Text("Hermes picks the folder").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if !model.hasDefault { DefaultTag() }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("runin.none")
                        .contextMenu {
                            if model.hasDefault {
                                Button("Make Default", systemImage: "star") { Task { await model.setDefault(nil) } }
                            }
                        }
                    }
                }
                Section {
                    if model.rows.isEmpty {
                        emptyRow
                    }
                    ForEach(model.rows) { row in
                        projectRow(row)
                        if model.openProjects.contains(row.id) { checkoutRows(row) }
                    }
                } header: {
                    Text("Projects").contentListHeader()
                } footer: {
                    if model.mode == .runIn, !model.rows.isEmpty {
                        Text("New chats start in the default project. Use the menu on a project to change it.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task { await model.load() }
            .animation(.snappy, value: model.openProjects)
            .accessibilityIdentifier("workspace.picker")
        }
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
                Text("Loading projects…").foregroundStyle(.secondary)
            }
        } else {
            Text("No projects yet. Create one from the Chats menu → Projects.").foregroundStyle(.secondary)
        }
    }

    private func projectRow(_ row: WorkspacePickerModel.Row) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Button {
                choose(model.choice(project: row.project))
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    ProjectAvatar(color: row.project.color, glyph: row.project.icon, isGit: row.isGit, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.project.name).foregroundStyle(.primary).lineLimit(2)
                        Text(row.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if row.isDefault, model.mode == .runIn { DefaultTag() }
                    if row.isCurrent { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("runin.project.\(row.id)")
            if row.isGit {
                Button {
                    Task { await model.toggleCheckouts(of: row.project) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(model.openProjects.contains(row.id) ? 90 : 0))
                        .frame(width: 32, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.openProjects.contains(row.id) ? "Hide worktrees" : "Show worktrees")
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
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Project options")
                .accessibilityIdentifier("runin.menu.\(row.id)")
            }
        }
    }

    @ViewBuilder private func checkoutRows(_ row: WorkspacePickerModel.Row) -> some View {
        switch model.checkouts[row.id] {
        case .loaded(let trees):
            ForEach(trees) { tree in
                Button {
                    choose(model.choice(project: row.project, checkout: tree))
                } label: {
                    HStack(spacing: Theme.Spacing.s) {
                        Image(systemName: "arrow.triangle.branch")
                            .foregroundStyle(.secondary)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tree.title).foregroundStyle(.primary).lineLimit(2)
                            Text(tree.isMain ? "Main checkout" : ProjectPath.lastComponent(tree.path))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if model.isCurrentCheckout(tree) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.leading, Theme.Spacing.xl)
                .accessibilityIdentifier("runin.checkout.\(tree.title)")
            }
        case .failed:
            Text("Couldn't read the worktrees.").font(.footnote).foregroundStyle(.secondary).padding(.leading, Theme.Spacing.xl)
        case .loading, nil:
            ProgressView().frame(maxWidth: .infinity).padding(.leading, Theme.Spacing.xl)
        }
    }
}

/// "Default" next to the project that is the agent's default for new chats.
struct DefaultTag: View {
    var body: some View {
        Text("Default")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: .capsule)
    }
}
