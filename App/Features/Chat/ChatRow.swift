import HermesChat
import HermesCore

/// One-line trace of an answered approval/clarify card. When the request gated a tool call that is in the transcript
/// (`toolID`), the note rides on that tool's row (`ToolActivity.answer`) instead of becoming a row of its own.
nonisolated struct AnsweredRequest: Identifiable, Hashable {
    var id: String
    /// Transcript item the note follows (`nil` = start of the transcript); only used when it has no tool row.
    var afterItemID: String?
    var symbol: String
    var text: String
    /// The tool call the request gated, when known.
    var toolID: String?
}

/// One visual row of the transcript. A run of consecutive tool items is folded into one `.tools` row (more than two
/// fold behind a summary) so the list identity stays stable when a run grows. A tool call waiting for an approval is
/// left out of the fold: it gets a row of its own with the card right under it, so neither can hide in a collapsed group.
nonisolated enum ChatRow: Identifiable, Hashable {
    case user(UserMessage)
    case reasoning(ReasoningBlock)
    case tools(id: String, [ToolActivity])
    case assistant(AssistantMessage)
    case notice(TranscriptNotice)
    case request(ServerRequest)
    case answered(AnsweredRequest)
    /// A side question or background task (`SideTaskBoard`), under the item it was asked at.
    case side(SideTask)
    /// One delegation's agents (`delegate_task`): the group card, or its one-line fold once every agent completed.
    case agents(SubagentGroup)
    /// The action row under a finished turn (Branch, Copy, Regenerate, …).
    case turn(TurnActions)
    /// "Response stopped" under the reply (the id of its row) whose turn was stopped. It is a line of that reply, not an item of
    /// the transcript: it is drawn from `AssistantMessage.isStopped`, so it stays under its own reply however many messages
    /// come after, comes back from the stored history on every reload, and cannot appear twice.
    case stopped(String)

    var id: String {
        switch self {
        case let .user(message): message.id
        case let .reasoning(block): block.id
        case let .tools(id, _): id
        case let .assistant(message): message.id
        case let .notice(notice): notice.id
        case let .request(request): "request-\(request.id)"
        case let .answered(note): "answered-\(note.id)"
        case let .side(task): "side-\(task.id)"
        case let .agents(group): "agents-\(group.id)"
        case let .turn(turn): turn.id
        case let .stopped(replyID): "stopped-\(replyID)"
        }
    }

    /// Folds a transcript into rows. `aliases` maps a reasoning/assistant item's current id to the id its row was first
    /// shown with, so a re-keyed item keeps its view. `gated` is `ApprovalPairing.gatedTools` (computed when `nil`):
    /// each pending request sits under the call it gates, the rest close the list. Answered requests that gated a call
    /// ride on that call's row; the others become one-line notes right after the item they followed.
    static func build(
        items: [TranscriptItem],
        answered: [AnsweredRequest],
        sideTasks: [SideTask] = [],
        agentGroups: [SubagentGroup] = [],
        requests: [ServerRequest],
        gated: [String: String]? = nil,
        aliases: [String: String] = [:],
        isRunning: Bool = true,
        revealedTurns: Set<String> = [],
        cwd: String? = nil,
        turnCache: TurnActionsCache = TurnActionsCache()
    ) -> [Self] {
        let layout = ApprovalLayout(items: items, answered: answered, requests: requests, gated: gated)
        let turns = turnCache.collect(items: items, isRunning: isRunning, aliases: aliases, revealed: revealedTurns, cwd: cwd)
        var rows: [Self] = []
        rows.reserveCapacity(items.count + answered.count + sideTasks.count + requests.count)
        var tools: [ToolActivity] = []
        var pendingNotes: [AnsweredRequest] = []
        var pendingSide: [SideTask] = []
        var pendingAgents: [SubagentGroup] = []
        // A card sits under the item it was asked at (a re-keyed item answers to its first-seen id too); one whose item
        // is gone (undo, a rewind) closes the list instead of vanishing.
        let knownItemIDs = Set(items.flatMap { [$0.id, aliases[$0.id] ?? $0.id] })
        func appendNotes(after itemID: String?) {
            for note in layout.notes where note.afterItemID == itemID { pendingNotes.append(note) }
        }

        func appendAnchored(after item: TranscriptItem?) {
            appendNotes(after: item?.id)
            Self.pick(sideTasks, \.afterItemID, item, aliases, &pendingSide)
            Self.pick(agentGroups, \.afterItemID, item, aliases, &pendingAgents)
        }

        func flushTools() {
            rows.append(contentsOf: Self.fold(tools, layout))
            tools = []
            rows.append(contentsOf: pendingNotes.map(Self.answered))
            pendingNotes = []
            rows.append(contentsOf: pendingSide.map(Self.side))
            pendingSide = []
            rows.append(contentsOf: pendingAgents.map(Self.agents))
            pendingAgents = []
        }

        appendAnchored(after: nil)
        flushTools()
        for item in items {
            if case var .tool(tool) = item {
                // The delegation card says what the call did: its own row is left out unless the call failed.
                if tool.name != "delegate_task" || tool.status == .failed || agentGroups.isEmpty {
                    tool.answer = layout.answers[tool.id]
                    tools.append(tool)
                }
                appendAnchored(after: item)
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
                if message.isStopped { rows.append(.stopped(message.id)) }
                if let turn = turns[item.id], turn.isLast || revealedTurns.contains(turn.id) {
                    rows.append(.turn(turn))
                } else if isRunning, message.isStreaming, !message.text.allSatisfy(\.isWhitespace) {
                    // Same id as the row the finished turn gets (see `TurnActionsCache`), so finishing swaps it in place.
                    var turn = TurnActions(id: "turn-\(aliases[item.id] ?? item.id)", itemID: item.id, rowID: nil, isLast: true)
                    turn.isPending = true
                    rows.append(.turn(turn))
                }
            case let .notice(notice): rows.append(.notice(notice))
            case .tool: break
            }
            appendAnchored(after: item)
            flushTools()
        }
        flushTools()
        let orphans = sideTasks.filter { task in task.afterItemID.map { !knownItemIDs.contains($0) } ?? false }
        rows.append(contentsOf: orphans.map(Self.side))
        rows.append(contentsOf: agentGroups.filter { $0.afterItemID.map { !knownItemIDs.contains($0) } ?? false }.map(Self.agents))
        rows.append(contentsOf: layout.unpaired.map(Self.request))
        return rows
    }

    /// The entries anchored under `item` (`nil` = the start of the transcript); a re-keyed item answers to its first-seen id too.
    private static func pick<T>(
        _ all: [T], _ anchor: (T) -> String?, _ item: TranscriptItem?, _ aliases: [String: String], _ pending: inout [T]
    ) {
        for entry in all {
            guard let id = anchor(entry) else {
                if item == nil { pending.append(entry) }
                continue
            }
            if let item, id == item.id || id == aliases[item.id] { pending.append(entry) }
        }
    }

    /// A run of tool calls as rows, in order. A call waiting for its approval stands alone with its card, and the calls
    /// around it fold on their own side (one fragment per side, only while a card is open).
    private static func fold(_ tools: [ToolActivity], _ layout: ApprovalLayout) -> [Self] {
        var rows: [Self] = []
        var segment: [ToolActivity] = []
        func flushSegment() {
            if let first = segment.first { rows.append(.tools(id: "tools-\(first.id)", segment)) }
            segment = []
        }
        for tool in tools {
            guard layout.awaiting.contains(tool.id) else {
                segment.append(tool)
                continue
            }
            flushSegment()
            rows.append(.tools(id: "tools-\(tool.id)", [tool]))
            rows.append(contentsOf: layout.requestsByTool[tool.id, default: []].map(Self.request))
        }
        flushSegment()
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
    /// The "Show Reasoning" / "Show Tool Calls" preferences. One filter for every row, whether it came from the stored
    /// history or from the live stream, and applied when the rows are read, so a change of preference shows at once.
    struct Display: Equatable {
        var showReasoning = true
        var showTools = true

        /// The row as shown under these preferences (`nil` = hidden); a failed tool always shows (Desktop's rule too), and the
        /// rows that are not tool calls (approval and question cards, notes, replies, your messages) are never filtered.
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
    /// `request id → tool id` of the pending requests (see `ApprovalPairing`), kept between updates so a card stays with
    /// its call.
    private var gated: [String: String] = [:]
    /// The window under `display`, computed once per update (the preferences rarely change while a chat is open).
    private var display = Display()
    private var windowRows: [ChatRow] = []
    private var windowHasEarlier = false
    /// What the transcript shows: `windowRows`, with every reply cut into one entry per Markdown block.
    private var windowEntries: [TranscriptEntry] = []
    private let replies = ReplyBlocks()
    /// The turn rows of finished turns, reused until a turn changes (see `TurnActionsCache`).
    private let turnCache = TurnActionsCache()

    /// The entry (`TranscriptEntry.blockID`) of the first block of the newest turn's reply, under the id its row was first shown
    /// with (a re-keyed bubble keeps its row): what a send, or a turn another client started, lands at the top of the screen.
    /// `nil` until the reply has text.
    private(set) var replyStartEntryID: String?

    /// The rows to render: the window's tail of `allRows` under the display preferences.
    func rows(_ display: Display) -> [ChatRow] {
        display == self.display ? windowRows : Self.window(of: allRows, anchorID: windowAnchorID, display: display).rows
    }

    /// What the transcript shows (see `TranscriptEntry`): `rows(display)` with its replies cut into blocks.
    func entries(_ display: Display) -> [TranscriptEntry] {
        if display == self.display { return windowEntries }
        return TranscriptEntry.entries(of: Self.window(of: allRows, anchorID: windowAnchorID, display: display).rows, replies: replies)
    }

    /// Older rows than the window's first exist and at least one of them shows: scrolling up pages them in.
    func hasEarlier(_ display: Display) -> Bool {
        display == self.display ? windowHasEarlier : Self.window(of: allRows, anchorID: windowAnchorID, display: display).hasEarlier
    }

    /// The tool call a pending request gates, as the transcript last showed it.
    func gatedToolID(of requestID: String) -> String? {
        gated[requestID]
    }

    /// Rebuilds the rows from `items`. `pinsWindow`: the history is in, so the window may be fixed (never to a partial load).
    mutating func update(
        items: [TranscriptItem],
        answered: [AnsweredRequest],
        sideTasks: [SideTask] = [],
        agentGroups: [SubagentGroup] = [],
        requests: [ServerRequest],
        display: Display,
        pinsWindow: Bool,
        isRunning: Bool = true,
        cwd: String? = nil,
        replyStartItemID: String? = nil
    ) {
        updateIdentity(items)
        replyStartEntryID = replyStartItemID.map { TranscriptEntry.blockID(of: aliases[$0] ?? $0, at: 0) }
        gated = ApprovalPairing.gatedTools(
            items: items, requests: requests, claimed: Set(answered.compactMap(\.toolID)), pinned: gated
        )
        let built = ChatRow.build(
            items: items, answered: answered, sideTasks: sideTasks, agentGroups: agentGroups, requests: requests, gated: gated,
            aliases: aliases, isRunning: isRunning, revealedTurns: expandedIDs, cwd: cwd, turnCache: turnCache
        )
        for row in built where knownIDs.insert(row.id).inserted && animatesNewRows {
            freshIDs.insert(row.id)
        }
        allRows = built
        if pinsWindow, windowAnchorID == nil, !built.isEmpty {
            windowAnchorID = built[TranscriptWindow.pageStart(before: built.count, in: built)].id
        }
        self.display = display
        (windowRows, windowHasEarlier) = Self.window(of: built, anchorID: windowAnchorID, display: display)
        refreshEntries()
    }

    /// Moves the window back by one page of older rows.
    mutating func showEarlier(_ display: Display) {
        let current = TranscriptWindow.start(in: allRows, anchorID: windowAnchorID)
        let next = TranscriptWindow.revealedStart(in: allRows, from: current)
        guard next < current else { return }
        windowAnchorID = allRows[next].id
        self.display = display
        (windowRows, windowHasEarlier) = Self.window(of: allRows, anchorID: windowAnchorID, display: display)
        refreshEntries()
    }

    /// Moves the window back, in one step, to the page that holds `itemID`: the pages in between are stepped over by index,
    /// so the rows and entries are built once however far back it is. Nothing happens when the window already reaches it
    /// or no row holds it.
    mutating func reveal(itemID: String, _ display: Display) {
        guard let target = allRows.firstIndex(where: { Self.holds($0, itemID: itemID) }) else { return }
        reveal(toRow: target, display)
    }

    /// `reveal(itemID:)` for an entry of the transcript (`TranscriptEntry.id`: a row's id, or a reply's `row-12#2`): the window
    /// goes back to the page that holds the row it belongs to. Used to bring a saved reading position into the rendered window.
    mutating func reveal(entryID: String, _ display: Display) {
        let owner = Self.rowID(ofEntry: entryID)
        guard let target = allRows.firstIndex(where: { $0.id == owner }) else { return }
        reveal(toRow: target, display)
    }

    /// The first of `entryIDs` (a reading position, nearest first) whose row exists and shows under `display`: the place the
    /// transcript can open on.
    func firstRevealableEntry(of entryIDs: [String], _ display: Display) -> String? {
        entryIDs.first { id in
            let owner = Self.rowID(ofEntry: id)
            return allRows.contains { $0.id == owner && display.shown($0) != nil }
        }
    }

    /// The id of the row an entry belongs to (the block suffix of a reply's entry dropped).
    static func rowID(ofEntry id: String) -> String {
        id.lastIndex(of: "#").map { String(id[..<$0]) } ?? id
    }

    private mutating func reveal(toRow target: Int, _ display: Display) {
        var start = TranscriptWindow.start(in: allRows, anchorID: windowAnchorID)
        guard target < start else { return }
        while start > target, start > 0 { start = TranscriptWindow.revealedStart(in: allRows, from: start) }
        windowAnchorID = allRows[start].id
        self.display = display
        (windowRows, windowHasEarlier) = Self.window(of: allRows, anchorID: windowAnchorID, display: display)
        refreshEntries()
    }

    /// Whether `row` is, or contains, the transcript item `itemID`.
    static func holds(_ row: ChatRow, itemID: String) -> Bool {
        switch row {
        case let .tools(_, tools): tools.contains { $0.id == itemID }
        case let .user(message): message.id == itemID
        case let .assistant(message): message.id == itemID
        case let .reasoning(block): block.id == itemID
        default: false
        }
    }

    private mutating func refreshEntries() {
        windowEntries = TranscriptEntry.entries(of: windowRows, replies: replies)
        replies.retain(only: Set(windowRows.compactMap { if case let .assistant(message) = $0 { message.id } else { nil } }))
    }

    /// The window is cut among all rows and the preferences then hide rows inside it: cutting among the visible rows
    /// would lose the anchor whenever it is a hidden one, and the cut would then slide with every appended row.
    private static func window(of all: [ChatRow], anchorID: String?, display: Display) -> (rows: [ChatRow], hasEarlier: Bool) {
        let start = TranscriptWindow.start(in: all, anchorID: anchorID)
        let rows = all[start...].compactMap(display.shown)
        return (rows, start > 0 && all[..<start].contains { display.shown($0) != nil })
    }

    // MARK: Disclosure

    /// The disclosure id of an approval card's other answers ("More options").
    static func approvalMoreKey(_ requestID: String) -> String { "approval-more-\(requestID)" }

    /// The disclosure id of a delegation card's fold. The phase is part of it: a choice made while the agents run is not carried
    /// over to the card they settle into (a card that was shut by hand does not spring open when the last agent completes).
    /// Toggling it flips the phase's default: open while live or after a failure, folded when everything completed.
    static func agentsFoldKey(_ group: SubagentGroup) -> String { "agents-fold-\(group.id)-\(group.phase.rawValue)" }

    /// The disclosure id of one target's "Details" in a connection card.
    static func connectionDetailsKey(_ operationID: String, target: String) -> String { "connection-details-\(operationID)-\(target)" }

    /// The expanded ids among the ones a row owns (its own id and, for tool groups, its tools'), so a row only
    /// re-renders when its own disclosure state changes.
    func expansion(of row: ChatRow) -> Set<String> {
        switch row {
        case let .tools(id, tools):
            expandedIDs.intersection([id] + tools.map(\.id))
        case let .reasoning(block):
            expandedIDs.contains(block.id) ? [block.id] : []
        case let .request(.approval(request)):
            expandedIDs.contains(Self.approvalMoreKey(request.id)) ? [Self.approvalMoreKey(request.id)] : []
        case let .agents(group):
            expandedIDs.contains(Self.agentsFoldKey(group)) ? [Self.agentsFoldKey(group)] : []
        case let .request(.connection(request)):
            expandedIDs.intersection(request.targets.map { Self.connectionDetailsKey(request.opID, target: $0.name) })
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
