import Foundation
import HermesCore

/// Whether a file artifact is still what the chat left. The transcript knows what the agent did; only the host knows what is
/// there now, so this is judged from the host's folder listing (name, size, modification time) and never from the bytes.
public enum ArtifactFreshness: Hashable, Sendable {
    /// Not looked at yet, or the host would not say (outside the shared root, offline).
    case unknown
    /// On the host, not modified since the chat's last change to it.
    case current
    /// On the host, modified after the chat's last change to it (the agent in another chat, a person, a build).
    case changed
    /// Not on the host any more.
    case missing
    /// The chat deleted it.
    case deleted

    /// How long after a tool call's start (plus how long it ran) a modification time still counts as that call's: clock
    /// resolution, a formatter or linter that rewrites the file right after.
    public static let tolerance: TimeInterval = 15

    /// The state of `artifact`'s file given what its folder listing shows (`entry`: the listed file, `nil` when the folder was
    /// listed and the file is not in it).
    public static func evaluate(_ artifact: Artifact, entry: FileEntry?) -> Self {
        if artifact.isDeleted, entry == nil { return .deleted }
        guard let entry else { return .missing }
        if artifact.isDeleted { return .changed }
        guard let modified = entry.modified, let settled = artifact.events.compactMap(\.settledAt).max() else { return .current }
        return modified.timeIntervalSince(settled) > tolerance ? .changed : .current
    }
}
