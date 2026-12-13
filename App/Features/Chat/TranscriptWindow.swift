import HermesChat

/// Which tail of a very long transcript is rendered. The window is generous: a typical chat is rendered whole and never
/// pages. Only a transcript heavier than one page keeps its older rows back; they are prepended automatically, ahead of
/// the reader, as they scroll up (`ChatView.loadEarlierIfNeeded`). Pure functions over the built rows, so the rules are
/// unit-testable.
///
/// The window is a *page of weight*, not a row count: a long markdown answer weighs more than a one-line prompt.
nonisolated enum TranscriptWindow {
    /// Weight of one page (the first window and every step back). 600 is several hundred ordinary rows, dozens of screens.
    static let pageWeight = 600
    /// A page never shows fewer rows than this, however heavy they are (the newest turn must render).
    static let minimumRows = 6
    /// How far (rows) a cut may move back to start a page at a user prompt instead of mid-turn.
    static let alignmentReach = 4
    /// Characters of text that weigh one extra unit.
    static let charactersPerUnit = 600

    static func weight(of row: ChatRow) -> Int {
        switch row {
        case let .user(message): 1 + message.text.utf8.count / charactersPerUnit
        case let .assistant(message): 1 + message.text.utf8.count / charactersPerUnit
        case let .reasoning(block): 1 + block.text.utf8.count / charactersPerUnit
        case let .tools(_, tools): max(1, (tools.count + 1) / 2)
        case let .side(task): 1 + task.text.utf8.count / charactersPerUnit
        case let .agents(group): 1 + group.count / 2
        case .notice, .request, .answered, .turn, .stopped: 1
        }
    }

    /// Index of the first row of the page that ends just before `end` (0 when everything older fits one page).
    static func pageStart(before end: Int, in rows: [ChatRow]) -> Int {
        let end = min(max(end, 0), rows.count)
        var start = end
        var total = 0
        while start > 0 {
            start -= 1
            total += weight(of: rows[start])
            if total >= pageWeight, end - start >= minimumRows { break }
        }
        return aligned(start, in: rows)
    }

    /// Moves a cut back to the nearest user prompt within reach, so a page does not open on an answer whose question
    /// is hidden. (Tool runs are already one row each, so a cut never splits a tool group.)
    static func aligned(_ start: Int, in rows: [ChatRow]) -> Int {
        guard start > 0, start < rows.count else { return max(0, start) }
        for candidate in stride(from: start, through: max(0, start - alignmentReach), by: -1) {
            if case .user = rows[candidate] { return candidate }
        }
        return start
    }

    /// The first shown row: the anchor while it is still among the rows, otherwise the newest page.
    static func start(in rows: [ChatRow], anchorID: String?) -> Int {
        if let anchorID, let index = rows.firstIndex(where: { $0.id == anchorID }) { return index }
        return pageStart(before: rows.count, in: rows)
    }

    /// The first row after one step back from the current cut; always strictly earlier unless at the top.
    static func revealedStart(in rows: [ChatRow], from current: Int) -> Int {
        guard current > 0 else { return 0 }
        return min(pageStart(before: current, in: rows), current - 1)
    }
}
