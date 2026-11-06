import Foundation
import HermesCore

// MARK: - SideTurnServicing

extension GatewayClient {
    public func askAside(runtimeID: String, text: String) async throws -> String {
        try await startSideTask("prompt.btw", runtimeID: runtimeID, text: text)
    }

    public func runInBackground(runtimeID: String, text: String) async throws -> String {
        try await startSideTask("prompt.background", runtimeID: runtimeID, text: text)
    }

    /// Both RPCs answer `{task_id}` at once; the answer comes later as an event carrying that id.
    private func startSideTask(_ method: String, runtimeID: String, text: String) async throws -> String {
        let result = try await call(method, .object(["session_id": .string(runtimeID), "text": .string(text)]))
        guard let id = result["task_id"]?.stringValue, !id.isEmpty else { throw GatewayError.decoding("\(method): no task id") }
        return id
    }

    public func sessionControl(runtimeID: String) async throws -> SessionControl {
        SessionControl(json: try await call("session.control.read", .object(["session_id": .string(runtimeID)])))
    }

    public func controlGoal(runtimeID: String, action: GoalAction) async throws -> ControlActionResult {
        let result = try await call("session.control", .object([
            "session_id": .string(runtimeID), "action": .string(action.rawValue), "args": .object([:]),
        ]))
        return ControlActionResult(json: result)
    }
}
