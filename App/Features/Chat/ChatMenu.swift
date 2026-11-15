import Foundation

/// One entry of a chat menu. The header's "…" and the Chats list row's long-press menu draw their names, symbols and
/// identifiers from here, so "Rename…", "Pin" or "Delete" read the same wherever they are offered.
nonisolated enum ChatMenuEntry: Hashable {
    case agentSettings
    case files
    case artifacts
    case setGoal
    case undoLastTurn
    case contextUsage
    case pin(isPinned: Bool)
    case markUnread(isUnread: Bool)
    case rename
    case moveToProject
    case archive
    case delete

    var title: String {
        switch self {
        case .agentSettings: "Agent Settings"
        case .files: "Files"
        case .artifacts: "Artifacts"
        case .setGoal: "Set Goal…"
        case .undoLastTurn: "Undo Last Turn…"
        case .contextUsage: "Context Usage"
        case let .pin(isPinned): isPinned ? "Unpin" : "Pin"
        case let .markUnread(isUnread): isUnread ? "Mark as Read" : "Mark as Unread"
        case .rename: "Rename…"
        case .moveToProject: "Move to Project…"
        case .archive: "Archive"
        case .delete: "Delete"
        }
    }

    var symbol: String {
        switch self {
        case .agentSettings: "slider.horizontal.3"
        case .files: "folder"
        case .artifacts: "square.stack.3d.up"
        case .setGoal: "target"
        case .undoLastTurn: "arrow.uturn.backward"
        case .contextUsage: "gauge.with.dots.needle.33percent"
        case let .pin(isPinned): isPinned ? "pin.slash" : "pin"
        case let .markUnread(isUnread): isUnread ? "envelope.open" : "envelope.badge"
        case .rename: "pencil"
        case .moveToProject: "arrow.right.circle"
        case .archive: "archivebox"
        case .delete: "trash"
        }
    }

    var isDestructive: Bool { self == .delete }

    /// Accessibility identifier of the entry in the chat screen's header menu (`chat.menu.<name>`).
    var identifier: String {
        switch self {
        case .agentSettings: "chat.menu.agent"
        case .files: "chat.menu.files"
        case .artifacts: "chat.menu.artifacts"
        case .setGoal: "chat.menu.goal"
        case .undoLastTurn: "chat.menu.undo"
        case .contextUsage: "chat.menu.context"
        case .pin: "chat.menu.pin"
        case .markUnread: "chat.menu.unread"
        case .rename: "chat.menu.rename"
        case .moveToProject: "chat.menu.move"
        case .archive: "chat.menu.archive"
        case .delete: "chat.menu.delete"
        }
    }
}

/// What the chat screen's "…" menu lists, decided from the state of the chat and what the screen can do. Pure, so the rules
/// (an entry that would do nothing is left out, not dimmed; a duplicate of a nearer control is left out) are tested
/// without a view.
///
/// Where the entries that are not here went:
/// - Compress Context: the Context sheet (the toolbar gauge; "Context Usage" below while there is no gauge) and `/compress`.
/// - Branch Chat: Branch under the newest reply, and `/branch`.
/// - Goal, while one is set: the goal capsule under the navigation bar.
nonisolated struct ChatHeaderMenu: Equatable {
    nonisolated struct Inputs: Equatable {
        /// A Bot Chat: the agent's settings are one tap away.
        var isBot = false
        /// The dashboard serves the file browser.
        var canBrowseFiles = false
        /// The chat already has a goal (its capsule sits under the navigation bar and opens the goal sheet).
        var hasGoal = false
        /// A last turn exists and nothing runs, so it can be taken back.
        var canUndo = false
        /// The toolbar shows the context gauge (which opens the same sheet).
        var hasContextGauge = false
        /// A stored chat that is not a Bot Chat: rename, pin, move and delete are offered.
        var canManageSession = false
        var isPinned = false
        /// The host has projects and no move is under way.
        var canMove = false
    }

    /// The menu's own rows, top to bottom.
    let entries: [ChatMenuEntry]
    /// The "Chat" submenu: the chat's own housekeeping, Delete last. Empty means no submenu.
    let chat: [ChatMenuEntry]

    init(_ inputs: Inputs) {
        var entries: [ChatMenuEntry] = []
        if inputs.isBot { entries.append(.agentSettings) }
        if inputs.canBrowseFiles { entries.append(.files) }
        entries.append(.artifacts)
        if !inputs.hasGoal { entries.append(.setGoal) }
        if inputs.canUndo { entries.append(.undoLastTurn) }
        if !inputs.hasContextGauge { entries.append(.contextUsage) }
        self.entries = entries

        var chat: [ChatMenuEntry] = []
        if inputs.canManageSession {
            chat.append(.pin(isPinned: inputs.isPinned))
            chat.append(.rename)
            if inputs.canMove { chat.append(.moveToProject) }
            chat.append(.delete)
        }
        self.chat = chat
    }

    /// Rows the open menu shows at its top level (the submenu counts as one).
    var topLevelCount: Int { entries.count + (chat.isEmpty ? 0 : 1) }

    /// The name and symbol of the submenu.
    static let chatTitle = "Chat"
    static let chatSymbol = "bubble.left"
    static let chatIdentifier = "chat.menu.chat"
}

/// What the long-press menu of a Chats list row lists (the swipe actions hold the same verbs).
nonisolated struct SessionRowMenu: Equatable {
    let entries: [ChatMenuEntry]

    init(isPinned: Bool, isUnread: Bool, canMove: Bool) {
        var entries: [ChatMenuEntry] = [.pin(isPinned: isPinned), .rename]
        if canMove { entries.append(.moveToProject) }
        entries.append(.markUnread(isUnread: isUnread))
        entries.append(.archive)
        entries.append(.delete)
        self.entries = entries
    }
}
