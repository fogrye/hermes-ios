import Foundation

// Interruptions (calls, Siri), lost connection and audio failures: pause, then pick up where the conversation was.
extension VoiceConversation {
    func handle(_ event: VoiceAudioEvent) {
        guard !isEnding else { return }
        switch event {
        case .interruptionBegan: pause(.interrupted)
        case .interruptionEnded: startResume()
        case .failed: pause(.audioFailed)
        case .engineRestarted: break
        }
    }

    func checkConnection(_ host: any VoiceTurnHosting) {
        if !host.isConnected {
            switch phase {
            case .idle, .connecting, .paused: break
            default: pause(.offline)
            }
        } else if phase == .paused(.offline) {
            restoreFromPause()
        }
    }

    /// Stops what is audible and listening; remembers where to continue.
    func pause(_ reason: VoicePauseReason) {
        switch phase {
        case .idle, .connecting: return
        case .paused(.interrupted) where reason == .offline: return
        case .paused: break
        default: pausedFrom = phase
        }
        thinking.stop()
        resumeTask?.cancel()
        resumeTask = nil
        if reason != .offline {
            audio.stopPlayback()
            setPipelinePlaying(false)
        }
        holding = false
        caption = ""
        heardSpeech = false
        discardUtterance()
        phase = .paused(reason)
    }

    /// Continues after a pause: back to waiting for the reply when one is still on its way, else listening.
    func restoreFromPause() {
        guard isPaused, !isEnding else { return }
        if session != nil, awaitingReply {
            resumeReplyPhase()
        } else {
            enterListening()
        }
    }

    /// Re-activates the audio session after an interruption: immediately, then after 0.5, 1 and 2 s.
    func startResume() {
        guard phase == .paused(.interrupted), resumeTask == nil else { return }
        resumeTask = Task { [weak self] in
            guard let self else { return }
            for delay in tuning.resumeDelays {
                if delay > .zero {
                    do { try await sleep(delay) } catch { break }
                }
                guard !Task.isCancelled, !isEnding else { break }
                do {
                    try await audio.resume()
                    resumeTask = nil
                    restoreFromPause()
                    return
                } catch {
                    continue
                }
            }
            resumeTask = nil
        }
    }

    /// The audio engine failed: start it again.
    func retryAudio() {
        guard phase == .paused(.audioFailed), resumeTask == nil else { return }
        resumeTask = Task { [weak self] in
            guard let self else { return }
            defer { resumeTask = nil }
            do {
                try await audio.start(duplex: .full)
            } catch {
                post(notice: Self.message(for: error))
                return
            }
            guard !isEnding else { return }
            await pipeline.start(frames: audio.microphone())
            restoreFromPause()
        }
    }
}
