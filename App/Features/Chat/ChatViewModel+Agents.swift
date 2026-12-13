import Foundation
import HermesChat
import HermesCore

/// The delegate agents of the chat (`delegate_task`): the control calls the detail sheet uses.
extension ChatViewModel {
    /// A message is on its way and is the newest row: the turn it starts has not been announced yet. A failed or queued
    /// delivery leaves `.sending`, which takes the line away together with the failure handling.
    var awaitsStartedTurn: Bool {
        guard case let .user(message)? = transcript.items.last else { return false }
        return message.delivery == .sending
    }

    /// `subagent.steer`: false when Hermes rejected it (the agent is not running).
    func steerAgent(_ agent: DelegateAgent, text: String) async throws -> Bool {
        guard let runtime else { return false }
        return try await gateway.steerSubagent(runtimeID: runtime.runtimeID, subagentID: agent.id, text: text)
    }

    /// `subagent.interrupt`: false when Hermes no longer has the agent running.
    func interruptAgent(_ agent: DelegateAgent) async throws -> Bool {
        guard let runtime else { return false }
        return try await gateway.interruptSubagent(runtimeID: runtime.runtimeID, subagentID: agent.id)
    }
}
