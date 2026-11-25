extension [TranscriptItem] {
    /// The turn that ended here was stopped: its newest reply says so. Looks back from the end to the message (or machine note)
    /// the turn began with, never past `notBefore`, so a turn that wrote no reply (stopped while thinking, or in a tool) marks
    /// nothing, and never the reply of an earlier turn. A message that waits for the next turn (queued, still sending, being
    /// steered in, failed) is not what the turn began with. Live and stored history use this one rule, so a reload changes nothing.
    mutating func markStoppedReply(notBefore: Int = 0) {
        var index = count
        while index > Swift.max(notBefore, 0) {
            index -= 1
            switch self[index] {
            case var .assistant(message):
                message.isStopped = true
                self[index] = .assistant(message)
                return
            case let .user(message):
                if message.delivery.isStored { return }
            case .notice:
                return
            case .reasoning, .tool:
                continue
            }
        }
    }
}
