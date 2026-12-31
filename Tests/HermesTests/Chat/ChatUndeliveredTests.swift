import Foundation
import HermesCore
import Testing
@testable import Hermes

/// A message that was not delivered is in one place: its row (with Retry) while the chat is open, never in the composer as
/// well, where tapping both would send it twice. It is not lost when the chat closes.
@MainActor
@Suite("Undelivered messages")
struct ChatUndeliveredTests {
    private let key = "session::s1"

    private func failedSend(drafts: ChatDraftStore) async -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), drafts: drafts) { _, gateway in
            gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        }
        await harness.start()
        harness.model.composer.draft = "keep me"
        harness.model.composer.add(Fixture.image())
        harness.model.send()
        #expect(await eventually { if case .failed = harness.model.lastUserDelivery { true } else { false } })
        return harness
    }

    @Test("the row holds it, the composer does not, and the draft store keeps its text")
    func onePlaceWhileOpen() async {
        let drafts = ChatDraftStore()
        let harness = await failedSend(drafts: drafts)
        defer { harness.stop() }
        #expect(harness.model.composer.draft.isEmpty && harness.model.composer.attachments.isEmpty)
        #expect(await eventually { drafts.draft(for: key) == "keep me" })
        harness.model.composer.draft = "next"
        harness.model.saveDraft()
        #expect(drafts.draft(for: key) == "keep me\n\nnext", "a saved draft never drops the message that did not go out")
    }

    @Test("closing the chat moves it into the composer and takes the row away")
    func movesToTheComposerOnClose() async {
        let drafts = ChatDraftStore()
        let harness = await failedSend(drafts: drafts)
        harness.stop()
        #expect(await eventually { harness.model.composer.draft == "keep me" })
        #expect(harness.model.composer.attachments.count == 1)
        #expect(!harness.model.transcript.userTexts.contains("keep me"))
        #expect(drafts.draft(for: key) == "keep me")
    }

    @Test("a retry that goes through leaves nothing behind")
    func retryLeavesNothing() async throws {
        let drafts = ChatDraftStore()
        let harness = await failedSend(drafts: drafts)
        defer { harness.stop() }
        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 3)) }
        harness.model.retry(messageID: try #require(harness.model.transcript.lastUser?.id))
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        #expect(harness.model.composer.draft.isEmpty)
        #expect((drafts.draft(for: key) ?? "").isEmpty)
    }
}
