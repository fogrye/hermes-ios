import HermesChat
import HermesCore
import Testing

@testable import Hermes

/// A chat screen that is popped must free its view model (opening a chat 100 times in one process kept 99 of them).
@MainActor
struct ChatLeakTests {
    @Test("a chat's model is freed once its screen's run task is cancelled")
    func modelIsFreedAfterTheScreenGoes() async {
        weak var weakModel: ChatViewModel?
        do {
            let h = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
            await h.start()
            weakModel = h.model
            h.stop()
        }
        for _ in 0..<30 { await drainMainActor() }
        #expect(weakModel == nil, "the view model outlived its screen")
    }
}
