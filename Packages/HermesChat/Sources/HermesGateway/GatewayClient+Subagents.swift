import Foundation
import HermesCore

// MARK: - SubagentServicing

extension GatewayClient {
    public func steerSubagent(runtimeID: String, subagentID: String, text: String) async throws -> Bool {
        let result = try await call("subagent.steer", .object([
            "session_id": .string(runtimeID), "subagent_id": .string(subagentID), "text": .string(text),
        ]))
        switch result["status"]?.stringValue {
        case "queued": return true
        case "rejected": return false
        // Only an explicit rejection may end a card.
        default: throw GatewayError.decoding("subagent.steer: no status")
        }
    }

    public func interruptSubagent(runtimeID: String, subagentID: String) async throws -> Bool {
        let result = try await call("subagent.interrupt", .object([
            "session_id": .string(runtimeID), "subagent_id": .string(subagentID),
        ]))
        // A reply without `found` must not end a card that may still run.
        guard let found = result["found"]?.boolValue else { throw GatewayError.decoding("subagent.interrupt: no found") }
        return found
    }
}
