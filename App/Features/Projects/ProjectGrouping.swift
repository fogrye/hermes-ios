import Foundation
import HermesCore

/// What a project row in the grouped list needs: the node's identity and look, without its heavy payload.
nonisolated struct ProjectHeader: Hashable, Sendable {
    var id: String
    var label: String
    var color: String?
    var icon: String?
    var isAuto: Bool
    var isNoProject: Bool
    var isGit: Bool
    /// The folder a chat started here runs in (the project's primary folder).
    var path: String?
    /// The git branches and worktrees the project has (0 for a plain folder).
    var branchCount: Int

    init(_ node: ProjectTreeNode) {
        id = node.id
        label = node.label
        color = node.color
        icon = node.icon
        isAuto = node.isAuto
        isNoProject = node.isNoProject
        isGit = node.isGit
        path = node.path
        // Home is not a repository: its lanes are a bookkeeping detail, never "1 branch".
        branchCount = node.isNoProject ? 0 : node.lanes.count { $0.isGit && !$0.isKanban }
    }

    /// A stored project (not an auto-discovered repo, not Home).
    var isDeclared: Bool { !isAuto && !isNoProject }
}

/// One project of the grouped Chats list: its newest chats (all of them when expanded) and how many it has.
nonisolated struct ProjectSection: Identifiable, Hashable, Sendable {
    var header: ProjectHeader
    var rows: [SessionSummary]
    /// Every chat of the project that is not pinned (the server's count, or the rows when more are known). Under a status
    /// filter (`noun` set) it is the number of matching rows, so the header and the rows always agree.
    var total: Int
    var isExpanded: Bool
    /// What a status filter calls the rows kept ("waiting", "running"); `nil` when the list is not narrowed by status.
    var noun: String?

    var id: String { header.id }

    /// Chats the collapsed project does not show ("Show all 9").
    var hiddenCount: Int { max(0, total - rows.count) }
}

/// A status filter laid over the project layout (Desktop's one predicate for the flat list and the project lanes): only the
/// loaded rows that pass it are grouped (the tree's own preview rows and chat counts know nothing of the live status), every
/// match is shown (no "Show all"), and a project left without a match has no section.
nonisolated struct StatusNarrowing {
    var noun: String
    var keep: (SessionSummary) -> Bool
}

/// The Chats list in project grouping: the pinned rows first (as in date grouping), then one section per project.
nonisolated struct ProjectLayout: Equatable, Sendable {
    var pinned: [SessionSummary]
    var sections: [ProjectSection]
}

/// Which node of the project tree a chat belongs to. The server's answer comes first (a node lists the ids of its chats);
/// a chat the tree does not list (the server names only the first agent's ids of a folder two agents share, and a chat
/// that is newer than the tree) is placed by its folder: the longest folder of a node that holds its repo root or its
/// working directory, a stored project before an auto-discovered repo, else Home.
nonisolated struct ProjectIndex: Sendable {
    private struct Folder {
        var key: String
        var nodeID: String
        var declared: Bool
    }

    private let idToNode: [String: String]
    private let folders: [Folder]
    let homeID: String?
    /// Where chats the user just moved belong until the tree has caught up (chat id → node id).
    var overrides: [String: String] = [:]

    init(_ tree: ProjectTree) {
        var ids: [String: String] = [:]
        var folders: [Folder] = []
        var home: String?
        for node in tree.projects {
            for id in node.sessionIDs { ids[id] = node.id }
            if node.isNoProject {
                home = node.id
                continue
            }
            var paths = Set<String>()
            if let path = node.path { paths.insert(ProjectPath.key(path)) }
            for repo in node.repos {
                paths.insert(ProjectPath.key(repo.path ?? repo.id))
                for lane in repo.groups {
                    if let path = lane.path { paths.insert(ProjectPath.key(path)) }
                }
            }
            for key in paths where !key.isEmpty {
                folders.append(Folder(key: key, nodeID: node.id, declared: node.isDeclared))
            }
        }
        idToNode = ids
        self.folders = folders
        homeID = home
    }

    /// The node holding `session`: never `nil` when the tree has a Home bucket.
    func nodeID(for session: SessionSummary) -> String? {
        if let id = overrides[session.id] ?? idToNode[session.id] { return id }
        return nodeID(forFolders: [session.gitRepoRoot, session.cwd]) ?? homeID
    }

    /// The node whose folder holds the first of `paths` that any folder holds.
    func nodeID(forFolders paths: [String?]) -> String? {
        for path in paths.compactMap({ $0 }).map(ProjectPath.key) where !path.isEmpty {
            var best: Folder?
            for folder in folders where path == folder.key || path.hasPrefix(folder.key + "/") {
                guard let current = best else {
                    best = folder
                    continue
                }
                if folder.declared != current.declared {
                    if folder.declared { best = folder }
                } else if folder.key.count > current.key.count {
                    best = folder
                }
            }
            if let best { return best.nodeID }
        }
        return nil
    }
}

nonisolated enum ProjectGrouping {
    /// Chats a collapsed project shows.
    static let previewLimit = 3

    /// The layout of `rows` (the loaded chats, newest first, pins applied) over `tree`. A project's rows are the loaded
    /// chats that belong to it plus the preview rows the tree carries (the newest few, which may be older than anything
    /// loaded); pinned chats stay in the pinned list and out of their project.
    ///
    /// With `narrowing` (a status filter) the same predicate first narrows the pinned rows and the loaded rows; the tree's
    /// previews and counts are left out (they cannot tell a waiting chat from an idle one), every match of a project is
    /// shown and its count is the number of rows, and projects without a match are dropped, in the tree's order.
    static func layout(
        tree: ProjectTree,
        index: ProjectIndex,
        rows: [SessionSummary],
        pinned: [SessionSummary],
        expanded: Set<String>,
        narrowing: StatusNarrowing? = nil
    ) -> ProjectLayout {
        let pinned = narrowing.map { narrowing in pinned.filter(narrowing.keep) } ?? pinned
        let pinnedKeys = Set(pinned.map(\.key))
        var byNode: [String: [SessionSummary]] = [:]
        var seen = Set<SessionKey>()
        for row in rows where !pinnedKeys.contains(row.key) && !row.pinned && !row.hidden && !row.archived {
            guard narrowing?.keep(row) ?? true, seen.insert(row.key).inserted, let node = index.nodeID(for: row) else { continue }
            byNode[node, default: []].append(row)
        }
        var pinnedPerNode: [String: Int] = [:]
        for row in pinned {
            if let node = index.nodeID(for: row) { pinnedPerNode[node, default: 0] += 1 }
        }
        var sections: [ProjectSection] = []
        for node in tree.projects {
            var members = byNode[node.id] ?? []
            if let narrowing {
                guard !members.isEmpty else { continue }
                members = sortedByActivity(members)
                sections.append(ProjectSection(
                    header: ProjectHeader(node), rows: members, total: members.count, isExpanded: false, noun: narrowing.noun
                ))
                continue
            }
            for preview in node.previewSessions where !preview.hidden && !preview.archived && !pinnedKeys.contains(preview.key) {
                if seen.insert(preview.key).inserted { members.append(preview) }
            }
            members = sortedByActivity(members)
            let total = max(node.sessionCount - (pinnedPerNode[node.id] ?? 0), members.count)
            if total == 0, !node.isDeclared { continue }
            let isExpanded = expanded.contains(node.id)
            let visible = isExpanded ? members : Array(members.prefix(previewLimit))
            sections.append(ProjectSection(header: ProjectHeader(node), rows: visible, total: total, isExpanded: isExpanded, noun: nil))
        }
        return ProjectLayout(pinned: pinned, sections: sections)
    }

    /// Newest activity first; the incoming order breaks ties so equal timestamps never reshuffle.
    static func sortedByActivity(_ rows: [SessionSummary]) -> [SessionSummary] {
        rows.enumerated().sorted { lhs, rhs in
            let l = DateGrouping.activityDate(lhs.element) ?? .distantPast
            let r = DateGrouping.activityDate(rhs.element) ?? .distantPast
            return l == r ? lhs.offset < rhs.offset : l > r
        }.map(\.element)
    }

    /// One lane of a project's chat list: a branch or linked worktree and its chats.
    struct LaneSection: Identifiable, Hashable, Sendable {
        var lane: ProjectTreeLane
        var rows: [SessionSummary]
        var id: String { lane.id }
    }

    /// `rows` of one node split by lane: the lane whose folder is the longest holder of the chat's working directory, the
    /// main lane for anything else. Lanes without chats are left out; the main lane comes first.
    static func lanes(of node: ProjectTreeNode, rows: [SessionSummary]) -> [LaneSection] {
        let lanes = node.lanes
        guard let fallback = lanes.first(where: \.isMain) ?? lanes.first else { return [] }
        var buckets: [String: [SessionSummary]] = [:]
        for row in rows {
            var best: (lane: ProjectTreeLane, length: Int)?
            if let cwd = row.cwd.map(ProjectPath.key) {
                for lane in lanes where !lane.isKanban {
                    guard let path = lane.path.map(ProjectPath.key), cwd == path || cwd.hasPrefix(path + "/") else { continue }
                    if best == nil || path.count > best!.length { best = (lane, path.count) }
                }
            }
            buckets[(best?.lane ?? fallback).id, default: []].append(row)
        }
        return lanes.compactMap { lane in
            guard let rows = buckets[lane.id], !rows.isEmpty else { return nil }
            return LaneSection(lane: lane, rows: sortedByActivity(rows))
        }
    }
}
