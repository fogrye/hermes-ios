import HermesCore
import SwiftUI

extension EnvironmentValues {
    /// The project tree and projects of the signed-in account (a chat's chip finds its project here).
    @Entry var projectsModel: ProjectsModel?
}

/// Which picker a chat's header opens: where a new chat runs, or the project an existing chat moves to.
enum WorkspacePickerKind: String, Identifiable {
    case runIn
    case move

    var id: String { rawValue }
}

extension ChatWorkspaceInfo {
    /// Where a chat started like this one runs (`nil` when the folder is not known).
    var workspace: ChatWorkspace? {
        folder.map {
            ChatWorkspace(cwd: $0, projectID: projectID, projectName: name, color: color, icon: icon, branch: branch, isGit: isGit)
        }
    }
}

extension View {
    /// The Run In / Move to Project sheets of a chat screen.
    func workspacePicker(_ kind: Binding<WorkspacePickerKind?>, model: ChatViewModel) -> some View {
        modifier(WorkspacePickerPresenter(kind: kind, model: model))
    }
}

private struct WorkspacePickerPresenter: ViewModifier {
    @Binding var kind: WorkspacePickerKind?
    let model: ChatViewModel
    @Environment(\.projectsModel) private var projects
    @Environment(\.openChat) private var openChat

    func body(content: Content) -> some View {
        content.sheet(item: $kind) { kind in
            if let projects {
                switch kind {
                case .runIn:
                    WorkspacePickerSheet(
                        model: WorkspacePickerModel(projects: projects, profile: model.target.profile, mode: .runIn), title: "Run In"
                    ) { choice in
                        let instance = (model.target.newChatInstance ?? 0) + 1
                        openChat(.newChat(profile: model.target.profile, instance: instance, workspace: choice), replacingCurrent: true)
                    }
                case .move:
                    WorkspacePickerSheet(
                        model: WorkspacePickerModel(
                            projects: projects, profile: model.target.profile, mode: .move(currentFolder: model.workspace.info?.folder)
                        ),
                        title: "Move to Project"
                    ) { choice in
                        guard let choice else { return }
                        Task { await move(to: choice, projects: projects) }
                    }
                }
            }
        }
    }

    private func move(to choice: ChatWorkspace, projects: ProjectsModel) async {
        guard let stored = model.storedSessionID else { return }
        model.workspace.setMoving(true)
        defer { model.workspace.setMoving(false) }
        let summary = SessionSummary(id: stored, title: model.title, profile: model.target.profile)
        guard let result = await projects.move(summary, to: choice) else { return }
        var moved = choice
        moved.branch = result.branch ?? choice.branch
        moved.cwd = result.cwd
        model.workspace.replace(moved.info)
    }
}

/// The row under a chat's navigation bar that says which project and branch the chat runs in. A tap opens the project's
/// chats (or, on a chat that has no project, or a new one that has not started, the sheet that picks one). It is part of the
/// chat's first frame: it exists when the chat opens (from the cached project tree) or never, and only its text is replaced.
struct WorkspaceChipRow: View {
    let model: ChatViewModel
    /// The chat is a new one that has not been started: the chip picks where it runs.
    let runIn: () -> Void
    /// The chat has no project (or one the chip cannot open): the chip picks a project to move it to.
    let move: () -> Void
    @Environment(\.openProject) private var openProject
    @Environment(\.projectsModel) private var projects

    var body: some View {
        let state = model.workspace
        if let info = state.info {
            HStack {
                chip(info: info) { tapped(info) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.xs)
        } else if state.offersRunIn {
            HStack {
                emptyChip { model.storedSessionID == nil ? runIn() : move() }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.xs)
        }
    }

    private func tapped(_ info: ChatWorkspaceInfo) {
        if model.storedSessionID == nil, model.target.newChatInstance != nil {
            runIn()
        } else if let node = projects?.node(for: info) {
            openProject(.chats(nodeID: node.id))
        } else {
            move()
        }
    }

    private func chip(info: ChatWorkspaceInfo, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ProjectAvatar(color: info.color, glyph: info.icon, isAuto: info.isAuto, isGit: info.isGit, size: 20)
                Text(info.name).lineLimit(1)
                if let branch = info.branch {
                    Image(systemName: "arrow.triangle.branch").font(.caption2).foregroundStyle(.secondary)
                    Text(branch).lineLimit(1).foregroundStyle(.secondary).contentTransition(.opacity)
                }
                if model.storedSessionID == nil {
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .font(.footnote.weight(.medium))
            .padding(.leading, 4)
            .padding(.trailing, Theme.Spacing.m)
            .padding(.vertical, 4)
            .glassEffect(.regular.interactive(), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel(accessibilityText(info))
        .accessibilityHint(model.storedSessionID == nil ? "Choose where this chat runs" : "Opens the project")
        .accessibilityIdentifier("chat.workspace")
    }

    private func emptyChip(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text("No project").lineLimit(1).foregroundStyle(.secondary)
                if model.storedSessionID == nil {
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, 6)
            .glassEffect(.regular.interactive(), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel("No project")
        .accessibilityHint(model.storedSessionID == nil ? "Choose where this chat runs" : "Move this chat to a project")
        .accessibilityIdentifier("chat.workspace")
    }

    private func accessibilityText(_ info: ChatWorkspaceInfo) -> String {
        info.branch.map { "Project \(info.name), branch \($0)" } ?? "Project \(info.name)"
    }
}
