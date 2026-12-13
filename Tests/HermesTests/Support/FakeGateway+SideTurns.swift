import Foundation
import HermesCore

/// The side-turn and goal calls of `FakeGateway`, scripted through `FakeChatControl.State` and recorded in `calls`.
extension FakeGateway {
    private func noteSide(_ call: String) {
        state.withLock { $0.calls.append(call) }
    }

    private func nextSideTaskID() throws -> String {
        try chat.state.withLock { state in
            if let failure = state.sideFailure { throw failure }
            return state.sideTaskIDs.isEmpty ? "task-x" : state.sideTaskIDs.removeFirst()
        }
    }

    func askAside(runtimeID: String, text: String) async throws -> String {
        noteSide("askAside(\(runtimeID),\(text))")
        return try nextSideTaskID()
    }

    func runInBackground(runtimeID: String, text: String) async throws -> String {
        noteSide("runInBackground(\(runtimeID),\(text))")
        return try nextSideTaskID()
    }

    func sessionControl(runtimeID: String) async throws -> SessionControl {
        noteSide("sessionControl(\(runtimeID))")
        return chat.state.withLock { $0.control }
    }

    func controlGoal(runtimeID: String, action: GoalAction) async throws -> ControlActionResult {
        noteSide("controlGoal(\(runtimeID),\(action.rawValue))")
        return chat.state.withLock { state in
            if let result = state.goalResult { return result }
            return ControlActionResult(control: state.control)
        }
    }
}

extension FakeGateway {
    func steerSubagent(runtimeID: String, subagentID: String, text: String) async throws -> Bool {
        state.withLock { $0.calls.append("steerSubagent(\(runtimeID),\(subagentID),\(text))") }
        return true
    }

    func interruptSubagent(runtimeID: String, subagentID: String) async throws -> Bool {
        state.withLock { $0.calls.append("interruptSubagent(\(runtimeID),\(subagentID))") }
        return true
    }
}
