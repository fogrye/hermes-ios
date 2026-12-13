import Foundation
import HermesChat
import HermesCore
import HermesVoice
import Testing

@testable import Hermes

/// The chat side of a voice conversation: what the conversation reads about the chat and how its words enter it.
@MainActor
struct VoiceChatControllerTests {
    private func harness(history: [RawMessage] = Fixture.history()) -> ChatHarness {
        ChatHarness(target: .session(Fixture.summary()), history: history, voice: true)
    }

    private func question(id: String = "srq-c") -> ClarifyRequest {
        ClarifyRequest(
            id: id, sessionID: "rt-s1",
            questions: [ClarifyQuestion(id: "q1", question: "Which?", choices: ["a", "b"], multiSelect: false)]
        )
    }

    private func turns() -> [RawMessage] {
        [
            RawMessage(rowID: 1, role: .user, content: "First question", timestamp: Date(timeIntervalSince1970: 1)),
            RawMessage(rowID: 2, role: .assistant, content: "First answer", timestamp: Date(timeIntervalSince1970: 2)),
            RawMessage(rowID: 3, role: .user, content: "Second question", timestamp: Date(timeIntervalSince1970: 3)),
            RawMessage(rowID: 4, role: .assistant, content: "Second answer", timestamp: Date(timeIntervalSince1970: 4)),
        ]
    }

    @Test("the reply to speak is only the assistant text after the newest user message")
    func replySegmentsAreTheCurrentTurn() async {
        let harness = harness(history: turns())
        await harness.start()
        defer { harness.stop() }
        let voice = harness.model.voice
        #expect(await eventually { !voice.replySegments().isEmpty })
        #expect(voice.replySegments().map(\.text) == ["Second answer"])
        #expect(voice.replySegments().allSatisfy { !$0.isStreaming })
    }

    @Test("a chat that ends on the user's message has nothing to speak yet")
    func noReplyYet() async {
        let history = Array(turns().prefix(3))
        let harness = harness(history: history)
        await harness.start()
        defer { harness.stop() }
        #expect(await eventually { harness.model.transcript.userTexts.count == 2 })
        #expect(harness.model.voice.replySegments().isEmpty)
    }

    @Test("pending input: nothing, one question the user can answer by voice, or a request that needs the screen")
    func pendingInputKinds() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let voice = harness.model.voice
        #expect(voice.pendingInput == .none)

        harness.gateway.request(.clarify(question()))
        #expect(await eventually { voice.pendingInput == .question })

        harness.gateway.request(.approval(Fixture.approval(session: "rt-s1")))
        #expect(await eventually { voice.pendingInput == .approval })
    }

    @Test("a spoken message shows as a user row and goes out as a voice turn")
    func submitShowsRowAndSendsVoiceTurn() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        try await harness.model.voice.submit("what time is it", origin: .voice(interrupted: false))
        #expect(harness.model.transcript.userTexts.last == "what time is it")
        #expect(harness.gateway.calls.contains("submit(rt-s1,what time is it,voice)"))
        #expect(harness.gateway.state.withLock { $0.submitOrigins } == [.voice(interrupted: false)])
    }

    @Test("talking over the previous reply is reported to the server")
    func interruptedVoiceTurn() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        try await harness.model.voice.submit("no, the other one", origin: .voice(interrupted: true))
        #expect(harness.gateway.calls.contains("submit(rt-s1,no, the other one,voice-interrupted)"))
    }

    @Test("a spoken message the server refuses is reported to the conversation, and the row says why")
    func submitFailureThrows() async {
        let harness = harness()
        harness.gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        await harness.start()
        defer { harness.stop() }
        do {
            try await harness.model.voice.submit("hello", origin: .voice(interrupted: false))
            Issue.record("the failed delivery was not reported")
        } catch let error as VoiceSubmitError {
            #expect(!error.reason.isEmpty)
            if case let .failed(reason)? = harness.model.transcript.lastUser?.delivery {
                #expect(reason == error.reason)
            } else {
                Issue.record("the user row is not marked failed")
            }
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test("a single open question is answered by what the user said, not sent as a new message")
    func questionIsAnsweredByVoice() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let request = question()
        harness.gateway.request(.clarify(request))
        #expect(await eventually { harness.model.voice.pendingInput == .question })

        try await harness.model.voice.submit("b", origin: .voice(interrupted: false))
        #expect(await eventually { !harness.gateway.state.withLock { $0.clarifyAnswers }.isEmpty })
        #expect(harness.gateway.state.withLock { $0.clarifyAnswers.first?.answers } == ["q1": "b"])
        #expect(!harness.gateway.calls.contains { $0.hasPrefix("submit(") })
        #expect(harness.model.transcript.userTexts.last != "b")
    }

    @Test("words that cannot be sent wait in the message field, joined by a space")
    func parkAppendsToTheDraft() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        harness.model.voice.park("first part")
        #expect(harness.model.composer.draft == "first part")
        harness.model.voice.park("second part")
        #expect(harness.model.composer.draft == "first part second part")
    }

    @Test("a message still being delivered counts as a running turn, so the next utterance is not sent over it")
    func deliveryInFlightIsARunningTurn() async {
        let harness = harness()
        let gate = AsyncGate()
        harness.gateway.update { $0.submitGate = gate }
        await harness.start()
        defer {
            gate.open()
            harness.stop()
        }
        let voice = harness.model.voice
        #expect(!voice.isTurnRunning)
        Task { try? await voice.submit("hold on", origin: .voice(interrupted: false)) }
        #expect(await eventually { voice.isTurnRunning })
    }

    @Test("interrupting stops the chat's running turn on the server")
    func interruptReachesTheGateway() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        await harness.model.voice.interrupt()
        #expect(harness.gateway.calls.contains("interrupt(rt-s1)"))
    }

    @Test("the voice session ends when the chat leaves the screen")
    func voiceEndsWithTheChat() async throws {
        let harness = harness()
        let rig = try #require(harness.voiceRig)
        rig.service.serveGPTLive(available: true)
        await harness.start()
        let voice = harness.model.voice
        voice.start()
        #expect(await eventually { voice.isActive && rig.coordinator.session?.phase == .listening })

        harness.stop()
        #expect(await eventually { !voice.isActive && rig.coordinator.active == nil })
        #expect(await eventually { rig.activity.ended.count == 1 })
    }
}
