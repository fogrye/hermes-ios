import Foundation
import HermesChat
import HermesCore

/// How the requests of a transcript attach to its tool calls, worked out once per `ChatRow.build`.
nonisolated struct ApprovalLayout {
    /// Tool id → how the request that gated it was answered (rides on that call's row).
    private(set) var answers: [String: ToolAnswer] = [:]
    /// Answered requests without a call in the transcript: one-line notes.
    private(set) var notes: [AnsweredRequest] = []
    /// Tool ids waiting for an approval.
    let awaiting: Set<String>
    /// Pending requests under the call they gate.
    private(set) var requestsByTool: [String: [ServerRequest]] = [:]
    /// Pending requests no call is known for: they close the transcript.
    let unpaired: [ServerRequest]

    /// `gated` is `ApprovalPairing.gatedTools` (worked out here when `nil`).
    init(items: [TranscriptItem], answered: [AnsweredRequest], requests: [ServerRequest], gated: [String: String]?) {
        let toolIDs = Set(items.compactMap { item -> String? in
            if case let .tool(tool) = item { tool.id } else { nil }
        })
        for note in answered {
            if let toolID = note.toolID, toolIDs.contains(toolID) {
                answers[toolID] = ToolAnswer(symbol: note.symbol, text: note.text)
            } else {
                notes.append(note)
            }
        }
        let gated = gated ?? ApprovalPairing.gatedTools(
            items: items, requests: requests, claimed: Set(answered.compactMap(\.toolID))
        )
        awaiting = Set(gated.values)
        for request in requests {
            if let toolID = gated[request.id] { requestsByTool[toolID, default: []].append(request) }
        }
        unpaired = requests.filter { gated[$0.id] == nil }
    }
}

/// Which tool call each open request gates, so the transcript can keep a card with its call.
///
/// The wire names no tool id: an approval carries the command, a description and (sometimes) a tool name, and the server
/// emits `tool.start` just before it asks. So a request is matched to a running call by what they share, strongest first:
/// the same command and tool name, the same command, the same tool name, and finally arrival order (the oldest unmatched
/// request takes the oldest unmatched running call). A clarify request only ever matches a running `clarify` call.
nonisolated enum ApprovalPairing {
    /// `request id → tool id`, for the requests that gate a call.
    /// - Parameters:
    ///   - claimed: calls whose request was already answered; they are not offered to another request.
    ///   - pinned: pairs found before (`request id → tool id`) and kept while that call exists, so a card does not jump
    ///     to the end of the transcript when its call finishes while the answer is still on its way.
    static func gatedTools(
        items: [TranscriptItem], requests: [ServerRequest], claimed: Set<String> = [], pinned: [String: String] = [:]
    ) -> [String: String] {
        guard !requests.isEmpty else { return [:] }
        let tools = items.compactMap { item -> ToolActivity? in
            if case let .tool(tool) = item { tool } else { nil }
        }
        let existing = Set(tools.map(\.id))
        var taken = claimed
        var paired: [String: String] = [:]
        for request in requests {
            guard let toolID = pinned[request.id], existing.contains(toolID), taken.insert(toolID).inserted else { continue }
            paired[request.id] = toolID
        }

        let running = tools.filter { $0.status == .running }
        for tier in stride(from: 3, through: 0, by: -1) {
            for request in requests where paired[request.id] == nil {
                guard let tool = running.first(where: { !taken.contains($0.id) && affinity(of: request, to: $0) == tier }) else {
                    continue
                }
                taken.insert(tool.id)
                paired[request.id] = tool.id
            }
        }
        return paired
    }

    /// 0…3 for a call the request may gate (command match counts 2, tool-name match 1); `nil` when it cannot.
    private static func affinity(of request: ServerRequest, to tool: ToolActivity) -> Int? {
        switch request {
        case let .approval(approval):
            var score = 0
            if approval.toolName == tool.name { score += 1 }
            if let command = commandText(of: tool), sameCommand(command, approval.command) { score += 2 }
            return score
        case .clarify:
            return tool.name == "clarify" ? 1 : nil
        case let .connection(operation):
            // The operation names the call that opened it; failing that, any running connections tool.
            if operation.toolCallID == tool.id { return 3 }
            return ["manage_connections", "manage_catalog"].contains(tool.name) ? 1 : nil
        case let .input(input):
            guard input.kind == .sudo else { return 0 }
            var score = 0
            if tool.name == "terminal" { score += 1 }
            if let command = commandText(of: tool), let asked = input.command, sameCommand(command, asked) { score += 2 }
            return score
        case .other:
            return 0
        }
    }

    private static func commandText(of tool: ToolActivity) -> String? {
        for key in ["command", "code"] {
            if let text = tool.arguments?[key]?.stringValue, !text.isEmpty { return text }
        }
        return tool.context
    }

    /// Equal, or one is the other's start (a row context may be clipped with an ellipsis).
    private static func sameCommand(_ lhs: String, _ rhs: String) -> Bool {
        let left = stem(lhs), right = stem(rhs)
        guard !left.isEmpty, !right.isEmpty else { return false }
        return left == right || left.hasPrefix(right) || right.hasPrefix(left)
    }

    private static func stem(_ text: String) -> String {
        var stem = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.hasSuffix("…") || stem.hasSuffix("...") {
            stem = String(stem.dropLast(stem.hasSuffix("…") ? 1 : 3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return stem
    }
}
