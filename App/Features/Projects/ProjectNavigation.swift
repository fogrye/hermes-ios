import SwiftUI

/// Where the Projects feature navigates to. Pushed onto the stack of the tab the user is in.
enum ProjectRoute: Hashable {
    /// The chats of one node of the project tree, grouped by branch and worktree.
    case chats(nodeID: String)
}

/// Opens a project screen from anywhere (a project header in the Chats list, a chat's project chip).
struct OpenProjectAction {
    var perform: @MainActor (ProjectRoute) -> Void

    @MainActor func callAsFunction(_ route: ProjectRoute) {
        perform(route)
    }
}

extension EnvironmentValues {
    @Entry var openProject = OpenProjectAction { _ in }
}

/// The screen a `ProjectRoute` pushes.
struct ProjectRouteView: View {
    let route: ProjectRoute
    let session: AppSession

    var body: some View {
        switch route {
        case let .chats(nodeID):
            ProjectChatsView(nodeID: nodeID, session: session)
        }
    }
}
