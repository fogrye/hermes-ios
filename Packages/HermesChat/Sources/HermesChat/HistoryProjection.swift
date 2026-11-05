import Foundation
import HermesCore

/// Projects stored REST rows (`GET /api/sessions/{id}/messages`) into transcript items.
///
/// Per assistant row the order is: reasoning, text, tool calls (the model speaks before it calls tools). Tool rows are
/// folded into the call they answer. A call that never received a result is `.running` only while nothing newer follows
/// it (the turn may still be in flight); once a later user/assistant row exists it was abandoned and shows as `.failed`.
enum HistoryProjection {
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
            if row.displayKind == "hidden" || row.role == .system { continue }
            let rowKey = row.rowID.map(String.init) ?? "n\(position)"

            switch row.role {
            case .user:
                abandonUnmatched()
                let parsed = UserContentParser.parse(row.content)
                guard !parsed.text.isEmpty || !parsed.attachments.isEmpty else { continue }
                items.append(.user(UserMessage(
                    id: "row-\(rowKey)", text: parsed.text, attachments: parsed.attachments, timestamp: row.timestamp, delivery: .sent
                )))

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

            case .tool:
                let result = ToolResultClassifier.parseStoredText(row.content)
                let status = ToolResultClassifier.status(for: result)
                if let callID = row.toolCallID, let index = toolIndex[callID], case var .tool(tool) = items[index] {
                    tool.result = result
                    tool.status = status
                    items[index] = .tool(tool)
                    unmatched.remove(callID)
                } else {
                    // Result without its call (call row trimmed away): still show it.
                    let callID = row.toolCallID ?? "row-\(rowKey)"
                    items.append(.tool(ToolActivity(
                        id: "tool-\(callID)", name: row.toolName ?? "tool", result: result, status: status, startedAt: row.timestamp
                    )))
                }

            case .system:
                break
            }
        }
        return items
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
