import Foundation
import HermesCore

/// What the workspace sheet of a chat offers: where the chat runs (project, branch, folder) and what can be done from there.
/// Pure: built from the chat's `ChatWorkspaceInfo`, the project tree's node for it and what the screen can do, so the rules
/// (which rows exist, which are enabled) are tested without a view.
struct WorkspaceSheetModel: Equatable {
    /// Where a row leads. The sheet closes first; the action runs once it is gone (a sheet cannot open another sheet).
    enum Action: Hashable {
        /// The file browser on the chat's folder.
        case files
        /// The project's own page (stored projects only).
        case project(id: String)
        /// The chats of the project's node.
        case chats(nodeID: String)
        /// A recent chat of the project.
        case chat(SessionSummary)
        /// A new chat in this folder.
        case newChat
        /// The Move to Project picker.
        case move
        case copyPath
    }

    struct Row: Identifiable, Equatable {
        var action: Action
        var title: String
        var subtitle: String?
        var symbol: String
        var isEnabled = true

        var id: String {
            if case let .chat(session) = action { return "chat:\(session.key.storageKey)" }
            return "\(action)"
        }
    }

    /// The project's name, or "No project".
    var title: String
    /// What kind of place it is, in words.
    var subtitle: String
    var branch: String?
    var folder: String?
    /// Whether a project (stored or a detected repository) is behind the chat: the header shows its avatar.
    var hasProject: Bool
    /// What the sheet lists first: the ways into the folder and project.
    var rows: [Row]
    /// The project's newest chats other than this one.
    var recent: [Row]
    /// Moving the chat is possible, or why not ("Moving…").
    var moveRow: Row?

    /// - Parameters:
    ///   - info: the chat's project and branch (`nil` for a chat without a project).
    ///   - folder: the folder the chat runs in (`nil` while the host decides).
    ///   - node: the project tree's node for the chat's folder.
    ///   - storedProjectID: the id of the stored project the chat belongs to (`nil` for a detected repository or none).
    ///   - currentChat: this chat's own id, left out of the recent chats.
    ///   - recentChats: the project's newest chats.
    ///   - canBrowseFiles: the dashboard serves the file browser.
    ///   - canMove: the host has projects (Move to Project is offered).
    ///   - isMoving: a move is under way.
    init(
        info: ChatWorkspaceInfo?,
        folder: String?,
        node: ProjectTreeNode?,
        storedProjectID: String?,
        currentChat: String? = nil,
        recentChats: [SessionSummary] = [],
        canBrowseFiles: Bool,
        canMove: Bool,
        isMoving: Bool,
        recentLimit: Int = 3
    ) {
        self.folder = folder ?? info?.folder
        branch = info?.branch
        hasProject = info != nil
        title = info?.name ?? "No project"
        if let info {
            subtitle = info.isAuto ? "Detected repository" : (info.isGit ? "Project · Git" : "Project")
        } else {
            subtitle = "Runs in the agent's default folder"
        }

        var rows: [Row] = []
        if canBrowseFiles {
            rows.append(Row(action: .files, title: "Files", subtitle: "Browse this folder", symbol: "folder"))
        }
        if let storedProjectID {
            rows.append(Row(action: .project(id: storedProjectID), title: "Project Page", subtitle: nil, symbol: "square.stack.3d.up"))
        }
        // A stored project's page already holds "All Chats" and the newest chats; only a detected repository (which has
        // no page) lists its chats here.
        if storedProjectID == nil, let node, !node.isNoProject {
            let count = node.sessionCount
            rows.append(
                Row(
                    action: .chats(nodeID: node.id), title: "Chats in \(node.label)",
                    subtitle: count == 1 ? "1 chat" : "\(count) chats", symbol: "bubble.left.and.bubble.right"
                )
            )
        }
        if info != nil, self.folder != nil {
            rows.append(Row(action: .newChat, title: "New Chat Here", subtitle: nil, symbol: "square.and.pencil"))
        }
        if self.folder != nil {
            rows.append(Row(action: .copyPath, title: "Copy Path", subtitle: nil, symbol: "doc.on.doc"))
        }
        self.rows = rows

        recent = storedProjectID != nil ? [] : ProjectHome.recentChats(recentChats.filter { $0.id != currentChat }, limit: recentLimit)
            .map { Row(action: .chat($0), title: $0.displayTitle, subtitle: nil, symbol: "bubble.left") }

        moveRow = canMove
            ? Row(
                action: .move, title: info == nil ? "Move to a Project…" : "Switch Project…",
                subtitle: isMoving ? "Moving…" : "Moves this chat's folder", symbol: "arrow.right.circle", isEnabled: !isMoving
            )
            : nil
    }
}

/// What a project's page leads with.
enum ProjectHome {
    static let recentLimit = 3

    /// The newest chats, as many as the page shows: the visible ones, in the order given (newest first).
    static func recentChats(_ chats: [SessionSummary], limit: Int = recentLimit) -> [SessionSummary] {
        Array(chats.filter { !$0.hidden && !$0.archived }.prefix(limit))
    }
}
