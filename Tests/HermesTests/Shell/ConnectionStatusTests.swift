import HermesCore
import Testing
@testable import Hermes

/// The connection status in the navigation bar: nothing inside the grace delay, then a short text.
@MainActor
struct ConnectionStatusTests {
    private func make() -> (ConnectionStatus, ManualSleeper) {
        let sleeper = ManualSleeper()
        return (ConnectionStatus(grace: .milliseconds(900), sleep: sleeper.sleep), sleeper)
    }

    @Test func aConnectThatFinishesInsideTheGraceDelayNeverShowsAnything() async {
        let (status, sleeper) = make()
        status.update(.connecting)
        #expect(status.display == nil)
        #expect(await eventually { sleeper.pendingCount == 1 })
        #expect(sleeper.requestedDurations.last == .milliseconds(900))
        status.update(.connected)
        // Connecting cancels the grace timer: its sleeper is gone before anything could release it.
        #expect(await eventually { sleeper.pendingCount == 0 })
        sleeper.releaseAll()
        await drainMainActor()
        #expect(status.display == nil)
    }

    @Test func aConnectionThatStaysDownShowsConnectingAfterTheGraceDelay() async {
        let (status, sleeper) = make()
        status.update(.reconnecting(attempt: 1, retryIn: 1))
        #expect(await eventually { sleeper.pendingCount == 1 })
        sleeper.releaseAll()
        #expect(await eventually { status.display == .connecting })
        #expect(status.display?.text == "Connecting…")
        status.update(.connected)
        #expect(status.display == nil, "recovering hides it at once")
    }

    @Test func offlineAndFailedStatesHaveTheirOwnWordsAndChangeAtOnceOnceShown() async {
        let (status, sleeper) = make()
        status.update(.disconnected)
        #expect(await eventually { sleeper.pendingCount == 1 })
        sleeper.releaseAll()
        #expect(await eventually { status.display == .waitingForNetwork })
        #expect(status.display?.text == "Waiting for network")
        status.update(.connecting)
        #expect(status.display == .connecting)
    }
}
