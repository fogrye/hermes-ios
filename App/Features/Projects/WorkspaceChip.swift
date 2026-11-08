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
