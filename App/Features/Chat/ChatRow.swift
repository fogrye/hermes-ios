import HermesChat
import HermesCore

/// A one-line note left behind when an approval/clarify card was answered.
nonisolated struct AnsweredRequest: Identifiable, Hashable {
    var id: String
    /// Transcript item the note follows (`nil` = start of the transcript).
    var afterItemID: String?
    var symbol: String
    var text: String
}

/// One visual row of the transcript. Consecutive tool items are folded into one `.tools` row so the
/// list identity stays stable when a run grows past the grouping threshold.
nonisolated enum ChatRow: Identifiable, Hashable {
    case user(UserMessage)
    case reasoning(ReasoningBlock)
    case tools(id: String, [ToolActivity])
    case assistant(AssistantMessage)
    case notice(TranscriptNotice)
    case request(ServerRequest)
    case answered(AnsweredRequest)

    var id: String {
        switch self {
        case let .user(message): message.id
        case let .reasoning(block): block.id
        case let .tools(id, _): id
        case let .assistant(message): message.id
        case let .notice(notice): notice.id
        case let .request(request): "request-\(request.id)"
        case let .answered(note): "answered-\(note.id)"
        }
    }

    /// Folds a transcript into rows. `answered` notes are placed right after the item they followed. `aliases` maps a
    /// reasoning/assistant item's current id to the id its row was first shown with, so a re-keyed item keeps its view.
    static func build(
        items: [TranscriptItem], answered: [AnsweredRequest], requests: [ServerRequest], aliases: [String: String] = [:]
    ) -> [Self] {
        var rows: [Self] = []
        rows.reserveCapacity(items.count + answered.count + requests.count)
        var tools: [ToolActivity] = []
        var notes: [AnsweredRequest] = []

        func appendNotes(after itemID: String?) {
            for note in answered where note.afterItemID == itemID { notes.append(note) }
        }

        func flushTools() {
            if let first = tools.first {
                rows.append(.tools(id: "tools-\(first.id)", tools))
                tools = []
            }
            rows.append(contentsOf: notes.map(Self.answered))
            notes = []
        }

        appendNotes(after: nil)
        flushTools()
        for item in items {
            if case let .tool(tool) = item {
                tools.append(tool)
                appendNotes(after: tool.id)
                continue
            }
            flushTools()
            switch item {
            case var .user(message):
                message.id = aliases[message.id] ?? message.id
                rows.append(.user(message))
            case var .reasoning(block):
                block.id = aliases[block.id] ?? block.id
                rows.append(.reasoning(block))
            case var .assistant(message):
                message.id = aliases[message.id] ?? message.id
                rows.append(.assistant(message))
            case let .notice(notice): rows.append(.notice(notice))
            case .tool: break
            }
            appendNotes(after: item.id)
            flushTools()
        }
        flushTools()
        rows.append(contentsOf: requests.map(Self.request))
        return rows
    }
}

/// The ids of the transcript items whose identity the reducer may change (reasoning blocks and assistant bubbles).
nonisolated struct RowIdentity: Equatable {
    var reasoning: [String] = []
    var assistant: [String] = []

    init() {}

    init(items: [TranscriptItem]) {
        for item in items {
            switch item {
            case let .reasoning(block): reasoning.append(block.id)
            case let .assistant(message): assistant.append(message.id)
            default: break
            }
        }
    }

    /// `new id → first-seen id` for items that were re-keyed in place: same position, a live id that vanished.
    static func aliasUpdates(old: [String], new: [String], existing: [String: String]) -> [String: String] {
        guard old.count == new.count else { return [:] }
        let current = Set(new)
        var updates: [String: String] = [:]
        for (oldID, newID) in zip(old, new) where oldID != newID && !current.contains(oldID) {
            guard oldID.hasPrefix("live-") || existing[oldID] != nil else { continue }
            updates[newID] = existing[oldID] ?? oldID
        }
        return updates
    }
}

/// How the transcript is presented: the rows built from the items (with stable identities), which of them fade in,
/// and the rendered window. Everything the view reads per batch is computed once here, in `update`, not per render.
nonisolated struct RowPresentation {
    /// The "show reasoning" / "show tool activity" preferences.
    struct Display: Equatable {
        var showReasoning = true
        var showTools = true

        /// The row as shown under these preferences (`nil` = hidden); failed tools always show.
        func shown(_ row: ChatRow) -> ChatRow? {
            switch row {
            case .reasoning where !showReasoning:
                return nil
            case let .tools(id, tools) where !showTools:
                let failed = tools.filter { $0.status == .failed }
                return failed.isEmpty ? nil : .tools(id: id, failed)
            default:
                return row
            }
        }
    }

    /// Every row, before the window and the display preferences.
    private(set) var allRows: [ChatRow] = []
    /// Rows that appeared once `animatesNewRows` was set (they fade in; rows of a loaded history just appear).
    private(set) var freshIDs: Set<String> = []
    /// First row of the window (see `TranscriptWindow`), an id among `allRows`: fixed once the chat has loaded so
    /// streaming appends extend the window instead of sliding it, and moved earlier only by `showEarlier`.
    private(set) var windowAnchorID: String?
    /// Expanded reasoning blocks and tool rows.
    private(set) var expandedIDs: Set<String> = []
    /// New rows fade in. Off while the rows of the stored history (cached copy, then the server's) are registered, so
    /// that whatever the first load changes just appears; on once the transcript is complete.
    var animatesNewRows = false

    private var aliases: [String: String] = [:]
    private var identity = RowIdentity()
    private var knownIDs: Set<String> = []
    /// The window under `display`, computed once per update (the preferences rarely change while a chat is open).
    private var display = Display()
    private var windowRows: [ChatRow] = []
    private var windowHasEarlier = false

    /// The rows to render: the window's tail of `allRows` under the display preferences.
    func rows(_ display: Display) -> [ChatRow] {
        display == self.display ? windowRows : Self.window(of: allRows, anchorID: windowAnchorID, display: display).rows
    }

    /// Older rows than the window's first exist and at least one of them shows: scrolling up pages them in.
    func hasEarlier(_ display: Display) -> Bool {
        display == self.display ? windowHasEarlier : Self.window(of: allRows, anchorID: windowAnchorID, display: display).hasEarlier
    }

    /// Rebuilds the rows from `items`. `pinsWindow`: the history is in, so the window may be fixed (never to a partial load).
    mutating func update(
        items: [TranscriptItem], answered: [AnsweredRequest], requests: [ServerRequest], display: Display, pinsWindow: Bool
    ) {
        updateIdentity(items)
        let built = ChatRow.build(items: items, answered: answered, requests: requests, aliases: aliases)
        for row in built where knownIDs.insert(row.id).inserted && animatesNewRows {
            freshIDs.insert(row.id)
        }
        allRows = built
        if pinsWindow, windowAnchorID == nil, !built.isEmpty {
            windowAnchorID = built[TranscriptWindow.pageStart(before: built.count, in: built)].id
        }
        self.display = display
        (windowRows, windowHasEarlier) = Self.window(of: built, anchorID: windowAnchorID, display: display)
    }

    /// Moves the window back by one page of older rows.
    mutating func showEarlier(_ display: Display) {
        let current = TranscriptWindow.start(in: allRows, anchorID: windowAnchorID)
        let next = TranscriptWindow.revealedStart(in: allRows, from: current)
        guard next < current else { return }
        windowAnchorID = allRows[next].id
        self.display = display
        (windowRows, windowHasEarlier) = Self.window(of: allRows, anchorID: windowAnchorID, display: display)
    }

    /// The window is cut among all rows and the preferences then hide rows inside it: cutting among the visible rows
    /// would lose the anchor whenever it is a hidden one, and the cut would then slide with every appended row.
    private static func window(of all: [ChatRow], anchorID: String?, display: Display) -> (rows: [ChatRow], hasEarlier: Bool) {
        let start = TranscriptWindow.start(in: all, anchorID: anchorID)
        let rows = all[start...].compactMap(display.shown)
        return (rows, start > 0 && all[..<start].contains { display.shown($0) != nil })
    }

    // MARK: Disclosure

    /// The expanded ids among the ones a row owns (its own id and, for tool groups, its tools'), so a row only
    /// re-renders when its own disclosure state changes.
    func expansion(of row: ChatRow) -> Set<String> {
        switch row {
        case let .tools(id, tools):
            expandedIDs.intersection([id] + tools.map(\.id))
        case let .reasoning(block):
            expandedIDs.contains(block.id) ? [block.id] : []
        default:
            []
        }
    }

    mutating func toggleExpanded(_ id: String) {
        if !expandedIDs.insert(id).inserted { expandedIDs.remove(id) }
    }

    // MARK: Identity

    /// `newID` (a persisted id the transcript is about to show) keeps the row of `oldID`: no new view, no fade-in.
    mutating func alias(_ newID: String, to oldID: String) {
        aliases[newID] = aliases[oldID] ?? oldID
    }

    /// The reducer re-keys a finished turn's live reasoning/assistant items to their persisted ids; the row keeps the
    /// id it was first shown with so SwiftUI keeps the view (no teardown, no lost expansion state).
    private mutating func updateIdentity(_ items: [TranscriptItem]) {
        let current = RowIdentity(items: items)
        aliases.merge(RowIdentity.aliasUpdates(old: identity.reasoning, new: current.reasoning, existing: aliases)) { $1 }
        aliases.merge(RowIdentity.aliasUpdates(old: identity.assistant, new: current.assistant, existing: aliases)) { $1 }
        identity = current
    }
}

extension Array where Element == ChatRow {
    /// The newest user message: the one a send lands at the top of the viewport.
    nonisolated var newestUserRowID: String? {
        last { if case .user = $0 { true } else { false } }?.id
    }
}
