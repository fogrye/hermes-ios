import Foundation
import HermesCore

/// The gateway's notice that a running turn stands still on its provider.
///
/// A provider that vanishes mid-turn does not end the turn: the agent retries for minutes and says so, with `thinking.delta`
/// frames ("⏳ waiting on provider — retrying in 3s (attempt 1/3)") and a `status.update` of kind `lifecycle` ("⏳ Provider
/// temporarily unavailable — retrying automatically in 17s (cycle 1/5); send /stop to cancel"), between empty frames and
/// spinner rewrites (verified on Hermes 0.23.3 against the mock provider with its server stopped mid-reply). The turn looks
/// busy all that time, under a half-written reply, with nothing else to say what it is waiting on.
extension ChatTranscript {
    /// Keeps `providerWait` current as `kind` is about to be applied. A wait notice sets it (only while a turn runs). It stays
    /// through the empty frames and spinner rewrites the gateway puts between its retries, so what the reader sees does not
    /// come and go with them (Hermes Desktop clears on those and shows the next notice at once; here a notice that is gone for
    /// one batch would make a row appear and leave). Progress, or the end of the turn, finishes it.
    mutating func trackProviderWait(_ kind: GatewayEvent.Kind) {
        if providerWait != nil, Self.endsProviderWait(kind) { providerWait = nil }
        guard isRunning else { return }
        switch kind {
        case let .thinkingStatus(text): noteProviderWait(text)
        case let .statusUpdate(_, text?): noteProviderWait(text)
        default: break
        }
    }

    private mutating func noteProviderWait(_ text: String) {
        guard StatusKind.ofThinkingFrame(text) == .wait else { return }
        providerWait = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Content that proves the provider answered, or that the turn is over: the wait it stood in is finished.
    private static func endsProviderWait(_ kind: GatewayEvent.Kind) -> Bool {
        switch kind {
        case .messageStart, .messageInterim, .messageComplete, .toolStart, .toolComplete, .error: true
        case let .messageDelta(text, _, _): text?.isEmpty == false
        case let .reasoningDelta(text): !text.isEmpty
        default: false
        }
    }
}
