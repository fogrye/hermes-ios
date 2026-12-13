import Foundation

/// The WebRTC side of a GPT-Live session (implemented by the app; faked in tests).
@MainActor
public protocol LiveVoicePeer: AnyObject {
    var onMessage: (@MainActor (String) -> Void)? { get set }
    var onDisconnected: (@MainActor () -> Void)? { get set }
    var onAudioPaused: (@MainActor (Bool) -> Void)? { get set }
    var onSpeakingChanged: (@MainActor (Bool) -> Void)? { get set }
    func makeOffer() async throws -> String
    func acceptAnswer(_ sdp: String) async throws
    @discardableResult func send(_ text: String) -> Bool
    func setMicrophoneEnabled(_ enabled: Bool)
    func close()
}
