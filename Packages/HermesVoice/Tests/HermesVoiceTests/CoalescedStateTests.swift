import Testing

@testable import HermesVoice

struct CoalescedStateTests {
    @Test func manyChangesBetweenTwoReadsCostOneWakeUpAndTheNewestValueWins() async {
        let state = CoalescedState(0)
        for value in 1...100 { state.update { $0 = value } }
        state.finish()
        var wakeups = 0
        for await _ in state.wakeups { wakeups += 1 }
        #expect(wakeups == 1)
        #expect(state.snapshot() == 100)
    }

    @Test func aChangeAfterTheReaderCaughtUpWakesItAgain() async {
        let state = CoalescedState(0)
        var wakeups = state.wakeups.makeAsyncIterator()
        state.update { $0 = 1 }
        #expect(await wakeups.next() != nil)
        #expect(state.snapshot() == 1)
        state.update { $0 += 1 }
        state.update { $0 += 1 }
        #expect(await wakeups.next() != nil)
        #expect(state.snapshot() == 3)
    }

    @Test func finishingEndsTheWakeUps() async {
        let state = CoalescedState(0)
        state.finish()
        var wakeups = state.wakeups.makeAsyncIterator()
        #expect(await wakeups.next() == nil)
    }
}
