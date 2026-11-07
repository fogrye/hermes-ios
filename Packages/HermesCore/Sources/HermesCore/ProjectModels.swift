import Foundation

// MARK: - Stored projects (`projects.*` RPCs)

/// One folder of a project (`projects.db` `project_folders`).
public struct ProjectFolder: Hashable, Sendable, Codable, Identifiable {
    public var path: String
    public var label: String?
    public var isPrimary: Bool
    public var addedAt: Date?

    public var id: String { path }

    public init(path: String, label: String? = nil, isPrimary: Bool = false, addedAt: Date? = nil) {
        self.path = path
        self.label = label
        self.isPrimary = isPrimary
        self.addedAt = addedAt
    }

    enum CodingKeys: String, CodingKey {
        case path, label
        case isPrimary = "is_primary"
        case addedAt = "added_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        label = try c.decodeIfPresent(String.self, forKey: .label)?.nonEmptyTrimmed
        isPrimary = c.flexibleBool(.isPrimary)
        addedAt = c.unixDate(.addedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encode(isPrimary, forKey: .isPrimary)
        try c.encodeIfPresent(addedAt?.timeIntervalSince1970, forKey: .addedAt)
    }

    /// The folder's last path component, or its label when it has one.
    public var displayName: String { label ?? ProjectPath.lastComponent(path) }
}

/// A stored project of one profile (`projects.list`, `projects.get`). `color` and `icon` are exactly what the writer put
/// there: Desktop writes `hsl(210 68% 58%)` colours and codicon glyph names, this app writes `#RRGGBB` colours and the
/// same glyph names; neither is rewritten unless the user changes it.
public struct ProjectInfo: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var slug: String
    public var name: String
    public var description: String?
    public var icon: String?
    public var color: String?
    public var boardSlug: String?
    public var primaryPath: String?
    public var archived: Bool
    public var createdAt: Date?
    public var folders: [ProjectFolder]

    public init(
        id: String,
        slug: String = "",
        name: String,
        description: String? = nil,
        icon: String? = nil,
        color: String? = nil,
        boardSlug: String? = nil,
        primaryPath: String? = nil,
        archived: Bool = false,
        createdAt: Date? = nil,
        folders: [ProjectFolder] = []
    ) {
        self.id = id
        self.slug = slug
        self.name = name
        self.description = description
        self.icon = icon
        self.color = color
        self.boardSlug = boardSlug
        self.primaryPath = primaryPath
        self.archived = archived
        self.createdAt = createdAt
        self.folders = folders
    }

    enum CodingKeys: String, CodingKey {
        case id, slug, name, description, icon, color, archived, folders
        case boardSlug = "board_slug"
        case primaryPath = "primary_path"
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slug = (try? c.decodeIfPresent(String.self, forKey: .slug)) ?? ""
        name = try c.decode(String.self, forKey: .name)
        description = try? c.decodeIfPresent(String.self, forKey: .description)?.nonEmptyTrimmed
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)?.nonEmptyTrimmed
        color = try? c.decodeIfPresent(String.self, forKey: .color)?.nonEmptyTrimmed
        boardSlug = try? c.decodeIfPresent(String.self, forKey: .boardSlug)?.nonEmptyTrimmed
        primaryPath = try? c.decodeIfPresent(String.self, forKey: .primaryPath)?.nonEmptyTrimmed
        archived = c.flexibleBool(.archived)
        createdAt = c.unixDate(.createdAt)
        folders = (try? c.decodeIfPresent([ProjectFolder].self, forKey: .folders)) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(slug, forKey: .slug)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(boardSlug, forKey: .boardSlug)
        try c.encodeIfPresent(primaryPath, forKey: .primaryPath)
        try c.encode(archived, forKey: .archived)
        try c.encodeIfPresent(createdAt?.timeIntervalSince1970, forKey: .createdAt)
        try c.encode(folders, forKey: .folders)
    }

    /// The folder a chat in this project starts in: the primary folder, else the first one.
    public var workingDirectory: String? {
        primaryPath ?? folders.first(where: \.isPrimary)?.path ?? folders.first?.path
    }
}

/// `projects.list` / the answer of `projects.archive` and `projects.delete`: every project of the profile, archived
/// ones included, and which one is active.
public struct ProjectList: Hashable, Sendable, Codable {
    public var projects: [ProjectInfo]
    public var activeID: String?

    public init(projects: [ProjectInfo] = [], activeID: String? = nil) {
        self.projects = projects
        self.activeID = activeID
    }

    enum CodingKeys: String, CodingKey {
        case projects
        case activeID = "active_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = (try? c.decodeIfPresent([ProjectInfo].self, forKey: .projects)) ?? []
        activeID = try? c.decodeIfPresent(String.self, forKey: .activeID)?.nonEmptyTrimmed
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projects, forKey: .projects)
        try c.encodeIfPresent(activeID, forKey: .activeID)
    }

    public var active: ProjectInfo? { activeID.flatMap { id in projects.first { $0.id == id && !$0.archived } } }
}

// MARK: - The sidebar tree (`GET /api/profiles/projects/tree`)

/// One branch, linked worktree or kanban lane of a repo. `sessions` is empty in the REST tree (not hydrated).
public struct ProjectTreeLane: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var label: String
    public var path: String?
    public var isMain: Bool
    public var isKanban: Bool
    /// False for the path-only lane of a folder that is not a git checkout.
    public var isGit: Bool

    public init(id: String, label: String, path: String? = nil, isMain: Bool = false, isKanban: Bool = false, isGit: Bool = true) {
        self.id = id
        self.label = label
        self.path = path
        self.isMain = isMain
        self.isKanban = isKanban
        self.isGit = isGit
    }

    enum CodingKeys: String, CodingKey { case id, label, path, isMain, isKanban, isGit }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? id
        path = try? c.decodeIfPresent(String.self, forKey: .path)
        isMain = c.flexibleBool(.isMain)
        isKanban = c.flexibleBool(.isKanban)
        isGit = (try? c.decodeIfPresent(Bool.self, forKey: .isGit)) ?? true
    }
}

public struct ProjectTreeRepo: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var label: String
    public var path: String?
    public var groups: [ProjectTreeLane]
    public var sessionCount: Int

    public init(id: String, label: String, path: String? = nil, groups: [ProjectTreeLane] = [], sessionCount: Int = 0) {
        self.id = id
        self.label = label
        self.path = path
        self.groups = groups
        self.sessionCount = sessionCount
    }

    enum CodingKeys: String, CodingKey { case id, label, path, groups, sessionCount }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? id
        path = try? c.decodeIfPresent(String.self, forKey: .path)
        groups = (try? c.decodeIfPresent([ProjectTreeLane].self, forKey: .groups)) ?? []
        sessionCount = (try? c.decodeIfPresent(Int.self, forKey: .sessionCount)) ?? 0
    }
}

/// A project, an auto-discovered repo or the synthetic "Home" bucket of the tree.
public struct ProjectTreeNode: Hashable, Sendable, Codable, Identifiable {
    /// `p_<hex>` for a stored project; the repo root for an auto-discovered one; `__no_project__` for Home.
    public var id: String
    public var label: String
    public var path: String?
    public var color: String?
    public var icon: String?
    public var isAuto: Bool
    public var isNoProject: Bool
    public var sessionCount: Int
    public var lastActive: Date?
    public var repos: [ProjectTreeRepo]
    /// The newest few chats (the request's `preview_limit`), as the sidebar rows.
    public var previewSessions: [SessionSummary]
    /// Every chat of the node (ids only: ids are unique per profile, practically unique overall).
    public var sessionIDs: [String]
    /// The folder identity the server merged the profiles' nodes by.
    public var mergeKey: String?

    public static let noProjectID = "__no_project__"

    public init(
        id: String,
        label: String,
        path: String? = nil,
        color: String? = nil,
        icon: String? = nil,
        isAuto: Bool = false,
        isNoProject: Bool = false,
        sessionCount: Int = 0,
        lastActive: Date? = nil,
        repos: [ProjectTreeRepo] = [],
        previewSessions: [SessionSummary] = [],
        sessionIDs: [String] = [],
        mergeKey: String? = nil
    ) {
        self.id = id
        self.label = label
        self.path = path
        self.color = color
        self.icon = icon
        self.isAuto = isAuto
        self.isNoProject = isNoProject
        self.sessionCount = sessionCount
        self.lastActive = lastActive
        self.repos = repos
        self.previewSessions = previewSessions
        self.sessionIDs = sessionIDs
        self.mergeKey = mergeKey
    }

    enum CodingKeys: String, CodingKey {
        case id, label, path, color, icon, isAuto, isNoProject, sessionCount, lastActive, repos, previewSessions, mergeKey
        case sessionIDs = "sessionIds"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? id
        path = try? c.decodeIfPresent(String.self, forKey: .path)
        color = try? c.decodeIfPresent(String.self, forKey: .color)?.nonEmptyTrimmed
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)?.nonEmptyTrimmed
        isAuto = c.flexibleBool(.isAuto)
        isNoProject = c.flexibleBool(.isNoProject) || id == Self.noProjectID
        sessionCount = (try? c.decodeIfPresent(Int.self, forKey: .sessionCount)) ?? 0
        lastActive = c.unixDate(.lastActive)
        repos = (try? c.decodeIfPresent([ProjectTreeRepo].self, forKey: .repos)) ?? []
        previewSessions = (try? c.decodeIfPresent([SessionSummary].self, forKey: .previewSessions)) ?? []
        sessionIDs = (try? c.decodeIfPresent([String].self, forKey: .sessionIDs)) ?? []
        mergeKey = try? c.decodeIfPresent(String.self, forKey: .mergeKey)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encode(isAuto, forKey: .isAuto)
        try c.encode(isNoProject, forKey: .isNoProject)
        try c.encode(sessionCount, forKey: .sessionCount)
        try c.encodeIfPresent(lastActive?.timeIntervalSince1970, forKey: .lastActive)
        try c.encode(repos, forKey: .repos)
        try c.encode(previewSessions, forKey: .previewSessions)
        try c.encode(sessionIDs, forKey: .sessionIDs)
        try c.encodeIfPresent(mergeKey, forKey: .mergeKey)
    }

    /// A stored project the user made (neither an auto-discovered repo nor Home).
    public var isDeclared: Bool { !isAuto && !isNoProject }

    /// Whether the node's folder is a git checkout (some lane says so).
    public var isGit: Bool { repos.contains { $0.groups.contains(where: \.isGit) } }

    /// Every distinct lane of every repo, main lane first.
    public var lanes: [ProjectTreeLane] {
        repos.flatMap(\.groups).sorted { ($0.isMain ? 0 : 1) < ($1.isMain ? 0 : 1) }
    }
}

public struct ProjectTree: Hashable, Sendable, Codable {
    public var projects: [ProjectTreeNode]
    public var activeID: String?
    /// Profiles whose chats could not be read (the server answers the rest).
    public var errorCount: Int

    public init(projects: [ProjectTreeNode] = [], activeID: String? = nil, errorCount: Int = 0) {
        self.projects = projects
        self.activeID = activeID
        self.errorCount = errorCount
    }

    enum CodingKeys: String, CodingKey {
        case projects, errors
        case activeID = "active_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = try c.decode([ProjectTreeNode].self, forKey: .projects)
        activeID = try? c.decodeIfPresent(String.self, forKey: .activeID)?.nonEmptyTrimmed
        errorCount = (try? c.decodeIfPresent([JSONValue].self, forKey: .errors))?.count ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projects, forKey: .projects)
        try c.encodeIfPresent(activeID, forKey: .activeID)
    }

    public var home: ProjectTreeNode? { projects.first(where: \.isNoProject) }
}

// MARK: - Repos and checkouts

/// A git repo the server found (`projects.discover_repos`): scanned from disk or derived from chats.
public struct DiscoveredRepo: Hashable, Sendable, Codable, Identifiable {
    public var root: String
    public var label: String
    public var sessions: Int
    public var lastActive: Date?

    public var id: String { root }

    public init(root: String, label: String = "", sessions: Int = 0, lastActive: Date? = nil) {
        self.root = root
        self.label = label
        self.sessions = sessions
        self.lastActive = lastActive
    }

    enum CodingKeys: String, CodingKey {
        case root, label, sessions
        case lastActive = "last_active"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        root = try c.decode(String.self, forKey: .root)
        label = (try? c.decodeIfPresent(String.self, forKey: .label))?.nonEmptyTrimmed ?? ProjectPath.lastComponent(root)
        sessions = (try? c.decodeIfPresent(Int.self, forKey: .sessions)) ?? 0
        lastActive = c.unixDate(.lastActive)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(root, forKey: .root)
        try c.encode(label, forKey: .label)
        try c.encode(sessions, forKey: .sessions)
        try c.encodeIfPresent(lastActive?.timeIntervalSince1970, forKey: .lastActive)
    }
}

/// One checkout of a repo (`GET /api/git/worktrees`): the main tree first, then linked worktrees.
public struct GitWorktree: Hashable, Sendable, Codable, Identifiable {
    public var path: String
    public var branch: String?
    public var isMain: Bool
    public var detached: Bool
    public var locked: Bool

    public var id: String { path }

    public init(path: String, branch: String? = nil, isMain: Bool = false, detached: Bool = false, locked: Bool = false) {
        self.path = path
        self.branch = branch
        self.isMain = isMain
        self.detached = detached
        self.locked = locked
    }

    enum CodingKeys: String, CodingKey { case path, branch, isMain, detached, locked }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        branch = try? c.decodeIfPresent(String.self, forKey: .branch)?.nonEmptyTrimmed
        isMain = c.flexibleBool(.isMain)
        detached = c.flexibleBool(.detached)
        locked = c.flexibleBool(.locked)
    }

    /// The branch, or "Detached" for a detached HEAD, else the folder name.
    public var title: String { branch ?? (detached ? "Detached" : ProjectPath.lastComponent(path)) }
}

/// One branch of `GET /api/git/branches`: where it is checked out, when it is.
public struct GitBranch: Hashable, Sendable, Decodable, Identifiable {
    public var name: String
    public var checkedOut: Bool
    public var isDefault: Bool
    public var isRemote: Bool
    public var worktreePath: String?

    public var id: String { name }

    public init(name: String, checkedOut: Bool = false, isDefault: Bool = false, isRemote: Bool = false, worktreePath: String? = nil) {
        self.name = name
        self.checkedOut = checkedOut
        self.isDefault = isDefault
        self.isRemote = isRemote
        self.worktreePath = worktreePath
    }

    enum CodingKeys: String, CodingKey { case name, checkedOut, isDefault, isRemote, worktreePath }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        checkedOut = c.flexibleBool(.checkedOut)
        isDefault = c.flexibleBool(.isDefault)
        isRemote = c.flexibleBool(.isRemote)
        worktreePath = try? c.decodeIfPresent(String.self, forKey: .worktreePath)
    }
}

/// What `GET /api/git/status` says about one checkout: only whether it holds work that a removal would lose.
public struct GitStatus: Hashable, Sendable, Decodable {
    public var branch: String?
    public var changed: Int
    public var untracked: Int
    public var conflicted: Int

    public init(branch: String? = nil, changed: Int = 0, untracked: Int = 0, conflicted: Int = 0) {
        self.branch = branch
        self.changed = changed
        self.untracked = untracked
        self.conflicted = conflicted
    }

    enum CodingKeys: String, CodingKey { case branch, changed, untracked, conflicted }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        branch = try? c.decodeIfPresent(String.self, forKey: .branch)
        changed = (try? c.decodeIfPresent(Int.self, forKey: .changed)) ?? 0
        untracked = (try? c.decodeIfPresent(Int.self, forKey: .untracked)) ?? 0
        conflicted = (try? c.decodeIfPresent(Int.self, forKey: .conflicted)) ?? 0
    }

    public var isDirty: Bool { changed > 0 || untracked > 0 || conflicted > 0 }
}

/// `POST /api/git/worktree/add` answer: where the checkout went and on which branch.
public struct AddedWorktree: Hashable, Sendable, Decodable {
    public var path: String
    public var branch: String?
    public var repoRoot: String?

    public init(path: String, branch: String? = nil, repoRoot: String? = nil) {
        self.path = path
        self.branch = branch
        self.repoRoot = repoRoot
    }
}

/// How a new worktree is made: a new branch (named, optionally from a base) or an existing branch.
public enum NewWorktreeRequest: Hashable, Sendable {
    case newBranch(name: String, base: String?)
    case existingBranch(String)
}

/// `session.workspace.move` answer: where the chat now lives.
public struct WorkspaceMove: Hashable, Sendable {
    public var cwd: String
    public var branch: String?
    public var gitRepoRoot: String?

    public init(cwd: String, branch: String? = nil, gitRepoRoot: String? = nil) {
        self.cwd = cwd
        self.branch = branch
        self.gitRepoRoot = gitRepoRoot
    }
}

// MARK: - Writing projects

/// What `projects.create` takes.
public struct NewProject: Hashable, Sendable {
    public var name: String
    /// The first folder is the primary one unless `primaryPath` names another.
    public var folders: [String]
    public var primaryPath: String?
    public var description: String?
    public var color: String?
    public var icon: String?
    /// Also make it the active project.
    public var activate: Bool

    public init(
        name: String,
        folders: [String],
        primaryPath: String? = nil,
        description: String? = nil,
        color: String? = nil,
        icon: String? = nil,
        activate: Bool = false
    ) {
        self.name = name
        self.folders = folders
        self.primaryPath = primaryPath
        self.description = description
        self.color = color
        self.icon = icon
        self.activate = activate
    }
}

/// The display fields of `projects.update`. A `nil` field is left alone; an empty `color` or `icon` clears it.
public struct ProjectChanges: Hashable, Sendable {
    public var name: String?
    public var description: String?
    public var color: String?
    public var icon: String?

    public init(name: String? = nil, description: String? = nil, color: String? = nil, icon: String? = nil) {
        self.name = name
        self.description = description
        self.color = color
        self.icon = icon
    }

    public var isEmpty: Bool { name == nil && description == nil && color == nil && icon == nil }

    /// What differs between `project` and the edited values; only that is sent, so a colour or glyph Desktop wrote (an
    /// `hsl()` colour, a codicon name this app has no picker entry for) survives an edit that did not touch it.
    public static func diff(from project: ProjectInfo, name: String, description: String, color: String?, icon: String?) -> Self {
        var changes = Self()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty, trimmedName != project.name { changes.name = trimmedName }
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDescription != (project.description ?? "") { changes.description = trimmedDescription }
        if color != project.color { changes.color = color ?? "" }
        if icon != project.icon { changes.icon = icon ?? "" }
        return changes
    }
}

// MARK: - Paths

/// Path helpers for the host's paths, which this app only ever treats as text.
public enum ProjectPath {
    public static func lastComponent(_ path: String) -> String {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }

    /// `/private/tmp/x` and `/tmp/x` are the same folder on a Mac host; trailing separators do not matter.
    public static func key(_ path: String) -> String {
        var text = path.trimmingCharacters(in: .whitespaces)
        while text.count > 1, text.hasSuffix("/") || text.hasSuffix("\\") { text.removeLast() }
        if text.hasPrefix("/private/") { text.removeFirst("/private".count) }
        return text
    }

    /// Whether `path` is `folder` or inside it.
    public static func contains(folder: String, path: String) -> Bool {
        let folderKey = key(folder), pathKey = key(path)
        return pathKey == folderKey || pathKey.hasPrefix(folderKey + "/")
    }
}

extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
