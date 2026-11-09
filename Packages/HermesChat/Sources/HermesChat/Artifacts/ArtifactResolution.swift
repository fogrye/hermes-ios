import Foundation
import HermesCore

// Every place in a chat that opens a file (an attachment chip, a path in a reply, a tool row's "Open", a `MEDIA:` delivery)
// opens the same viewer: the artifact page of that file. This is the rule that finds the artifact for such a link, the point
// of its history the link belongs to, and the page of a file the chat only names.

/// What a link in the chat points at.
public struct ArtifactReference: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// A path a reply or a tool call names.
        case file
        /// An attachment of a user message (its host path).
        case attachment
        /// A `MEDIA:` delivery or Markdown image: a path or an address on the web.
        case media
    }

    public var kind: Kind
    /// The path (relative ones resolve against the chat's folder) or the web address.
    public var raw: String
    /// A name to show when the file is not an artifact (an attachment's own name).
    public var name: String?

    public init(kind: Kind, raw: String, name: String? = nil) {
        self.kind = kind
        self.raw = raw
        self.name = name
    }
}

/// Where in the chat a link was tapped: the transcript item that holds it and the turn that item is in.
public struct ArtifactSource: Hashable, Sendable {
    public var itemID: String
    public var turn: Int?

    public init(itemID: String, turn: Int?) {
        self.itemID = itemID
        self.turn = turn
    }
}

/// The artifact a link opens.
public struct ArtifactLink: Hashable, Sendable {
    public var artifact: Artifact
    /// The point of the artifact's history the link belongs to: the event of the tapped item itself, else the newest one at
    /// or before its turn, else (a link older than the artifact) the newest.
    public var event: ArtifactEvent
    /// The text version that was current at `event` (a code block's or page's text, the text `write_file` wrote).
    public var version: ArtifactEvent?
    /// The chat made, was given or delivered this: it is in the Artifacts list. `false`: a plain file the chat only names,
    /// shown on a page built for it (no changes, no history).
    public var isListed: Bool
    /// The tapped item is an edit: the page opens on its changes.
    public var showsChanges: Bool
}

public extension ArtifactDerivation {
    /// The turn `itemID` is in: the number of user messages up to and including it (as the derivation numbers them); `nil` when
    /// the transcript has no such item.
    static func turn(ofItem itemID: String, in items: [TranscriptItem]) -> Int? {
        var turn = 0
        for item in items {
            if case .user = item { turn += 1 }
            if item.id == itemID { return turn }
        }
        return nil
    }
}

public extension ArtifactLink {
    /// The page of a file that exists on this device only: an attachment just sent, before the host has a path for it.
    static func onDevice(path: String, name: String, source: ArtifactSource?) -> Self {
        let event = ArtifactEvent(
            id: "referenced#\(path)", action: .referenced, turn: source?.turn ?? 0, itemID: source?.itemID ?? ""
        )
        return Self(
            artifact: Artifact(id: "device:\(path)", kind: .attachment, title: name, location: .path(path), events: [event]),
            event: event, version: nil, isListed: false, showsChanges: false
        )
    }
}

public extension Artifact {
    /// The event a link made in `source` belongs to.
    func event(for source: ArtifactSource?) -> ArtifactEvent {
        guard let source else { return latest }
        if let own = events.last(where: { $0.itemID == source.itemID }) { return own }
        guard let turn = source.turn else { return latest }
        // Events are oldest first: the last one made no later than the link's turn is what the link saw.
        return events.last { $0.turn <= turn } ?? latest
    }

    /// The text version in force at `event`.
    func version(at event: ArtifactEvent) -> ArtifactEvent? {
        let all = versions
        return all.last { $0.sequence <= event.sequence } ?? all.first
    }
}

public extension ArtifactSet {
    /// The artifact `reference` opens. `cwd` is the chat's folder, `source` where the link was tapped. A file the chat made
    /// or was given is matched by its path (or web address) and opens at the version of the turn the link is in; any other
    /// file gets a page built on the fly. `nil` when the reference is not a file this app can open (a relative path with no
    /// folder to resolve it against, `~`, a path that exists only on this device).
    func link(for reference: ArtifactReference, cwd: String?, source: ArtifactSource?) -> ArtifactLink? {
        let raw = reference.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isWeb = raw.hasPrefix("http://") || raw.hasPrefix("https://")
        let id: String
        let location: ArtifactLocation
        if isWeb {
            id = "url:\(raw)"
            location = .url(raw)
        } else if let path = ArtifactDerivation.resolvedPath(raw, cwd: cwd).map(ArtifactDerivation.normalized(path:)) {
            id = "path:\(path)"
            location = .path(path)
        } else if reference.kind != .file, !raw.isEmpty, !raw.hasPrefix("~"), !raw.hasPrefix("local:") {
            // An attachment or delivery whose path cannot be placed against a folder (a chat the host has not told the folder
            // of yet): the host resolves it the way it did when the file was attached.
            id = "path:\(raw)"
            location = .path(raw)
        } else {
            return nil
        }
        if let artifact = artifact(id: id) {
            let event = artifact.event(for: source)
            let edits = event.diff.map { !$0.isCreation } ?? false
            return ArtifactLink(
                artifact: artifact, event: event, version: artifact.version(at: event), isListed: true,
                showsChanges: edits && source?.itemID == event.itemID && !event.itemID.isEmpty
            )
        }
        let title: String
        switch location {
        case let .path(path): title = reference.name.flatMap { $0.isEmpty ? nil : $0 } ?? FilePaths.name(of: path)
        default: title = URL(string: raw).map(\.lastPathComponent).flatMap { $0.isEmpty ? nil : $0 } ?? raw
        }
        let event = ArtifactEvent(
            id: "referenced#\(id)", action: .referenced, turn: source?.turn ?? 0, itemID: source?.itemID ?? ""
        )
        let kind: ArtifactKind = switch reference.kind {
        case .file: .file
        case .attachment: .attachment
        case .media: .media
        }
        return ArtifactLink(
            artifact: Artifact(id: id, kind: kind, title: title, location: location, events: [event]),
            event: event, version: nil, isListed: false, showsChanges: false
        )
    }
}
