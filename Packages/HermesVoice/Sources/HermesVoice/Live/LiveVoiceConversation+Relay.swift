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
    /// Since when the turn has not been running (a turn that has not reported its start yet is not running either).
    var idleSince: ContinuousClock.Instant?
    var noticedPendingInput = false
    /// The reply text `sanitized` was made from: sanitizing walks the whole reply, so it runs only when the text changed.
    var sanitizedSource = ""
    var sanitized: [Character] = []
}

extension LiveVoiceConversation {
    func startRelay() {
        relayTask?.cancel()
        let sleep = self.sleep
        let interval = tuning.liveRelayInterval
        relayTask = Task { [weak self] in
            await self?.relayTick()
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                await relayTick()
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
        transport.think(delegationID: delegationID, content)
    }

    func sendSpeech(delegationID: String, _ content: String) {
        transport.speak(delegationID: delegationID, content)
    }

    /// Drives the reply back into the voice: sentence-chunked commentary as Hermes writes, quiet tool progress as
    /// thinking appends, and the delegation is cleared when the turn settles.
    func relayTick() async {
        guard isActive, var state = relay, let host else { return }
        let id = state.delegationID
        let running = host.isTurnRunning
        if running {
            state.turnObserved = true
            state.idleSince = nil
        } else if state.idleSince == nil {
            state.idleSince = now()
        }
        trackProgress(&state, host: host)
        let segments = host.replySegments().filter { !state.baseline.contains($0.id) && !$0.text.isEmpty }
        if segments.isEmpty {
            // The submit ack lags, and so does the turn's first event: a turn seen running is finished only once it has
            // stayed idle (`liveRelaySettle`); one never seen running, after the grace.
            let waited = now() - state.submittedAt > tuning.liveDelegationGrace
            let settled = state.idleSince.map { now() - $0 >= tuning.liveRelaySettle } ?? false
            if !running, (state.turnObserved && settled) || waited {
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
        let source = segments.map(\.text).joined(separator: "\n\n")
        if source != state.sanitizedSource {
            // Sanitizing is a dozen regular expressions over the whole reply (milliseconds on a long one): off the main actor.
            let spoken = await Self.speakable(source)
            // The delegation may have ended or been replaced while the text was prepared.
            guard isActive, relay?.delegationID == id else { return }
            state.sanitizedSource = source
            state.sanitized = spoken
        }
        let spoken = state.sanitized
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
                // With voice approvals the voice has been told to ask; otherwise the answer is a tap on the phone.
                if pendingApprovalPrompt == nil {
                    sendThinking(delegationID: id, "Hermes is waiting for the user to answer a request on the phone screen.")
                }
            }
        } else {
            state.noticedPendingInput = false
        }
        relay = state
        refreshPhase()
    }

    /// The speakable characters of a reply (`SpeechText.sanitize`): linear in the length of the reply, so never on the main actor.
    @concurrent
    static func speakable(_ text: String) async -> [Character] {
        Array(SpeechText.sanitize(text))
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
