import CryptoKit
import Foundation
import HermesCore

/// What the project tree and the agents' project lists looked like when the last launch saw them: a later launch groups the
/// Chats list, offers "Run In" and draws the chat header chip from this in the very first frame, and replaces it silently
/// when the server answers.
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

/// The snapshot of one server in a JSON file under Caches (replaceable: losing it only means the list is grouped once the
/// server has answered). Reading and writing never run on the main actor, except the one read when the session is made.
nonisolated struct ProjectsPersistence: Sendable {
    let url: URL?

    init(server: String, directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let digest = SHA256.hash(data: Data(server.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        url = base?.appendingPathComponent("Projects", isDirectory: true).appendingPathComponent("\(digest).json")
    }

    func load() -> ProjectsSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ProjectsSnapshot.self, from: data)
    }

    func save(_ snapshot: ProjectsSnapshot) {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot.bounded()) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func erase() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
