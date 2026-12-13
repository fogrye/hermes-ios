#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation

extension VoiceAudioCore {
    /// Queues s16le mono PCM. A chunk at a different rate (or after a `stopPlayback`) drops what is still queued; the
    /// engine's mirror already counted it that way (`generation`), this is the audio side of the same decision.
    func play(_ pcm: Data, sampleRate: Double, generation: Int, seq: Int) {
        defer {
            processedSeq = seq
            if buffers.isEmpty { playbackEnded() }
        }
        if generation != commandGeneration {
            commandGeneration = generation
            clearQueue()
            byteCarry.reset()
        }
        guard isRunning, !isInterrupted, player != nil, sampleRate > 0 else { return }
        if abs(sampleRate - outputRate) >= 0.5 {
            clearQueue()
            byteCarry.reset()
            outputRate = sampleRate
            guard reconnectPlayer() else { return }
        }
        let aligned = byteCarry.align(pcm)
        guard !aligned.isEmpty, let buffer = Self.makeBuffer(pcm: aligned, sampleRate: outputRate) else { return }
        schedule(buffer)
    }

    func stopPlayback(generation: Int) {
        commandGeneration = generation
        clearQueue()
        byteCarry.reset()
        player?.stop()
        playbackEnded()
    }

    // MARK: Scheduling

    static func makeBuffer(pcm: Data, sampleRate: Double) -> AVAudioPCMBuffer? {
        let samples = PCM.floats(fromS16LE: pcm)
        guard !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        channel.update(from: samples, count: samples.count)
        return buffer
    }

    func schedule(_ buffer: AVAudioPCMBuffer) {
        guard let player else { return }
        let id = nextBufferID
        nextBufferID += 1
        let current = epoch
        buffers.append(QueuedBuffer(id: id, buffer: buffer))
        mic.setPlaying(true)
        let now = ContinuousClock.now
        scheduledEnd = max(now, scheduledEnd).advanced(by: .seconds(Double(buffer.frameLength) / buffer.format.sampleRate))
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { await self?.bufferPlayed(id: id, epoch: current) }
        }
        if !player.isPlaying { player.play() }
        armWatchdog()
    }

    private func bufferPlayed(id: Int, epoch played: Int) {
        guard played == epoch else { return }
        buffers.removeAll { $0.id == id }
        if buffers.isEmpty { playbackEnded() }
    }

    /// Invalidates every buffer in flight; their completions are ignored.
    func clearQueue() {
        epoch += 1
        buffers.removeAll()
        scheduledEnd = ContinuousClock.now
    }

    /// Nothing is queued any more: release the half-duplex gate and tell the main actor (it zeroes the meter and wakes
    /// `drained()`).
    func playbackEnded() {
        guard buffers.isEmpty else { return }
        drainWatchdog?.cancel()
        drainWatchdog = nil
        mic.setPlaying(false)
        hub.publishIdle(generation: commandGeneration, through: processedSeq)
    }

    private func armWatchdog() {
        guard drainWatchdog == nil else { return }
        let grace = tuning.drainGrace
        drainWatchdog = Task { [weak self] in await self?.watch(grace: grace) }
    }

    /// Releases a queue that never reported completion, `grace` after the scheduled audio should have ended.
    private func watch(grace: Duration) async {
        while !Task.isCancelled {
            try? await ContinuousClock().sleep(until: scheduledEnd.advanced(by: grace))
            guard !Task.isCancelled else { return }
            if ContinuousClock.now >= scheduledEnd.advanced(by: grace) {
                voiceAudioLogger.error("Playback never reported completion; releasing drain waiters")
                drainWatchdog = nil
                clearQueue()
                playbackEnded()
                return
            }
        }
    }

    /// Reconnects the player at the new output rate (the queue was already dropped).
    private func reconnectPlayer() -> Bool {
        guard let engine, let player,
              let format = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1) else { return false }
        player.removeTap(onBus: 0)
        player.stop()
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        installOutputTap(on: player)
        return true
    }

    /// Rebuilds the engine after a route / configuration change and re-schedules the unplayed buffers of the same format.
    func rebuildEngine() throws {
        let hadPending = !buffers.isEmpty
        let carried = buffers.map(\.buffer).filter { abs($0.format.sampleRate - outputRate) < 0.5 }
        clearQueue()
        try startEngine()
        for buffer in carried { schedule(buffer) }
        if hadPending, carried.isEmpty { playbackEnded() }
    }
}
#endif
