import Foundation
import HermesCore

/// Projects stored REST rows (`GET /api/sessions/{id}/messages`) into transcript items.
///
/// Per assistant row the order is: reasoning, text, tool calls (the model speaks before it calls tools). Tool rows are
/// folded into the call they answer. A call that never received a result is `.running` only while nothing newer follows
/// it (the turn may still be in flight); once a later user/assistant row exists it was abandoned and shows as `.failed`.
enum HistoryProjection {
    /// `display_kind` of rows the gateway writes itself, with the note Desktop shows for them.
    private static let machineNotices: [String: String] = [
        "model_switch": "Model changed",
        "personality_switch": "Personality changed",
        "auto_continue": "Resumed interrupted turn",
        "async_delegation_complete": "Background agent work finished",
        "process_complete": "Background process finished",
    ]

    static func project(_ rows: [RawMessage]) -> [TranscriptItem] {
        var items: [TranscriptItem] = []
        var toolIndex: [String: Int] = [:]
        var unmatched: Set<String> = []

        func abandonUnmatched() {
            for callID in unmatched {
                guard let index = toolIndex[callID], case var .tool(tool) = items[index] else { continue }
                tool.status = .failed
                items[index] = .tool(tool)
            }
            unmatched.removeAll()
        }

        for (position, row) in rows.enumerated() {
            if row.displayKind == "hidden" || row.role == .system {
                // The empty row that closes a turn stopped in a tool draws nothing, but it still says the turn was stopped.
                if row.interrupted, row.role == .assistant { items.markStoppedReply() }
                continue
            }
            let rowKey = row.rowID.map(String.init) ?? "n\(position)"
            // Backend-authored rows (the model-switch marker, a finished background job, …) are not something the user said:
            // Desktop shows them as a short note, never as a bubble.
            if let kind = row.displayKind, let message = machineNotices[kind] {
                abandonUnmatched()
                items.append(.notice(TranscriptNotice(id: "row-\(rowKey)", kind: .info, message: message)))
                continue
            }

            switch row.role {
            case .user:
                abandonUnmatched()
                if let item = userItem(of: row, key: rowKey) { items.append(item) }

            case .assistant:
                abandonUnmatched()
                if let reasoning = row.reasoning, !reasoning.isEmpty {
                    items.append(.reasoning(ReasoningBlock(id: "row-\(rowKey)-reasoning", text: reasoning)))
                }
                if !row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    items.append(.assistant(AssistantMessage(id: "row-\(rowKey)", text: row.content, timestamp: row.timestamp)))
                }
                for call in row.toolCalls {
                    let arguments = JSONValue.parse(call.arguments) ?? .string(call.arguments)
                    var tool = ToolActivity(
                        id: "tool-\(call.id)", name: call.name, arguments: arguments, status: .running, startedAt: row.timestamp
                    )
                    tool.context = ToolPresentation.derivedContext(of: tool)
                    toolIndex[call.id] = items.count
                    unmatched.insert(call.id)
                    items.append(.tool(tool))
                }
                // The partial reply (or, with no text, the newest reply of the turn) was stopped: the stored row says so.
                if row.interrupted { items.markStoppedReply() }

            case .tool:
                let result = ToolResultClassifier.parseStoredText(row.content)
                let status = ToolResultClassifier.status(for: result)
                if let callID = row.toolCallID, let index = toolIndex[callID], case var .tool(tool) = items[index] {
                    tool.result = result
                    tool.inlineDiff = row.inlineDiff
                    tool.status = status
                    items[index] = .tool(tool)
                    unmatched.remove(callID)
                } else {
                    // Result without its call (call row trimmed away): still show it.
                    let callID = row.toolCallID ?? "row-\(rowKey)"
                    items.append(.tool(ToolActivity(
                        id: "tool-\(callID)", name: row.toolName ?? "tool", result: result, status: status, startedAt: row.timestamp,
                        inlineDiff: row.inlineDiff
                    )))
                }

            case .system:
                break
            }
        }
        return items
    }

    /// A stored user row as a bubble: a steer row (a message the turn took in mid-way) shows the user's own words, not the
    /// marker the model got them in, as `.steered`; any other row is the user's text with its attachments, `.sent`.
    private static func userItem(of row: RawMessage, key: String) -> TranscriptItem? {
        if SteerMarker.isSteer(displayKind: row.displayKind, content: row.content) {
            let text = SteerMarker.text(in: row.content)
            guard !text.isEmpty else { return nil }
            return .user(UserMessage(id: "row-\(key)", text: text, timestamp: row.timestamp, delivery: .steered))
        }
        let parsed = UserContentParser.parse(row.content)
        guard !parsed.text.isEmpty || !parsed.attachments.isEmpty else { return nil }
        return .user(UserMessage(
            id: "row-\(key)", text: parsed.text, attachments: parsed.attachments, timestamp: row.timestamp, delivery: .sent
        ))
    }
}

extension ToolPresentation {
    /// Short single-line context derived from arguments (history rows carry no `context`).
    static func derivedContext(of tool: ToolActivity) -> String? {
        guard let detail = describe(tool).detail else { return nil }
        let line = detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? detail
        return line.count > 160 ? String(line.prefix(159)) + "…" : line
    }
}
