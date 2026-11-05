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

    /// Folds a transcript into rows. `answered` notes are placed right after the item they followed.
    static func build(items: [TranscriptItem], answered: [AnsweredRequest], requests: [ServerRequest]) -> [ChatRow] {
        var rows: [ChatRow] = []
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
            rows.append(contentsOf: notes.map(ChatRow.answered))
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
            case let .user(message): rows.append(.user(message))
            case let .reasoning(block): rows.append(.reasoning(block))
            case let .assistant(message): rows.append(.assistant(message))
            case let .notice(notice): rows.append(.notice(notice))
            case .tool: break
            }
            appendNotes(after: item.id)
            flushTools()
        }
        flushTools()
        rows.append(contentsOf: requests.map(ChatRow.request))
        return rows
    }
}
