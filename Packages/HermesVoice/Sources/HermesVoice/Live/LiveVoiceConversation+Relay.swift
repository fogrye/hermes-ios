import Foundation

/// Bookkeeping of the delegation Hermes is answering.
struct LiveRelayState {
    var delegationID: String
    /// Reply segments that existed at submit time (the previous turn's); never relayed.
    var baseline: Set<String>
    var submittedAt: ContinuousClock.Instant
    /// Characters of the sanitized reply already handed to the voice.
    var spokenLength = 0
    var lastToolLabel: String?
    var turnObserved = false
    var noticedPendingInput = false
}

extension LiveVoiceConversation {
    func startRelay() {
        relayTask?.cancel()
        let sleep = self.sleep
        let interval = tuning.liveRelayInterval
        relayTask = Task { [weak self] in
            self?.relayTick()
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                relayTick()
            }
        }
    }

    func clearDelegation() {
        relay = nil
        relayTask?.cancel()
        relayTask = nil
        refreshPhase()
    }

    func sendThinking(delegationID: String, _ content: String) {
        if let event = encoder.think(delegationID: delegationID, content: content) { peer.send(event) }
    }

    func sendSpeech(delegationID: String, _ content: String) {
        for event in encoder.speak(delegationID: delegationID, content: content) { peer.send(event) }
    }

    /// Drives the reply back into the voice: sentence-chunked commentary as Hermes writes, quiet tool progress as
    /// thinking appends, and the delegation is cleared when the turn settles.
    func relayTick() {
        guard isActive, var state = relay, let host else { return }
        let id = state.delegationID
        let running = host.isTurnRunning
        if running { state.turnObserved = true }
        trackProgress(&state, host: host)
        let segments = host.replySegments().filter { !state.baseline.contains($0.id) && !$0.text.isEmpty }
        if segments.isEmpty {
            // The submit ack lags: give the turn time to be seen running before "idle, no reply" means finished.
            let waited = now() - state.submittedAt > tuning.liveDelegationGrace
            if !running, state.turnObserved || waited {
                if state.spokenLength == 0 {
                    sendThinking(delegationID: id, "Hermes finished that request without a spoken result.")
                }
                clearDelegation()
            } else {
                relay = state
            }
            return
        }
        state.turnObserved = true
        let spoken = Array(SpeechText.sanitize(segments.map(\.text).joined(separator: "\n\n")))
        state.spokenLength = min(state.spokenLength, spoken.count)
        if running || segments.contains(where: \.isStreaming) {
            // Only completed sentences while streaming; the tail lands when the turn settles.
            let cut = Self.sentenceCut(spoken, after: state.spokenLength)
            if cut > state.spokenLength {
                sendSpeech(delegationID: id, String(spoken[state.spokenLength..<cut]))
                state.spokenLength = cut
            }
            relay = state
            return
        }
        if spoken.count > state.spokenLength {
            sendSpeech(delegationID: id, String(spoken[state.spokenLength...]))
        }
        clearDelegation()
    }

    private func trackProgress(_ state: inout LiveRelayState, host: any VoiceTurnHosting) {
        let id = state.delegationID
        if let tool = host.activeToolLabel(), tool != state.lastToolLabel {
            state.lastToolLabel = tool
            sendThinking(delegationID: id, "Hermes is working: \(tool). Not done yet.")
        }
        if host.pendingInput != .none {
            if !state.noticedPendingInput {
                state.noticedPendingInput = true
                sendThinking(delegationID: id, "Hermes is waiting for the user to answer a request on the phone screen.")
            }
        } else {
            state.noticedPendingInput = false
        }
        relay = state
        refreshPhase()
    }

    /// The end (exclusive) of the last complete sentence (`". "` boundary) past `spokenLength`, else `spokenLength`.
    static func sentenceCut(_ text: [Character], after spokenLength: Int) -> Int {
        var index = text.count - 2
        while index > spokenLength {
            if text[index] == ".", text[index + 1] == " " { return index + 1 }
            index -= 1
        }
        return spokenLength
    }
}
