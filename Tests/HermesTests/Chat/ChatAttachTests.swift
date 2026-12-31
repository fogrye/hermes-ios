import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// Everything that happens while the chat is still attaching (session.resume + history fetch in flight).
@MainActor
@Suite("ChatViewModel attach")
struct ChatAttachTests {
    /// A harness whose `session.resume` waits for the returned gate.
    private func gatedResume(
        target: ChatTarget = .session(Fixture.summary()),
        history: [RawMessage] = Fixture.history(),
        openRequests: [ServerRequest] = []
    ) -> (harness: ChatHarness, resume: AsyncGate) {
        let gate = AsyncGate()
        let harness = ChatHarness(target: target, history: history) { _, gateway in
            gateway.update {
                $0.resumeGate = gate
                $0.resumeOpenRequests = openRequests
                // A row id the fixture history does not use (it holds rows 1 and 2).
                $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 99))
            }
        }
        return (harness, gate)
    }

    @Test("events that arrive before the resume response is adopted are replayed, not dropped")
    func eventsDuringResumeAreReplayed() async {
        let (harness, resume) = gatedResume()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })

        // The server already streams for runtime "rt-s1" while session.resume is still in flight.
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "early words", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "not mine", segment: 0, turnID: "t"), runtimeID: "rt-other")
        // All three were consumed and are waiting (the foreign one is only filtered once the runtime id is known).
        #expect(await eventually { harness.model.attachBuffer.events.count == 3 })
        #expect(harness.model.transcript.items.isEmpty, "nothing applies before the transcript is loaded")

        resume.open()
        #expect(await eventually { harness.model.transcript.assistantTexts.contains("early words") })
        #expect(harness.model.isRunning)
        #expect(harness.model.transcript.userTexts == ["List two fruits"], "history is still there")
        #expect(!harness.model.transcript.assistantTexts.contains("not mine"))
        #expect(harness.model.attachBuffer.events.isEmpty)
    }

    @Test("a turn that finished while the history was loading is not replayed on top of the history that already holds it")
    func finishedTurnIsNotDuplicated() async {
        let (harness, resume) = gatedResume()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })

        // History row 2 is "Apple and pear."; the same turn's events were buffered while it was fetched.
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "Apple and pear.", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        harness.emit(
            .messageComplete(MessageCompletion(text: "Apple and pear.", status: .complete, finalAssistantRowID: 2)), runtimeID: "rt-s1"
        )
        harness.emit(.sessionTitle(storedSessionID: "s1", title: "Fruit"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.attachBuffer.events.count == 4 })

        resume.open()
        #expect(await eventually { harness.model.phase == .ready && harness.model.attachBuffer.events.isEmpty })
        #expect(await eventually { harness.model.title == "Fruit" }, "events that are not turn content still apply")
        #expect(harness.model.transcript.assistantTexts == ["Apple and pear."])
        #expect(!harness.model.isRunning)
    }

    @Test("a message sent while the history is still loading stays on screen, is delivered, and the session resumes once")
    func sendDuringInitialLoad() async {
        let (harness, resume) = gatedResume()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })

        harness.model.composer.draft = "hello while loading"
        harness.model.send()
        #expect(harness.model.transcript.userTexts == ["hello while loading"], "the bubble shows at once")

        resume.open()
        #expect(await harness.waitForCall("submit("))
        #expect(await eventually { harness.model.phase == .ready && harness.model.lastUserDelivery == .sent })

        #expect(harness.gateway.calls.filter { $0.hasPrefix("resume(") }.count == 1, "attach and send share one resume")
        #expect(harness.model.transcript.userTexts == ["List two fruits", "hello while loading"])
        #expect(harness.sendCalls.last == "submit(rt-s1,hello while loading)")
        #expect(harness.model.composer.draft.isEmpty)
    }

    @Test("a message submitted while the history loads survives a history fetch that predates it")
    func sendDuringHistoryFetch() async {
        let messages = AsyncGate()
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { dashboard, gateway in
            dashboard.update { $0.messagesGate = messages }
            gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 99)) }
        }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { messages.waiterCount == 1 })

        // The session is attached (the runtime exists), the history fetch is in flight and does not contain the message.
        harness.model.composer.draft = "sent in the gap"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(await eventually { harness.model.lastUserDelivery == .sent })

        messages.open()
        #expect(await eventually { harness.model.phase == .ready })
        #expect(harness.model.transcript.userTexts == ["List two fruits", "sent in the gap"])
        #expect(harness.model.lastUserDelivery == .sent)
        #expect(harness.model.isRunning, "the submitted turn is running even though the resume reported idle")
    }

    @Test("a failed send while loading keeps the message, shows it as not delivered and restores the draft")
    func failedSendDuringLoad() async {
        let (harness, resume) = gatedResume()
        harness.gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })

        harness.model.composer.draft = "will fail"
        harness.model.send()
        resume.open()

        #expect(await eventually { harness.model.lastUserDelivery == .failed("Not connected to Hermes.") })
        #expect(await eventually { harness.model.phase == .ready })
        #expect(harness.model.lastUserDelivery == .failed("Not connected to Hermes."))
        #expect(harness.model.composer.draft.isEmpty, "the row holds it")
    }

    @Test("a send shows the status line in the same update as the message; the server's turn takes it over in place")
    func sendShowsStatusAtOnce() async {
        let (harness, resume) = gatedResume()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })
        #expect(!harness.model.showsStatusLine, "an idle chat shows none")

        harness.model.composer.draft = "hello"
        harness.model.send()
        #expect(harness.model.transcript.userTexts == ["hello"])
        #expect(harness.model.showsStatusLine, "the message and the line arrive together")
        #expect(harness.model.statusLabel == StatusLabel.thinking)
        #expect(harness.model.statusStartedAt != nil, "the timer is there from the first frame")
        func statusIDs() -> [String] {
            TranscriptCellItem.items(
                entries: harness.model.entries, presentation: harness.model.presentation, answeringIDs: harness.model.answeringRequestIDs,
                retryID: nil, canRewind: false,
                status: harness.model.showsStatusLine
                    ? TranscriptStatus(text: harness.model.statusLabel, startedAt: harness.model.statusStartedAt, indicator: .off) : nil
            ).map(\.id).filter { $0 == TranscriptCellItem.statusID }
        }
        #expect(statusIDs() == [TranscriptCellItem.statusID])

        resume.open()
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        #expect(harness.model.showsStatusLine, "it stays through the acknowledgement")
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.isRunning })
        #expect(harness.model.showsStatusLine)
        #expect(statusIDs() == [TranscriptCellItem.statusID], "same row identity before and after the server's turn")
    }

    @Test("a failed send takes the optimistic status line away with the failure handling")
    func failedSendRemovesStatus() async {
        let (harness, resume) = gatedResume()
        harness.gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })

        harness.model.composer.draft = "will fail"
        harness.model.send()
        #expect(harness.model.showsStatusLine)
        resume.open()
        #expect(await eventually { harness.model.lastUserDelivery == .failed("Not connected to Hermes.") })
        #expect(!harness.model.showsStatusLine)
        #expect(harness.model.statusStartedAt == nil)
    }

    @Test("approval and clarify requests that arrive before or during the attach are kept")
    func requestsDuringAttachSurvive() async {
        let open = ServerRequest.approval(Fixture.approval(id: "srq-open", session: "rt-s1"))
        let (harness, resume) = gatedResume(openRequests: [open])
        let history = AsyncGate()
        harness.dashboard.update { $0.messagesGate = history }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })

        // Before the runtime id is known…
        harness.gateway.request(.approval(Fixture.approval(id: "srq-early", session: "rt-s1")))
        #expect(await eventually { harness.model.attachBuffer.requests.count == 1 })
        resume.open()

        // …and while the history is being fetched (after the resume snapshot was applied).
        #expect(await eventually { history.waiterCount == 1 })
        harness.gateway.request(.approval(Fixture.approval(id: "srq-late", session: "rt-s1")))
        harness.gateway.request(.approval(Fixture.approval(id: "srq-other-session", session: "rt-other")))
        #expect(await eventually { harness.model.attachBuffer.requests.count == 3 })
        history.open()

        #expect(await eventually { harness.model.phase == .ready && harness.model.attachBuffer.requests.isEmpty })
        #expect(harness.model.transcript.pendingRequests.map(\.id) == ["srq-open", "srq-early", "srq-late"])
    }

    @Test("a request withdrawn while it is still held never shows")
    func withdrawnHeldRequestIsDropped() async {
        let (harness, resume) = gatedResume()
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { resume.waiterCount == 1 })

        harness.gateway.request(.approval(Fixture.approval(id: "srq-gone", session: "rt-s1")))
        #expect(await eventually { harness.model.attachBuffer.requests.count == 1 })
        harness.emit(.requestCancelled(requestID: "srq-gone"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.attachBuffer.requests.isEmpty })

        resume.open()
        #expect(await eventually { harness.model.phase == .ready })
        #expect(harness.model.transcript.pendingRequests.isEmpty)
    }

    @Test("a resumed idle session never shows a spinner for a dangling tool call")
    func idleResumeSettlesRunningTools() async {
        let dangling = RawMessage(
            rowID: 2, role: .assistant, content: "",
            toolCalls: [RawToolCall(id: "call-1", name: "terminal", arguments: "{\"command\":\"sleep 100\"}")],
            timestamp: Date(timeIntervalSince1970: 2)
        )
        let harness = ChatHarness(
            target: .session(Fixture.summary()),
            history: [RawMessage(rowID: 1, role: .user, content: "go", timestamp: Date(timeIntervalSince1970: 1)), dangling]
        )
        await harness.start()
        defer { harness.stop() }

        #expect(!harness.model.isRunning)
        let running = harness.model.transcript.items.contains { item in
            if case let .tool(tool) = item { tool.status == .running } else { false }
        }
        #expect(!running)
    }

    @Test("after a (re)attach the server's open requests replace the local cards")
    func openRequestsReplaceLocalCards() async {
        let open = ServerRequest.approval(Fixture.approval(id: "srq-open", session: "rt-s1"))
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeOpenRequests = [open] }
        }
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.transcript.pendingRequests.map(\.id) == ["srq-open"])

        // A card the server no longer waits for disappears on the next attach.
        harness.gateway.request(.approval(Fixture.approval(id: "srq-stale", session: "rt-s1")))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 2 })
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-open"] })
    }

    @Test("a socket the probe dropped goes connecting, connected with no reconnecting between, and attaches again")
    func probeDroppedSocketAttachesAgain() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = true }
        }
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.isRunning)

        // The server restarted meanwhile: its new gateway has no turn in this session. (`GatewayClient.reconnectNow()` closes a
        // silent socket and opens another at once: `connected`, `connecting`, `connected`, see `GatewayClientReconnectTests`.)
        harness.gateway.update { $0.resumeRunning = false }
        let before = harness.gateway.calls.filter { $0.hasPrefix("resume(") }.count
        harness.gateway.setConnectionState(.connecting)
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { !harness.model.isRunning })
        #expect(harness.gateway.calls.filter { $0.hasPrefix("resume(") }.count == before + 1)
        #expect(harness.model.composer.primaryAction != .stop)
    }

    @Test("approval.cancelled names the approval queue's id, and an empty list withdraws every approval")
    func approvalCancelledByQueueID() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        func approval(_ id: String, queueID: String) -> ServerRequest {
            .approval(ApprovalRequest(
                id: id, sessionID: "rt-s1", command: "ls", description: "d", choices: [.once, .deny], toolName: nil,
                approvalRequestID: queueID
            ))
        }
        harness.gateway.request(approval("srq-a", queueID: "q-a"))
        harness.gateway.request(approval("srq-b", queueID: "q-b"))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 2 })

        harness.emit(.approvalCancelled(requestIDs: ["q-a"]), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-b"] })

        harness.emit(.approvalCancelled(requestIDs: []), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
    }

    @Test("held events of a turn that is already persisted are dropped; later ones and non-turn events stay")
    func droppingPersistedTurns() {
        func event(_ kind: GatewayEvent.Kind) -> GatewayEvent { GatewayEvent(sessionID: "rt", kind: kind) }
        let done = MessageCompletion(text: "a", status: .complete, finalAssistantRowID: 2)
        let events = [
            event(.messageStart(turnID: "t1")),
            event(.messageDelta(text: "a", segment: 0, turnID: "t1")),
            event(.sessionTitle(storedSessionID: nil, title: "T")),
            event(.messageComplete(done)),
            event(.messageStart(turnID: "t2")),
            event(.messageDelta(text: "b", segment: 0, turnID: "t2")),
        ]
        let kept = AttachBuffer.droppingPersistedTurns(events, persistedIDs: ["row-2"])
        #expect(kept == [events[2], events[4], events[5]])
        #expect(AttachBuffer.droppingPersistedTurns(events, persistedIDs: ["row-9"]) == events, "an unknown row id drops nothing")
        #expect(AttachBuffer.droppingPersistedTurns(events, persistedIDs: []) == events)
    }
}

extension ChatViewModel {
    /// Delivery state of the newest user message.
    var lastUserDelivery: UserMessage.Delivery? { transcript.lastUser?.delivery }
}
