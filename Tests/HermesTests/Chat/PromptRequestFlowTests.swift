import HermesChat
import HermesCore
import Testing

@testable import Hermes

/// The chat screen's side of the prompt kinds beyond approval and clarify: the card appears, the answer reaches the gateway
/// with the exact payload, and what stays in the transcript never holds what the user typed.
@MainActor
struct PromptRequestFlowTests {
    private func harness(open: [ServerRequest] = []) -> ChatHarness {
        ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeOpenRequests = open }
        }
    }

    private func notes(_ harness: ChatHarness) -> [String] {
        harness.model.rows.compactMap { row -> String? in
            if case let .answered(note) = row { note.text } else { nil }
        }
    }

    private func input(_ id: String = "srq-s", _ kind: InputRequest.Kind = .secret, command: String? = nil) -> InputRequest {
        InputRequest(
            id: id, sessionID: "rt-s1", kind: kind, method: kind == .sudo ? "sudo" : "secret", envVar: "OPENAI_API_KEY",
            prompt: "Paste the key", command: command
        )
    }

    private func operation(seq: Int = 1, state: ConnectionTargetState = .pending, settled: Bool = false) -> ConnectionRequest {
        ConnectionRequest(
            opID: "op-1", sessionID: "rt-s1", seq: seq, toolCallID: "call_9",
            targets: [ConnectionTarget(name: "audit-mcp", kind: "mcp", action: "enable", state: state)], isSettled: settled
        )
    }

    // MARK: Inputs

    @Test("a secret or sudo value goes out as the answer; the note says Sent and the value is nowhere in the screen's state")
    func inputValueOnlyTravelsInTheReply() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let sudo = input("srq-p", .sudo, command: "sudo apt-get install jq")
        harness.gateway.request(.input(sudo))
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-p"] })
        #expect(harness.model.rows.contains { if case .request = $0 { true } else { false } })

        harness.model.answer(sudo, value: "hunter2-s3cret")
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })

        #expect(harness.gateway.state.withLock { $0.inputAnswers.map { "\($0.id):\($0.value)" } } == ["srq-p:hunter2-s3cret"])
        #expect(notes(harness) == ["Sent"])
        #expect(!String(describing: harness.model.rows).contains("hunter2-s3cret"))
        #expect(!harness.gateway.calls.joined().contains("hunter2-s3cret"))
        #expect(harness.model.errorMessage == nil)
    }

    @Test("an empty value skips: the answer is empty and the note says Skipped")
    func inputSkip() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let secret = input()
        harness.gateway.request(.input(secret))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 1 })

        harness.model.answer(secret, value: "")
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
        #expect(harness.gateway.state.withLock { $0.inputAnswers.map(\.value) } == [""])
        #expect(notes(harness) == ["Skipped"])
    }

    @Test("a failed answer keeps the card, reports the error and lets the user try again; a double tap sends once")
    func failedInputAnswerKeepsTheCard() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let secret = input()
        harness.gateway.request(.input(secret))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 1 })

        harness.gateway.update { $0.answerError = GatewayError.notConnected }
        harness.model.answer(secret, value: "k1")
        harness.model.answer(secret, value: "k1")
        #expect(await eventually { harness.model.errorMessage != nil })
        #expect(harness.gateway.calls.filter { $0 == "input(srq-s)" }.count == 1)
        #expect(harness.model.transcript.pendingRequests.count == 1)
        #expect(notes(harness).isEmpty)

        harness.gateway.update { $0.answerError = nil }
        harness.model.answer(secret, value: "k2")
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
        #expect(harness.gateway.state.withLock { $0.inputAnswers.map(\.value) } == ["k2"])
    }

    @Test("an input of another session is ignored, and the server's cancel drops the card")
    func inputScoping() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        var other = input("srq-other")
        other.sessionID = "rt-elsewhere"
        harness.gateway.request(.input(other))
        harness.gateway.request(.input(input("srq-mine")))
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-mine"] })

        harness.emit(.requestCancelled(requestID: "srq-mine"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
    }

    // MARK: Connection card

    @Test("the connection card: an answer keeps it, newer frames move its rows, the settlement leaves a one-line note")
    func connectionFlow() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        harness.gateway.request(.connection(operation()))
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["op-1"] })

        harness.model.answer(operation(), with: .approve("audit-mcp"))
        #expect(await eventually { !harness.gateway.state.withLock { $0.connectionAnswers }.isEmpty })
        let sent = harness.gateway.state.withLock { $0.connectionAnswers }
        #expect(sent.first?.id == "op-1" && sent.first?.answer == .approve("audit-mcp"))
        #expect(harness.model.transcript.pendingRequests.count == 1, "the server's frame removes the card, not the answer")
        #expect(notes(harness).isEmpty)

        harness.gateway.request(.connection(operation(seq: 2, state: .initiated)))
        #expect(await eventually {
            if case let .connection(open)? = harness.model.transcript.pendingRequests.first { open.seq == 2 } else { false }
        })
        #expect(harness.model.transcript.pendingRequests.count == 1)

        harness.gateway.request(.connection(operation(seq: 3, state: .connected, settled: true)))
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
        #expect(notes(harness) == ["Enabled audit-mcp"])
    }

    @Test("Not now and Continue send the skip and the finish answers")
    func connectionSkipAndFinish() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        harness.gateway.request(.connection(operation()))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 1 })

        harness.model.answer(operation(), with: .skip("audit-mcp"))
        harness.model.answer(operation(), with: .finish)
        #expect(await eventually { harness.gateway.state.withLock { $0.connectionAnswers.count } == 2 })
        let answers = harness.gateway.state.withLock { $0.connectionAnswers.map(\.answer) }
        #expect(answers.contains(.skip("audit-mcp")) && answers.contains(.finish))
    }

    @Test("a failed connection answer is reported and the card stays")
    func failedConnectionAnswer() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        harness.gateway.request(.connection(operation()))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 1 })
        harness.gateway.update { $0.answerError = GatewayError.notConnected }
        harness.model.answer(operation(), with: .approve("audit-mcp"))
        #expect(await eventually { harness.model.errorMessage != nil })
        #expect(harness.model.transcript.pendingRequests.count == 1)
    }

    @Test("a resume that reports pending_connection and an open secret shows both cards and marks the chat as waiting")
    func resumeRestoresCards() async {
        let harness = harness(open: [.connection(operation()), .input(input())])
        await harness.start()
        defer { harness.stop() }
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 2 })
        #expect(harness.context.awaitingInput.isAwaiting("s1"))
    }

    // MARK: Generic card

    @Test("an unknown request is answered in words or skipped; the notes say Answered and Skipped")
    func otherFlow() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let first = OtherRequest(id: "srq-o1", sessionID: "rt-s1", method: "mcp.future_consent", kind: .unknown, text: "Allow it?")
        let second = OtherRequest(id: "srq-o2", sessionID: "rt-s1", method: "theme.pick", kind: .themePick)
        harness.gateway.request(.other(first))
        harness.gateway.request(.other(second))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 2 })

        harness.model.answer(first, value: "yes")
        harness.model.answer(second, value: nil)
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
        let answers = harness.gateway.state.withLock { $0.otherAnswers.map { "\($0.id):\($0.value ?? "nil")" } }
        #expect(Set(answers) == ["srq-o1:yes", "srq-o2:nil"])
        #expect(Set(notes(harness)) == ["Answered", "Skipped"])
    }
}
