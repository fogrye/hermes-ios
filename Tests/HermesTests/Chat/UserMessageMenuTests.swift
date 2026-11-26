import Foundation
import HermesChat
import Testing
@testable import Hermes

/// The hold menu of the user's own message, per delivery state (a tap does nothing; the long press lifts the bubble).
@MainActor
@Suite("User message hold menu")
struct UserMessageMenuTests {
    private func actions(_ delivery: UserMessage.Delivery, canRewind: Bool) -> [UserMessageMenu.Entry] {
        UserMessageMenu.entries(for: UserMessage(id: "u", text: "go", delivery: delivery), canRewind: canRewind)
    }

    @Test func aDeliveredMessageOffersCopyEditAndShare() {
        let entries = actions(.sent, canRewind: true)
        #expect(entries.map(\.action) == [.copy, .edit, .share])
        #expect(entries.allSatisfy { $0.isEnabled })
    }

    @Test func editIsDimmedWhileTheChatIsBusy() {
        let entries = actions(.sent, canRewind: false)
        #expect(entries.map(\.action) == [.copy, .edit, .share])
        #expect(entries.first { $0.action == .edit }?.isEnabled == false)
    }

    @Test func aFailedSendOffersRetryAndNoEdit() {
        let entries = actions(.failed("boom"), canRewind: true)
        #expect(entries.map(\.action) == [.copy, .retry, .edit, .share])
        #expect(entries.first { $0.action == .edit }?.isEnabled == false)
        #expect(entries.first { $0.action == .retry }?.isEnabled == true)
    }

    @Test func aSendingMessageHasNoRetryAndNoEdit() {
        let entries = actions(.sending, canRewind: true)
        #expect(entries.map(\.action) == [.copy, .edit, .share])
        #expect(entries.first { $0.action == .edit }?.isEnabled == false)
    }

    @Test func aWaitingMessageIsUnsentLikeASendingOne() {
        let entries = actions(.waiting, canRewind: true)
        #expect(entries.map(\.action) == [.copy, .edit, .share])
        #expect(entries.first { $0.action == .edit }?.isEnabled == false, "the server does not have it: nothing to rewind to")
    }

    @Test(arguments: [UserMessage.Delivery.queued, .steering, .steered])
    func queuedAndSteeredMessagesOfferTheDeliveredActions(_ delivery: UserMessage.Delivery) {
        #expect(actions(delivery, canRewind: true).map(\.action) == [.copy, .edit, .share])
        #expect(actions(delivery, canRewind: true).first { $0.action == .edit }?.isEnabled == true)
        #expect(actions(delivery, canRewind: false).first { $0.action == .edit }?.isEnabled == false)
    }
}
