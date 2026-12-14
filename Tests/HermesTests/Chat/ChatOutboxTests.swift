import Foundation
import HermesChat
import HermesCore
import Testing

@testable import Hermes

/// What is sent while the socket is down: it waits ("Waiting to send"), is not a turn that runs, goes out once and in order
/// when the socket is back, and is never sent twice.
@MainActor
@Suite("Chat outbox")
struct ChatOutboxTests {
    private func offline(history: [RawMessage] = Fixture.history()) -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: history, cached: history)
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        return harness
    }

    private func submits(_ harness: ChatHarness) -> [String] {
        harness.gateway.calls.filter { $0.hasPrefix("submit(") }
    }

    private func send(_ text: String, on harness: ChatHarness) {
        harness.model.composer.draft = text
        harness.model.send()
    }

    @Test("a message sent while the socket is down waits, is not working, and goes out once when the socket is back")
    func waitsThenGoesOutOnce() async {
        let harness = offline()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.isReconnecting })

        send("are you there", on: harness)
        #expect(harness.model.transcript.lastUser?.delivery == .waiting)
        #expect(!harness.model.isRunning)
        #expect(!harness.model.showsStatusLine, "a message waiting for the network is not the agent working")
        #expect(harness.model.composer.primaryAction != .stop)
        #expect(harness.model.composer.draft.isEmpty, "it left the composer: it is the transcript's now")
        try? await Task.sleep(for: .milliseconds(60))
        #expect(submits(harness).isEmpty, "nothing is sent into a dead connection")

        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        #expect(submits(harness) == ["submit(rt-s1,are you there)"])
        #expect(harness.model.outbox.isEmpty)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(submits(harness).count == 1, "once, however many states follow")
    }

    @Test("messages sent while offline go out in the order they were sent")
    func goOutInOrder() async {
        let harness = offline()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.isReconnecting })

        send("one", on: harness)
        send("two", on: harness)
        send("three", on: harness)
        #expect(harness.model.transcript.userTexts.suffix(3) == ["one", "two", "three"])

        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { submits(harness).count == 3 })
        #expect(submits(harness) == ["submit(rt-s1,one)", "submit(rt-s1,two)", "submit(rt-s1,three)"])
    }

    @Test("a stored message with the same text does not swallow the one that waits")
    func sameTextInTheHistoryIsNotIt() async {
        let again = RawMessage(rowID: 3, role: .user, content: "again", timestamp: Date())
        let history = Fixture.history() + [again, RawMessage(rowID: 4, role: .assistant, content: "ok", timestamp: Date())]
        let harness = offline(history: history)
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.isReconnecting })

        send("again", on: harness)
        harness.gateway.setConnectionState(.connected)

        #expect(await eventually { submits(harness) == ["submit(rt-s1,again)"] })
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        #expect(harness.model.transcript.userTexts.filter { $0 == "again" }.count == 2, "the stored one and the new one")
    }

    @Test("a refused socket holds messages too, until it is open again")
    func refusedSocketHolds() async {
        let harness = offline()
        harness.gateway.setConnectionState(.failed(reason: "The server refused the connection."))
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.holdsSendsBack })

        send("hello", on: harness)
        #expect(harness.model.transcript.lastUser?.delivery == .waiting)
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { submits(harness) == ["submit(rt-s1,hello)"] })
    }

    @Test("a socket that is only connecting is not down: the message goes out as it always did")
    func connectingIsNotDown() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.setConnectionState(.connecting)
        harness.begin()
        defer { harness.stop() }
        send("hi", on: harness)
        #expect(harness.model.transcript.lastUser?.delivery == .sending)
        #expect(harness.model.outbox.isEmpty)
    }

    @Test("a message the history already holds is not sent again, and a message taken out of the transcript is not sent at all")
    func flushSkipsWhatIsGone() async {
        let harness = offline()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.isReconnecting })
        send("gone", on: harness)
        let id = harness.model.outbox[0]
        harness.model.updateTranscript { $0.removeItem(id: id) }

        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.outbox.isEmpty })
        try? await Task.sleep(for: .milliseconds(60))
        #expect(submits(harness).isEmpty)
    }

    @Test("closing the screen puts what still waits back into the draft")
    func closingRestoresTheDraft() async {
        let harness = offline()
        harness.begin()
        #expect(await eventually { harness.model.isReconnecting })
        send("not yet", on: harness)
        send("nor this", on: harness)
        harness.stop()
        #expect(await eventually { harness.model.composer.draft == "not yet\n\nnor this" })
        #expect(harness.model.outbox.isEmpty)
        #expect(submits(harness).isEmpty, "never sent behind the user's back")
    }

    // MARK: Never twice

    @Test("a submit that ended without an answer is not sent again when the server has it")
    func retryAsksTheStoredTailFirst() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.update { $0.submitResult = .failure(GatewayError.closed(code: nil)) }
        await harness.start()
        defer { harness.stop() }

        send("hello", on: harness)
        #expect(await eventually { if case .failed? = harness.model.transcript.lastUser?.delivery { true } else { false } })
        let id = harness.model.transcript.lastUser?.id ?? ""
        #expect(submits(harness) == ["submit(rt-s1,hello)"])

        // The server had it all along.
        let stored = RawMessage(rowID: 7, role: .user, content: "hello", timestamp: Date())
        harness.dashboard.update { $0.recentMessagesResult = .success(Fixture.history() + [stored]) }
        harness.model.retry(messageID: id)

        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        #expect(submits(harness).count == 1, "the message is stored once")
        #expect(harness.model.controls.books.userRowIDs[id] == 7)
    }

    @Test("a submit that ended without an answer is sent again when the server does not have it")
    func retrySendsWhenTheServerDoesNotHaveIt() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.update { $0.submitResult = .failure(GatewayError.timeout(method: "prompt.submit")) }
        await harness.start()
        defer { harness.stop() }

        send("hello", on: harness)
        #expect(await eventually { if case .failed? = harness.model.transcript.lastUser?.delivery { true } else { false } })
        let id = harness.model.transcript.lastUser?.id ?? ""

        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 9)) }
        harness.model.retry(messageID: id)
        #expect(await eventually { submits(harness).count == 2 })
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
    }

    @Test("every attempt to send one message carries its submission id, and the next message has another")
    func resendKeepsTheSubmissionID() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.update { $0.submitResult = .failure(GatewayError.timeout(method: "prompt.submit")) }
        await harness.start()
        defer { harness.stop() }

        send("hello", on: harness)
        #expect(await eventually { if case .failed? = harness.model.transcript.lastUser?.delivery { true } else { false } })
        let id = harness.model.transcript.lastUser?.id ?? ""
        harness.model.retry(messageID: id)
        #expect(await eventually { submits(harness).count == 2 })
        #expect(await eventually { if case .failed? = harness.model.transcript.lastUser?.delivery { true } else { false } })

        let ids = harness.gateway.state.withLock { $0.submitIDs }
        #expect(ids.count == 2)
        #expect(ids[0] == ids[1] && ids[0].isEmpty == false, "the same message, the same id")

        // Another message is its own turn: it never inherits the id of an uncertain send.
        send("next", on: harness)
        #expect(await eventually { harness.gateway.state.withLock { $0.submitIDs.count } == 3 })
        #expect(harness.gateway.state.withLock { $0.submitIDs[2] } != ids[0])
    }

    @Test("the server's receipt of an admission it already held is a delivered message, not a failure")
    func duplicateReceiptIsDelivery() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.update { $0.submitResult = .failure(GatewayError.timeout(method: "prompt.submit")) }
        await harness.start()
        defer { harness.stop() }

        send("hello", on: harness)
        #expect(await eventually { if case .failed? = harness.model.transcript.lastUser?.delivery { true } else { false } })
        let id = harness.model.transcript.lastUser?.id ?? ""

        // The first attempt had queued it; the answer to the same id is that admission's receipt: no row id, status queued.
        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .queued, userRowID: nil)) }
        harness.model.retry(messageID: id)
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .queued })
        #expect(harness.model.outbox.isEmpty)
        #expect(harness.model.composer.draft.isEmpty, "the words are not put back for a second send")
    }

    @Test("a message the server refused is sent again without asking, and one that never left is not looked up either")
    func refusalsAreNotAmbiguous() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.update { $0.submitResult = .failure(GatewayError.rpc(code: 4009, message: "busy")) }
        await harness.start()
        defer { harness.stop() }

        send("hello", on: harness)
        #expect(await eventually { if case .failed? = harness.model.transcript.lastUser?.delivery { true } else { false } })
        let id = harness.model.transcript.lastUser?.id ?? ""
        let reads = harness.dashboard.calls.filter { $0.hasPrefix("recentMessages") }.count
        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 9)) }
        harness.model.retry(messageID: id)
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        #expect(harness.dashboard.calls.filter { $0.hasPrefix("recentMessages") }.count == reads)
    }

    @Test("Retry while the socket is still down waits for it, then goes out once")
    func retryWhileOfflineWaits() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        harness.gateway.update { $0.submitResult = .failure(GatewayError.rpc(code: 4009, message: "busy")) }
        await harness.start()
        defer { harness.stop() }
        send("hello", on: harness)
        #expect(await eventually { if case .failed? = harness.model.transcript.lastUser?.delivery { true } else { false } })
        let id = harness.model.transcript.lastUser?.id ?? ""

        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        #expect(await eventually { harness.model.holdsSendsBack })
        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 9)) }
        harness.model.retry(messageID: id)
        #expect(harness.model.transcript.lastUser?.delivery == .waiting)
        #expect(submits(harness).count == 1)

        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { submits(harness).count == 2 })
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
    }

    // MARK: Provider wait

    @Test("the gateway's retry notice shows on the status line, also under a reply that is half written")
    func providerWaitShowsUnderTheReply() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "Landscape check", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.isRunning })
        #expect(await eventually { !harness.model.showsStatusLine }, "a streaming reply has no status line of its own")

        harness.emit(.thinkingStatus(text: "⏳ waiting on provider — retrying in 3s (attempt 1/3)"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.showsStatusLine })
        #expect(harness.model.statusLabel == "⏳ waiting on provider — retrying in 3s (attempt 1/3)")

        // The gateway rewrites its notice between retries: what the reader sees stays.
        harness.emit(.thinkingStatus(text: ""), runtimeID: "rt-s1")
        harness.emit(.thinkingStatus(text: "(◔_◔) mulling..."), runtimeID: "rt-s1")
        try? await Task.sleep(for: .milliseconds(80))
        #expect(harness.model.showsStatusLine)
        #expect(harness.model.statusLabel.contains("waiting on provider"))

        harness.emit(.messageDelta(text: " more", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { !harness.model.showsStatusLine }, "the provider answered: the reply is the progress")
    }
}
