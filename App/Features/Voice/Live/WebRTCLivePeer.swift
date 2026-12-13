import Foundation
import HermesVoice
@preconcurrency import WebRTC

enum LivePeerError: LocalizedError {
    case offerFailed
    case answerRejected

    var errorDescription: String? {
        switch self {
        case .offerFailed: "Couldn't prepare the GPT-Live call."
        case .answerRejected: "GPT-Live's call answer couldn't be used."
        }
    }
}

/// One WebRTC peer connection carrying the microphone out and the model's voice back, plus the
/// `oai-events` data channel. WebRTC's audio unit plays the voice and cancels echo.
@MainActor
final class WebRTCLivePeer: NSObject, LiveVoicePeer {
    var onMessage: (@MainActor (String) -> Void)?
    var onDisconnected: (@MainActor () -> Void)?
    var onAudioPaused: (@MainActor (Bool) -> Void)?
    var onSpeakingChanged: (@MainActor (Bool) -> Void)?
    var onLevels: (@MainActor (Float, Float) -> Void)?

    /// One factory for the process, as before: it owns WebRTC's worker, signaling and network threads and its audio device
    /// module, and is never torn down.
    private static var sharedFactory: RTCPeerConnectionFactory?

    /// Creating the factory starts those threads and the audio device module: tens of milliseconds that must not stall the
    /// main actor.
    @concurrent
    nonisolated private static func makeFactory() async -> RTCPeerConnectionFactory {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }

    private let tuning: VoiceTuning
    private let link: LiveAudioLink
    private var connection: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var microphone: RTCAudioTrack?
    private var isMicrophoneEnabled = true
    private var isClosed = false
    private var statsTask: Task<Void, Never>?
    private var isSpeaking = false
    private var lastLoud: ContinuousClock.Instant?

    override init() {
        let tuning = VoiceTuning.standard
        self.tuning = tuning
        self.link = LiveAudioLink(tuning: tuning)
        super.init()
        link.onPausedChanged = { [weak self] paused in
            guard let self, !self.isClosed else { return }
            self.onAudioPaused?(paused)
        }
    }

    func makeOffer() async throws -> String {
        try await link.start()
        let factory: RTCPeerConnectionFactory
        if let shared = Self.sharedFactory {
            factory = shared
        } else {
            factory = await Self.makeFactory()
            Self.sharedFactory = factory
        }
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: configuration, constraints: none, delegate: self) else {
            throw LivePeerError.offerFailed
        }
        self.connection = connection

        let audioConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: [
            "googEchoCancellation": "true",
            "googAutoGainControl": "true",
            "googNoiseSuppression": "true"
        ])
        let source = factory.audioSource(with: audioConstraints)
        let track = factory.audioTrack(with: source, trackId: "hermes-microphone")
        track.isEnabled = isMicrophoneEnabled
        connection.add(track, streamIds: ["hermes"])
        microphone = track

        // Created before the offer so its m-line is negotiated.
        guard let channel = connection.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration()) else {
            throw LivePeerError.offerFailed
        }
        channel.delegate = self
        self.channel = channel

        let offerConstraints = RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveAudio": "true"], optionalConstraints: nil)
        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            Self.requestOffer(connection, offerConstraints) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? LivePeerError.offerFailed)
                }
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Self.applyLocal(connection, offer) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        let deadline = ContinuousClock.now.advanced(by: tuning.liveIceWait)
        while connection.iceGatheringState != .complete, ContinuousClock.now < deadline, !isClosed {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !isClosed, let sdp = connection.localDescription?.sdp, !sdp.isEmpty else {
            throw LivePeerError.offerFailed
        }
        startStatsPolling()
        return sdp
    }

    func acceptAnswer(_ sdp: String) async throws {
        guard let connection, !isClosed else { throw LivePeerError.answerRejected }
        let answer = RTCSessionDescription(type: .answer, sdp: sdp)
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                Self.applyRemote(connection, answer) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        } catch {
            throw LivePeerError.answerRejected
        }
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        guard let channel, channel.readyState == .open else { return false }
        return channel.sendData(RTCDataBuffer(data: Data(text.utf8), isBinary: false))
    }

    func setMicrophoneEnabled(_ enabled: Bool) {
        isMicrophoneEnabled = enabled
        microphone?.isEnabled = enabled
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        statsTask?.cancel()
        statsTask = nil
        channel?.delegate = nil
        channel?.close()
        channel = nil
        microphone?.isEnabled = false
        microphone = nil
        connection?.delegate = nil
        // Closing waits for WebRTC's signaling thread: it runs before the audio session is released, on the queue that does that.
        if let closing = connection { LiveAudioSessionQueue.post { closing.close() } }
        connection = nil
        link.stop()
        setSpeaking(false)
    }

    // MARK: Speaking detection

    private func startStatsPolling() {
        statsTask?.cancel()
        let interval = tuning.liveStatsInterval
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled, !self.isClosed, let connection = self.connection else { return }
                let levels = await Self.audioLevels(connection)
                guard !Task.isCancelled, !self.isClosed else { return }
                self.noteLevel(levels.voice)
                self.onLevels?(Self.meterLevel(levels.microphone), Self.meterLevel(levels.voice))
            }
        }
    }

    /// Without an `audioLevel` stat nothing is reported; the engine has its own fallback.
    private func noteLevel(_ level: Double?) {
        guard let level else { return }
        let now = ContinuousClock.now
        if level > tuning.liveSpeakingLevel {
            lastLoud = now
            setSpeaking(true)
        } else if let lastLoud, now - lastLoud >= tuning.liveSpeakingHangover {
            setSpeaking(false)
        } else if lastLoud == nil {
            setSpeaking(false)
        }
    }

    private func setSpeaking(_ speaking: Bool) {
        guard speaking != isSpeaking else { return }
        isSpeaking = speaking
        if !speaking { lastLoud = nil }
        onSpeakingChanged?(speaking)
    }

    // MARK: WebRTC callbacks (non-isolated so the closures never inherit the main actor)

    /// WebRTC's `audioLevel` is the linear RMS (0…1) of the last packet; the meter's scale is its RMS in 8-bit units over 42.
    nonisolated private static func meterLevel(_ level: Double?) -> Float {
        guard let level, level.isFinite else { return 0 }
        return Float(min(1, max(0, level * 128 / 42)))
    }

    /// The microphone's level (`media-source`) and the voice's (`inbound-rtp`); `nil` when the stack reports none.
    nonisolated private static func audioLevels(_ connection: RTCPeerConnection) async -> (microphone: Double?, voice: Double?) {
        await withCheckedContinuation { continuation in
            connection.statistics { report in
                var microphone: Double?
                var voice: Double?
                for stat in report.statistics.values {
                    guard (stat.values["kind"] as? String) == "audio" || (stat.values["mediaType"] as? String) == "audio",
                          let value = (stat.values["audioLevel"] as? NSNumber)?.doubleValue else { continue }
                    switch stat.type {
                    case "inbound-rtp": voice = max(voice ?? 0, value)
                    case "media-source": microphone = max(microphone ?? 0, value)
                    default: break
                    }
                }
                continuation.resume(returning: (microphone, voice))
            }
        }
    }

    nonisolated private static func requestOffer(
        _ connection: RTCPeerConnection,
        _ constraints: RTCMediaConstraints,
        _ completion: @escaping @Sendable (RTCSessionDescription?, Error?) -> Void
    ) {
        connection.offer(for: constraints, completionHandler: completion)
    }

    nonisolated private static func applyLocal(
        _ connection: RTCPeerConnection,
        _ description: RTCSessionDescription,
        _ completion: @escaping @Sendable (Error?) -> Void
    ) {
        connection.setLocalDescription(description, completionHandler: completion)
    }

    nonisolated private static func applyRemote(
        _ connection: RTCPeerConnection,
        _ description: RTCSessionDescription,
        _ completion: @escaping @Sendable (Error?) -> Void
    ) {
        connection.setRemoteDescription(description, completionHandler: completion)
    }

    fileprivate func connectionStateChanged(_ state: RTCPeerConnectionState) {
        guard !isClosed else { return }
        if state == .failed || state == .closed { onDisconnected?() }
    }

    fileprivate func channelStateChanged(_ state: RTCDataChannelState) {
        guard !isClosed, state == .closed else { return }
        onDisconnected?()
    }

    fileprivate func received(_ text: String) {
        guard !isClosed else { return }
        onMessage?(text)
    }
}

extension WebRTCLivePeer: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor [weak self] in self?.connectionStateChanged(newState) }
    }
}

extension WebRTCLivePeer: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        Task { @MainActor [weak self] in self?.channelStateChanged(state) }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, let text = String(data: buffer.data, encoding: .utf8) else { return }
        Task { @MainActor [weak self] in self?.received(text) }
    }
}
