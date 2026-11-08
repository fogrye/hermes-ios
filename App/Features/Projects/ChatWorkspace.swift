import Foundation
import HermesCore
import Observation

/// Where a new chat runs: what "Run In" picked, or the agent's active project. Passed to `session.create` as `cwd`.
struct ChatWorkspace: Hashable, Sendable {
    var cwd: String
    var projectID: String?
    var projectName: String?
    var color: String?
    var icon: String?
    /// The branch (or worktree) the folder is on, when the project is a git repo and a lane was picked.
    var branch: String?
    var isGit = false

    /// What the header chip shows for a chat that starts here.
    var info: ChatWorkspaceInfo? {
        guard let projectID, let projectName else { return nil }
        return ChatWorkspaceInfo(
            projectID: projectID, name: projectName, color: color, icon: icon, branch: branch, isGit: isGit, folder: cwd
        )
    }
}

/// What a chat's header chip says: the project the chat's folder belongs to and the branch it is on.
nonisolated struct ChatWorkspaceInfo: Hashable, Sendable {
    var projectID: String
    var name: String
    var color: String?
    var icon: String?
    var branch: String?
    var isAuto = false
    var isGit = false
    /// The folder the chat runs in (finds the project's node when its id is another agent's).
    var folder: String?
}

/// A chat screen's workspace, as the header chip and the Move action see it. The value is fixed when the screen is made
/// (from the cached project tree, so the chip is there in the first frame); a move or the server's own report updates it
/// in place.
@MainActor
@Observable
final class ChatWorkspaceState {
    private(set) var info: ChatWorkspaceInfo?
    /// A move is in flight (the menu item is disabled meanwhile).
    private(set) var isMoving = false
    /// The header offers a chip even without a project ("No project" on a chat that can be placed): the agent has projects.
    let offersRunIn: Bool

    init(_ info: ChatWorkspaceInfo? = nil, offersRunIn: Bool = false) {
        self.info = info
        self.offersRunIn = offersRunIn
    }

    /// The branch changed (session info, a move) without the project changing: the text is replaced, the chip stays.
    func update(branch: String?) {
        guard var current = info, current.branch != branch else { return }
        current.branch = branch
        info = current
    }

    func replace(_ new: ChatWorkspaceInfo?) {
        if info != new { info = new }
    }

    func setMoving(_ moving: Bool) {
        if isMoving != moving { isMoving = moving }
    }
}
