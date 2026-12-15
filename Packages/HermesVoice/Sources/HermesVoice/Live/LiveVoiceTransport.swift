import Foundation
import HermesCore

/// What the voice model handed to Hermes.
public enum LiveDelegation: Hashable, Sendable {
    /// A new request. `request` is the model's restatement when the engine gives one (Gemini's `ask_hermes`);
    /// `nil` means the request is read off the transcript (GPT-Live).
    case ask(request: String?)
    /// A change to the request Hermes is working on.
    case steer(request: String?)
    /// Stop the running request, nothing in its place.
    case cancel
}

/// Events of one live engine, in the conversation's terms.
public enum LiveTransportEvent: Hashable, Sendable {
    case transcript(LiveTranscriptFragment)
    case delegation(id: String, LiveDelegation)
    /// Something to show the user (a vendor error that does not end the call).
    case notice(String)
    case speaking(Bool)
    case audioPaused(Bool)
    /// The vendor ended the session (or confirmed our close); `reason` is shown verbatim.
    case closed(reason: String, usageSeconds: Double?)
    /// The connection is gone and the engine could not restore it.
    case disconnected
}

/// One full-duplex voice engine (the "mouth"): it owns microphone, speaker and the vendor connection, and hands work to
/// Hermes through `LiveTransportEvent.delegation`. `LiveVoiceConversation` drives every engine through this.
@MainActor
public protocol LiveVoiceTransport: AnyObject {
    /// "GPT-Live", "Gemini Live": used in notices.
    var engineName: String { get }
    var onEvent: (@MainActor (LiveTransportEvent) -> Void)? { get set }
    /// Where the engine writes the microphone's (`input`) and the voice's (`output`) levels for the meter. Called before `connect`.
    func attach(levels: VoiceLevels)
    /// Opens the vendor session, seeded with earlier chat turns. Throws when it cannot start.
    func connect(history: [VoiceLiveHistoryMessage]) async throws
    /// Quiet progress the voice may use when asked how it is going.
    func think(delegationID: String?, _ content: String)
    /// Hermes' answer, to be said aloud.
    func speak(delegationID: String?, _ content: String)
    /// Session-wide steering ("The user has finished speaking. Respond now.").
    func instruct(_ content: String)
    /// An approval blocks Hermes' turn: the voice asks the user, aloud, to say approve or deny. `summary` reads after "to"
    /// ("run the command ls").
    func askApproval(_ summary: String)
    /// The approval is no longer waiting. `approved` is the user's spoken answer, which the voice learns; `nil`: it was
    /// settled elsewhere (the card, the turn), and a question not yet asked aloud is dropped.
    func approvalClosed(approved: Bool?)
    func setMuted(_ muted: Bool)
    /// The request was replaced: its result still waiting to be said must not be read.
    func dropQueuedSpeech()
    /// Stops the microphone and, when `send`, asks the vendor to end the session. Returns `true` when the vendor will
    /// confirm with `.closed` (the caller waits for it, bounded, then calls `close()`).
    func requestClose(send: Bool) -> Bool
    /// Releases everything; no events after.
    func close()
}

extension LiveVoiceTransport {
    public func attach(levels: VoiceLevels) {}

    public func askApproval(_ summary: String) {
        instruct(
            "Hermes needs the user's approval to \(summary). Ask the user to say approve or deny, "
                + "then wait for their answer. Do not answer for them."
        )
    }

    public func approvalClosed(approved: Bool?) {
        guard let approved else { return }
        instruct(
            approved
                ? "The user approved the request. Hermes is continuing."
                : "The user denied the request, so Hermes will not do it."
        )
    }
}

/// GPT-Live: WebRTC media and the `oai-events` data channel (`LiveVoicePeer`); the server exchanges the SDP offer.
@MainActor
public final class GPTLiveTransport: LiveVoiceTransport {
    public let engineName = "GPT-Live"
    public var onEvent: (@MainActor (LiveTransportEvent) -> Void)?

    private let peer: any LiveVoicePeer
    private let service: any VoiceServicing
    private let profile: String?
    private var encoder: LiveEventEncoder
    private var isMuted = false
    private var isClosing = false

    public init(peer: any LiveVoicePeer, service: any VoiceServicing, profile: String?, tuning: VoiceTuning = .standard) {
        self.peer = peer
        self.service = service
        self.profile = profile
        encoder = LiveEventEncoder(limit: tuning.liveCommentaryLimit)
    }

    public func attach(levels: VoiceLevels) {
        peer.onLevels = { [weak self, weak levels] microphone, voice in
            guard let self, let levels, !isClosing else { return }
            let input = isMuted ? 0 : microphone
            if levels.input != input { levels.input = input }
            if levels.output != voice { levels.output = voice }
        }
    }

    public func connect(history: [VoiceLiveHistoryMessage]) async throws {
        peer.onMessage = { [weak self] raw in self?.received(raw) }
        peer.onDisconnected = { [weak self] in self?.onEvent?(.disconnected) }
        peer.onAudioPaused = { [weak self] paused in self?.onEvent?(.audioPaused(paused)) }
        peer.onSpeakingChanged = { [weak self] speaking in self?.onEvent?(.speaking(speaking)) }
        let offer = try await peer.makeOffer()
        let answer = try await service.createVoiceLiveSession(sdpOffer: offer, history: history, profile: profile)
        try await peer.acceptAnswer(answer.sdp)
    }

    private func received(_ raw: String) {
        guard let event = LiveVoiceProtocol.decode(raw) else { return }
        switch event {
        case .sessionStarted: break
        case .transcript(let fragment): onEvent?(.transcript(fragment))
        case .delegationCreated(let id): onEvent?(.delegation(id: id, .ask(request: nil)))
        case .error(let message): onEvent?(.notice(message))
        case .sessionClosed(let reason, let seconds): onEvent?(.closed(reason: reason, usageSeconds: seconds))
        }
    }

    public func think(delegationID: String?, _ content: String) {
        if let event = encoder.think(delegationID: delegationID, content: content) { peer.send(event) }
    }

    public func speak(delegationID: String?, _ content: String) {
        for event in encoder.speak(delegationID: delegationID, content: content) { peer.send(event) }
    }

    public func instruct(_ content: String) {
        if let event = encoder.instruct(content) { peer.send(event) }
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        peer.setMicrophoneEnabled(!muted)
        peer.send(encoder.mute(muted))
    }

    public func dropQueuedSpeech() {}

    public func requestClose(send: Bool) -> Bool {
        isClosing = true
        let requested = send && peer.send(LiveEventEncoder.closeEvent)
        peer.setMicrophoneEnabled(false)
        return requested
    }

    public func close() {
        onEvent = nil
        peer.onMessage = nil
        peer.onDisconnected = nil
        peer.onAudioPaused = nil
        peer.onSpeakingChanged = nil
        peer.onLevels = nil
        peer.close()
    }
}
