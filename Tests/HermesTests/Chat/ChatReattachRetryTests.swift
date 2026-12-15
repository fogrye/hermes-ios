import Foundation
import HermesChat
import HermesCore
import Testing

@testable import Hermes

/// An attach that fails on a socket that stays up (the resume times out while a restarted server is still starting): until one
/// succeeds the chat has no runtime, drops the session's events and keeps showing what it showed when the socket dropped.
@MainActor
@Suite("Chat re-attach retry")
struct ChatReattachRetryTests {
    /// A chat that shows a turn running when `running`, whose retry pauses (seconds in the app) wait for the returned gate.
    private func chat(running: Bool) -> (harness: ChatHarness, pause: AsyncGate) {
        let pause = AsyncGate()
        let harness = ChatHarness(
            target: .session(Fixture.summary()), history: Fixture.history(),
            configure: { _, gateway in gateway.update { $0.resumeRunning = running } },
            sleep: { _ in await pause.wait() }
        )
        return (harness, pause)
    }

    private func resumes(_ harness: ChatHarness) -> Int {
        harness.gateway.calls.filter { $0.hasPrefix("resume(") }.count
    }

    /// The socket drops and comes back while the server's `session.resume` times out.
    private func reconnectWithAFailingResume(_ harness: ChatHarness) async {
        harness.gateway.update { $0.resumeError = GatewayError.timeout(method: "session.resume") }
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.errorMessage == "Hermes didn't respond in time." })
    }

    @Test("a turn that ended while the socket was down ends here too once the failed re-attach is retried")
    func failedReattachIsRetried() async {
        let (harness, pause) = chat(running: true)
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.isRunning)

        // The server's turn is over by the time the socket is back, but the resume that would say so times out.
        harness.gateway.update { $0.resumeRunning = false }
        await reconnectWithAFailingResume(harness)
        #expect(await eventually { pause.waiterCount >= 1 }, "the retry waits out its pause")
        #expect(harness.model.isRunning, "nothing has told the chat yet")
        #expect(harness.model.runtime == nil)

        harness.gateway.update { $0.resumeError = nil }
        pause.open()
        #expect(await eventually { !harness.model.isRunning && harness.model.runtime != nil })
        #expect(harness.model.composer.primaryAction != .stop)
    }

    @Test("retries that fail again stay quiet, stop after the last pause and leave the next connect to attach")
    func failingRetriesStayQuiet() async {
        let (harness, pause) = chat(running: false)
        await harness.start()
        defer { harness.stop() }

        await reconnectWithAFailingResume(harness)
        harness.model.errorMessage = nil  // the toast was shown once
        let before = resumes(harness)
        pause.open()  // every pause is over from now on
        #expect(await eventually { resumes(harness) == before + ChatViewModel.attachRetryDelays.count })
        try? await Task.sleep(for: .milliseconds(60))
        #expect(resumes(harness) == before + ChatViewModel.attachRetryDelays.count, "a bounded number of retries")
        #expect(harness.model.errorMessage == nil, "the failure was announced once")
        #expect(harness.model.needsAttach)
    }

    @Test("a turn that is still running stays running when the retried attach finds it so")
    func retriedAttachKeepsARunningTurn() async {
        let (harness, pause) = chat(running: true)
        await harness.start()
        defer { harness.stop() }

        await reconnectWithAFailingResume(harness)
        harness.gateway.update { $0.resumeError = nil }
        let before = resumes(harness)
        pause.open()
        #expect(await eventually { harness.model.runtime != nil })
        #expect(resumes(harness) == before + 1, "one successful retry, no more")
        #expect(harness.model.isRunning)
    }

    @Test("a new drop of the socket ends the retries; the next connect attaches again")
    func dropEndsTheRetries() async {
        let (harness, pause) = chat(running: false)
        await harness.start()
        defer { harness.stop() }

        await reconnectWithAFailingResume(harness)
        #expect(await eventually { pause.waiterCount >= 1 })
        let before = resumes(harness)

        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        #expect(await eventually { harness.model.isReconnecting })
        pause.open()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(resumes(harness) == before, "the retry gave up with the socket")

        harness.gateway.update { $0.resumeError = nil }
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.runtime != nil })
    }
}
