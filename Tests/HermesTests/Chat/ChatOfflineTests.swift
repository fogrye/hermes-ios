import Foundation
import HermesChat
import HermesCore
import Testing

@testable import Hermes

/// A chat opened while the server cannot be reached: a saved transcript is on screen at once, one that was never saved says
/// so in place (no skeleton, no blocking error) and loads when the connection comes back.
@MainActor
@Suite("Chat opened offline")
struct ChatOfflineTests {
    @Test("a chat with no saved transcript says it is not available offline, and opens when the connection returns")
    func unsavedChat() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.isUnavailableOffline }, "the placeholder replaces the skeleton")
        #expect(harness.model.transcript.items.isEmpty)

        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.phase == .ready && !harness.model.isUnavailableOffline })
        #expect(harness.model.transcript.userTexts == ["List two fruits"])
    }

    @Test("a failed connection with nothing saved is the same placeholder")
    func failedConnection() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.setConnectionState(.failed(reason: "offline"))
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.isUnavailableOffline })
    }

    @Test("a saved chat shows its transcript offline, composer reconnecting, and never the placeholder")
    func savedChat() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), cached: Fixture.history())
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.composer.isReconnecting })
        #expect(harness.model.phase == .ready)
        #expect(harness.model.transcript.userTexts == ["List two fruits"], "the saved transcript is there in the first frame")
        #expect(!harness.model.isUnavailableOffline)
    }

    @Test("a new chat is never unavailable offline")
    func newChat() async {
        let harness = ChatHarness(target: .newChat(profile: nil), history: [])
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.isReconnecting })
        #expect(!harness.model.isUnavailableOffline)
    }
}
