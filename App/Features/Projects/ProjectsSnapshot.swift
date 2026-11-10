import Foundation
import HermesCore

/// What the project tree and the agents' project lists looked like when the last launch saw them: a later launch groups the
/// Chats list, offers "Run In" and draws the chat header chip from this in the very first frame, and replaces it silently
/// when the server answers. Kept in the server's cache as `ListSnapshotPersistence<ProjectsSnapshot>`; the caller saves
/// `bounded()`.
nonisolated struct ProjectsSnapshot: Codable, Equatable, Sendable {
    var tree: ProjectTree?
    /// Each agent's stored projects by profile name (`""` is the default agent).
    var lists: [String: ProjectList] = [:]
    /// `false` once the host has shown it has no project tree (an older Hermes), so the next launch draws the Chats list
    /// without the view-options menu from its first frame; `nil` in a snapshot written before this was kept.
    var isSupported: Bool?

    /// Bounds that keep the file small: the tree's nodes carry only their newest chats' rows, and the chats' ids stop at
    /// this many per node (the grouping places the rest by folder).
    static let maxNodes = 60
    static let maxIDsPerNode = 400

    func bounded() -> Self {
        var copy = self
        if var tree = copy.tree {
            tree.projects = Array(tree.projects.prefix(Self.maxNodes)).map { node in
                var node = node
                node.sessionIDs = Array(node.sessionIDs.prefix(Self.maxIDsPerNode))
                return node
            }
            copy.tree = tree
        }
        return copy
    }
}
