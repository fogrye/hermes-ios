import HermesChat

/// Which rows of the transcript are grouped into turns, and where a send anchors. Pure functions over the built rows,
/// so the rules are unit-testable.
///
/// A send scrolls the new user message to the top of the viewport, so the turn it starts (the message and its reply)
/// has to be at least a viewport tall while the reply is short, and shrink into the reply as it grows. That is a layout
/// rule (a minimum height on the turn), so a turn has to be one view: the rows of the turns sent since the screen
/// opened are grouped per turn, everything older stays flat (and lazy) as before.
nonisolated enum TranscriptTurns {
    /// One user message and the rows that answer it.
    struct Turn: Identifiable {
        let id: String
        let rows: ArraySlice<ChatRow>
    }

    /// The user message a send anchors at the top: the newest one.
    static func anchorID(in rows: [ChatRow]) -> String? {
        guard let index = rows.lastIndex(where: isUser) else { return nil }
        return rows[index].id
    }

    /// Index of the first row that is grouped into a turn: the oldest of the `sends` newest user messages (the ones
    /// sent since the screen opened), or nil while nothing was sent.
    static func groupStart(in rows: [ChatRow], sends: Int) -> Int? {
        guard sends > 0 else { return nil }
        var start: Int?
        var found = 0
        for index in rows.indices.reversed() where isUser(rows[index]) {
            start = index
            found += 1
            if found == sends { break }
        }
        return start
    }

    /// The rows from `start` (a user message) on, one turn per user message.
    static func turns(in rows: [ChatRow], from start: Int) -> [Turn] {
        var result: [Turn] = []
        var turnStart = start
        for index in (start + 1)..<max(start + 1, rows.count) where isUser(rows[index]) {
            result.append(Turn(id: turnID(rows[turnStart]), rows: rows[turnStart..<index]))
            turnStart = index
        }
        if turnStart < rows.count { result.append(Turn(id: turnID(rows[turnStart]), rows: rows[turnStart...])) }
        return result
    }

    /// The id of the turn that starts with the user message `rowID`: distinct from the row's own id.
    static func turnID(for rowID: String) -> String { "turn:" + rowID }

    private static func turnID(_ row: ChatRow) -> String { turnID(for: row.id) }

    private static func isUser(_ row: ChatRow) -> Bool {
        if case .user = row { true } else { false }
    }
}
