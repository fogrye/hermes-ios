import Foundation
import Synchronization
import Testing
@testable import HermesVoice

struct VoiceSocketTests {
    private func keepalive(
        pongs: Int,
        onPing: @escaping @Sendable () -> Void,
        dead: AsyncStream<Void>.Continuation
    ) -> VoiceKeepalive {
        let answered = Mutex(pongs)
        return VoiceKeepalive(
            tuning: .standard,
            sleep: streamInstant,
            ping: { pong in
                onPing()
                let shouldAnswer = answered.withLock { remaining -> Bool in
                    guard remaining > 0 else { return false }
                    remaining -= 1
                    return true
                }
                if shouldAnswer { pong() }
            },
            onDead: { dead.yield() }
        )
    }

    @Test func twoUnansweredPingsCloseTheSocket() async {
        let pings = Mutex(0)
        let (deadStream, dead) = AsyncStream<Void>.makeStream()
        let alive = keepalive(pongs: 0, onPing: { pings.withLock { $0 += 1 } }, dead: dead)
        alive.start()
        var iterator = deadStream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(pings.withLock { $0 } == 2)
        alive.stop()
    }

    @Test func anAnsweredPingResetsTheCount() async {
        let pings = Mutex(0)
        let (deadStream, dead) = AsyncStream<Void>.makeStream()
        let alive = keepalive(pongs: 1, onPing: { pings.withLock { $0 += 1 } }, dead: dead)
        alive.start()
        var iterator = deadStream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(pings.withLock { $0 } == 3)
        alive.stop()
    }

    @Test func receivedFramesKeepTheSocketAlive() async {
        let pings = Mutex(0)
        let ticks = Mutex(0)
        let (deadStream, dead) = AsyncStream<Void>.makeStream()
        let holder = Mutex<VoiceKeepalive?>(nil)
        let alive = VoiceKeepalive(
            tuning: .standard,
            sleep: { _ in
                // A frame arrives during every interval for the first five ticks, then the line goes quiet.
                if ticks.withLock({ $0 += 1; return $0 }) <= 5 { holder.withLock { $0 }?.noteActivity() }
            },
            ping: { _ in pings.withLock { $0 += 1 } },
            onDead: { dead.yield() }
        )
        holder.withLock { $0 = alive }
        alive.start()
        var iterator = deadStream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(pings.withLock { $0 } == 2)
        #expect(ticks.withLock { $0 } == 8)
        alive.stop()
    }

    @Test func refusedIsDistinctFromClosed() {
        #expect(VoiceSocketError.refused != VoiceSocketError.closed)
    }
}
