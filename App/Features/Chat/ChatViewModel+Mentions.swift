import Foundation

extension ChatViewModel {
    /// What the server is asked to run for `message`: its text, plus a note naming the agents it `@mentions` (see
    /// `BotMentions`) so the agent can message the right teammate with `message_agent`. A skill invocation is sent as the
    /// skill's own text and is left alone.
    func promptText(for message: OutgoingMessage) -> String {
        guard message.displayText == nil else { return message.text }
        return BotMentions.annotated(message.text, roster: context.roster(), active: target.profile)
    }
}
