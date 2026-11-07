import Testing
@testable import Hermes

/// "Forked from X" goes back to X when X is in the stack, instead of pushing a second X on top of the fork.
@MainActor
@Suite("ChatStackLedger")
struct ChatStackLedgerTests {
    private final class Screen {}

    private func stack(_ chats: [String]) -> (ChatStackLedger, [Screen]) {
        let ledger = ChatStackLedger()
        var depth = 0
        ledger.depthOfStack = { depth }
        var screens: [Screen] = []
        for id in chats {
            depth += 1
            let screen = Screen()
            screens.append(screen)
            ledger.register(screen) { id }
        }
        return (ledger, screens)
    }

    @Test("the parent below the fork is found, the fork itself and unknown chats are not")
    func findsTheParent() {
        let (ledger, screens) = stack(["parent", "fork"])
        #expect(ledger.depth(showing: "parent") == 1)
        #expect(ledger.depth(showing: "fork") == nil)
        #expect(ledger.depth(showing: "other") == nil)
        withExtendedLifetime(screens) {}
    }

    @Test("popping back to a screen removes every screen above it")
    func popCount() {
        #expect(ChatStackLedger.popCount(toDepth: 1, from: 3) == 2)
        #expect(ChatStackLedger.popCount(toDepth: 3, from: 3) == 0)
    }

    @Test("a chat that replaced another at the same depth takes its place")
    func replacementTakesTheDepth() {
        let ledger = ChatStackLedger()
        ledger.depthOfStack = { 2 }
        let first = Screen(), second = Screen()
        ledger.register(first) { "a" }
        ledger.register(second) { "b" }
        ledger.depthOfStack = { 3 }
        #expect(ledger.depth(showing: "a") == nil)
        #expect(ledger.depth(showing: "b") == 2)
    }
}
