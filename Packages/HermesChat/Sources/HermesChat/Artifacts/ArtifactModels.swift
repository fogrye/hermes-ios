import Foundation
import HermesCore

// What a chat produced, derived from its transcript (see `ArtifactDerivation`): the files the agent created or edited, what
// the user attached, files and pictures the agent delivered, and the substantial code, HTML and SVG it wrote in a reply.

/// The section an artifact belongs to.
public enum ArtifactKind: String, Hashable, Sendable, CaseIterable {
    /// A file in the agent's workspace that a tool wrote, patched or named in a command's output.
    case file
    /// An HTML page or SVG graphic the agent wrote in a reply (it has a live preview).
    case page
    /// A file or picture the agent delivered with a `MEDIA:` tag, a Markdown image or a generating tool.
    case media
    /// A substantial fenced code block of a reply.
    case code
    /// A picture or file the user sent.
    case attachment
}

/// What happened to an artifact at one point of the chat.
public enum ArtifactAction: Hashable, Sendable {
    /// `write_file` or a patch made a new file.
    case created
    /// A patch, or an overwrite that changed the file's text.
    case edited
    /// `write_file` without a diff to say whether the file was new (it wrote the same text again, or the diff was not stored).
    case wrote
    /// A patch deleted or moved the file away.
    case deleted
    /// A command's output named the file as written (`wrote: out/chart.png`) or redirected into it (`> out/report.csv`).
    case produced
    /// The agent delivered it (`MEDIA:` tag, Markdown image, a tool's `image` / `file_path`).
    case delivered
    /// The user attached it.
    case attached
    /// A code block, HTML page or SVG in a reply.
    case shown
    /// A file the chat only names (a path in a reply or a tool call, a file from the browser): not made by the chat, so it is
    /// never listed, but it opens in the same viewer.
    case referenced
}

/// What an edit changed, as lines of a unified diff.
public struct ArtifactDiff: Hashable, Sendable {
    /// The diff with `---` / `+++` headers and `@@` hunks (no colour codes).
    public var text: String
    public var added: Int
    public var removed: Int
    /// A new file: the diff only adds (`@@ -0,0 +1,N @@`).
    public var isCreation: Bool

    public init(text: String, added: Int, removed: Int, isCreation: Bool) {
        self.text = text
        self.added = added
        self.removed = removed
        self.isCreation = isCreation
    }
}

/// One appearance of an artifact in the chat.
public struct ArtifactEvent: Hashable, Sendable, Identifiable {
    public var id: String
    public var action: ArtifactAction
    /// The number of user messages up to and including the one this happened under (0: before the first), so a turn is
    /// "the user's message n and everything the agent did for it".
    public var turn: Int
    /// The transcript item to jump to (the tool call, the reply, the user's message).
    public var itemID: String
    public var date: Date?
    /// How long the tool ran: the file changed some time after `date`.
    public var duration: TimeInterval?
    /// What an edit changed; `nil` without a stored diff.
    public var diff: ArtifactDiff?
    /// The text of a code block or page at this point (one version of it).
    public var content: String?
    /// Position in the transcript (orders events of different artifacts).
    public var sequence: Int

    public init(
        id: String,
        action: ArtifactAction,
        turn: Int,
        itemID: String,
        date: Date? = nil,
        duration: TimeInterval? = nil,
        diff: ArtifactDiff? = nil,
        content: String? = nil,
        sequence: Int = 0
    ) {
        self.id = id
        self.action = action
        self.turn = turn
        self.itemID = itemID
        self.date = date
        self.duration = duration
        self.diff = diff
        self.content = content
        self.sequence = sequence
    }

    /// When the change had landed: the tool's start plus how long it ran.
    public var settledAt: Date? { date.map { $0.addingTimeInterval(duration ?? 0) } }
}

/// Where an artifact lives.
public enum ArtifactLocation: Hashable, Sendable {
    /// An absolute path on the Hermes host.
    case path(String)
    /// An address on the web (a generated picture's URL).
    case url(String)
    /// Only in the transcript (a code block).
    case inline
}

/// One thing the chat made or was given, with every point at which it appeared. Files are one artifact per path (created
/// in one turn, edited in three more: one artifact with four events); code and pages are one artifact per named block, a new
/// version for each text it took.
public struct Artifact: Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: ArtifactKind
    /// The file name, the page's `<title>`, a block's declared name or filename comment, else its language.
    public var title: String
    public var location: ArtifactLocation
    /// The fence language of a code block or page (`swift`, `html`, `svg`).
    public var language: String?
    /// Oldest first.
    public var events: [ArtifactEvent]

    public init(
        id: String, kind: ArtifactKind, title: String, location: ArtifactLocation, language: String? = nil, events: [ArtifactEvent]
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.location = location
        self.language = language
        self.events = events
    }

    public var path: String? {
        if case let .path(path) = location { path } else { nil }
    }

    public var url: String? {
        if case let .url(url) = location { url } else { nil }
    }

    public var latest: ArtifactEvent { events[events.count - 1] }
    public var first: ArtifactEvent { events[0] }

    /// The turns it appeared in, oldest first.
    public var turns: [Int] {
        var seen: [Int] = []
        for event in events where !seen.contains(event.turn) { seen.append(event.turn) }
        return seen
    }

    /// The events of one turn.
    public func events(inTurn turn: Int) -> [ArtifactEvent] { events.filter { $0.turn == turn } }

    /// What the file's edits added and removed in total (a creation's lines are not edits).
    public var editStats: (added: Int, removed: Int) {
        var added = 0
        var removed = 0
        for event in events {
            guard let diff = event.diff, !diff.isCreation else { continue }
            added += diff.added
            removed += diff.removed
        }
        return (added, removed)
    }

    /// How many times a file was changed after it was made.
    public var editCount: Int { events.filter { $0.action == .edited }.count }

    /// The file or page was made in this chat (not just shown, delivered or attached).
    public var wasMade: Bool { events.contains { [.created, .edited, .wrote, .produced, .shown].contains($0.action) } }

    /// The deleting event is the newest.
    public var isDeleted: Bool { latest.action == .deleted }

    /// The versions of a code block or page, oldest first.
    public var versions: [ArtifactEvent] { events.filter { $0.content != nil } }
}

/// A turn that produced artifacts: the user's message that started it.
public struct ArtifactTurn: Hashable, Sendable, Identifiable {
    public var index: Int
    /// The user message's transcript item (`nil` for what came before the first message).
    public var itemID: String?
    /// The first line of what the user wrote, or what they attached.
    public var title: String
    public var date: Date?

    public var id: Int { index }

    public init(index: Int, itemID: String?, title: String, date: Date?) {
        self.index = index
        self.itemID = itemID
        self.title = title
        self.date = date
    }
}

/// Every artifact of a chat.
public struct ArtifactSet: Hashable, Sendable {
    /// Newest first (by the artifact's latest event).
    public var artifacts: [Artifact]
    /// Every turn of the chat that has a user message, by index.
    public var turns: [Int: ArtifactTurn]

    public init(artifacts: [Artifact] = [], turns: [Int: ArtifactTurn] = [:]) {
        self.artifacts = artifacts
        self.turns = turns
    }

    public var isEmpty: Bool { artifacts.isEmpty }
    public var count: Int { artifacts.count }

    /// The artifacts of one section, newest first.
    public func artifacts(of kind: ArtifactKind) -> [Artifact] { artifacts.filter { $0.kind == kind } }

    /// The artifacts that appeared in a turn, newest first.
    public func artifacts(inTurn turn: Int) -> [Artifact] { artifacts.filter { $0.events.contains { $0.turn == turn } } }

    /// The turns that have artifacts, newest first.
    public var turnsWithArtifacts: [ArtifactTurn] {
        var indices = Set<Int>()
        for artifact in artifacts { for event in artifact.events { indices.insert(event.turn) } }
        return indices.sorted(by: >).map { turns[$0] ?? ArtifactTurn(index: $0, itemID: nil, title: "", date: nil) }
    }

    public func artifact(id: String) -> Artifact? { artifacts.first { $0.id == id } }
}
