import Testing

@testable import HermesCore

@Suite struct GatewayEventKindTests {
    @Test func signalsThatOnlyChangeChromeLeaveTheCachedTranscriptValid() {
        let chrome: [GatewayEvent.Kind] = [
            .gatewayReady, .sessionInfo(model: "m", provider: nil, running: false), .sessionTitle(storedSessionID: nil, title: "t"),
            .sessionsChanged, .cronChanged, .statusUpdate(kind: nil, text: nil), .thinkingStatus(text: ""), .unknown(type: "x"),
        ]
        for kind in chrome { #expect(!kind.changesTranscript) }
    }

    @Test func contentEventsInvalidateIt() {
        let content: [GatewayEvent.Kind] = [
            .messageStart(turnID: nil), .messageDelta(text: "a", segment: nil, turnID: nil), .messageInterim(text: "a"),
            .reasoningDelta(text: "a"), .toolGenerating(name: "t"), .error(message: "e"), .requestCancelled(requestID: "r"),
        ]
        for kind in content { #expect(kind.changesTranscript) }
    }
}
