#if os(iOS) || os(watchOS)
import AVFAudio
import Foundation

extension VoiceAudioEngine {
    /// Queues s16le mono PCM. A chunk at a different rate drops what is still queued and reconnects the player.
    public func play(_ pcm: Data, sampleRate: Double) {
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

    /// Returns when everything queued has played (or a watchdog fires 10 s after it should have ended).
    public func drained() async {
        guard !queue.isEmpty else { return }
        await withCheckedContinuation { drainWaiters.append($0) }
    }

    public func stopPlayback() {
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
        let current = generation
        queue.append(QueuedBuffer(id: id, buffer: buffer))
        mic.setPlaying(true)
        let now = ContinuousClock.now
        scheduledEnd = max(now, scheduledEnd).advanced(by: .seconds(Double(buffer.frameLength) / buffer.format.sampleRate))
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.bufferPlayed(id: id, generation: current) }
        }
        if !player.isPlaying { player.play() }
        armWatchdog()
    }

    private func bufferPlayed(id: Int, generation played: Int) {
        guard played == generation else { return }
        queue.removeAll { $0.id == id }
        if queue.isEmpty { playbackEnded() }
    }

    /// Invalidates every buffer in flight; their completions are ignored.
    func clearQueue() {
        generation += 1
        queue.removeAll()
        scheduledEnd = ContinuousClock.now
    }

    /// Nothing is queued any more: release the half-duplex gate, zero the meter, wake `drained()`.
    func playbackEnded() {
        guard queue.isEmpty else { return }
        drainWatchdog?.cancel()
        drainWatchdog = nil
        mic.setPlaying(false)
        levels?.output = 0
        let waiters = drainWaiters
        drainWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func armWatchdog() {
        guard drainWatchdog == nil else { return }
        let grace = tuning.drainGrace
        drainWatchdog = Task { [weak self] in
            while let deadline = self?.scheduledEnd.advanced(by: grace) {
                try? await ContinuousClock().sleep(until: deadline)
                guard !Task.isCancelled, let self else { return }
                if ContinuousClock.now >= self.scheduledEnd.advanced(by: grace) {
                    voiceAudioLogger.error("Playback never reported completion; releasing drain waiters")
                    self.drainWatchdog = nil
                    self.clearQueue()
                    self.playbackEnded()
                    return
                }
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
        let hadPending = !queue.isEmpty
        let carried = queue.map(\.buffer).filter { abs($0.format.sampleRate - outputRate) < 0.5 }
        clearQueue()
        try startEngine()
        for buffer in carried { schedule(buffer) }
        if hadPending, carried.isEmpty { playbackEnded() }
    }
}
#endif
