import Foundation
import HermesChat
import HermesCore

/// The delegate agents of the chat (`delegate_task`): the waiting line under their card and the control calls the detail sheet uses.
extension ChatViewModel {
    /// Delegate agents are queued or running and no reply is being written: the line says "Waiting on k agents" (also after the
    /// turn ended, while Hermes still waits on them).
    var isWaitingOnAgents: Bool {
        guard controls.agents.activeCount > 0 else { return false }
        switch transcript.items.last {
        case let .reasoning(block)? where block.isStreaming && preferences.showReasoning: return false
        case let .assistant(message)? where message.isStreaming && !message.text.isEmpty: return false
        default: return true
        }
    }

    /// A message is on its way and is the newest row: the turn it starts has not been announced yet. A failed or queued
    /// delivery leaves `.sending`, which takes the line away together with the failure handling.
    var awaitsStartedTurn: Bool {
        guard case let .user(message)? = transcript.items.last else { return false }
        return message.delivery == .sending
    }

    var waitingOnAgentsText: String {
        let count = controls.agents.activeCount
        return count == 1 ? String(localized: "Waiting on 1 agent") : String(localized: "Waiting on \(count) agents")
    }

    /// `subagent.steer`: false when Hermes rejected it (the agent is not running). Not used by any view yet.
    func steerAgent(_ agent: DelegateAgent, text: String) async throws -> Bool {
        guard let runtime else { return false }
        return try await gateway.steerSubagent(runtimeID: runtime.runtimeID, subagentID: agent.id, text: text)
    }

    /// `subagent.interrupt`: false when Hermes no longer has the agent running. Not used by any view yet.
    func interruptAgent(_ agent: DelegateAgent) async throws -> Bool {
        guard let runtime else { return false }
        return try await gateway.interruptSubagent(runtimeID: runtime.runtimeID, subagentID: agent.id)
    }
}
