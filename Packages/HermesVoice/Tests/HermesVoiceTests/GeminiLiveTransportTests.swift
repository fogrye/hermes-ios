import Foundation
import HermesCore
import Testing
@testable import HermesVoice

private func geminiFrame(_ object: [String: Any]) -> Result<VoiceSocketMessage, any Error> {
    // Gemini sends its JSON as binary frames.
    .success(.data((try? JSONSerialization.data(withJSONObject: object)) ?? Data()))
}

private let setupComplete = geminiFrame(["setupComplete": [String: Any]()])

private func decoded(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

/// A Gemini Live conversation on fakes: every socket answers `setup` with `setupComplete` unless `setupReply` says otherwise.
@MainActor
private struct GeminiRig {
    let clock = LiveManualClock()
    let host = LiveFakeHost()
    let service = LiveFakeService()
    let audio = ConvFakeAudio()
    let sockets: StreamFakeSockets
    let conversation: LiveVoiceConversation
    let log: LiveEventLog

    init(setupReply: @escaping @Sendable (Int) -> Result<VoiceSocketMessage, any Error> = { _ in setupComplete }) {
        sockets = StreamFakeSockets { index in
            StreamFakeSocket { text in text.contains(#""setup""#) ? [setupReply(index)] : [] }
        }
        let transport = GeminiLiveTransport(
            service: service, profile: "ada", audio: audio, sockets: sockets, sleep: clock.sleep, now: clock.now
        )
        conversation = LiveVoiceConversation(host: host, transport: transport, options: VoiceOptions(), sleep: clock.sleep, now: clock.now)
        log = LiveEventLog(conversation.events())
    }

    func started() async -> Self {
        await conversation.start()
        await clock.settle()
        return self
    }

    var socket: StreamFakeSocket { sockets.sockets.last! }

    func receive(_ object: [String: Any]) async {
        socket.push(geminiFrame(object))
        await clock.settle()
    }

    /// Sent frames carrying `key` at the top level.
    func sent(_ key: String) -> [[String: Any]] {
        socket.sentTexts.map(decoded).filter { $0[key] != nil }
    }

    func sentText() -> [String] {
        sent("realtimeInput").compactMap { ($0["realtimeInput"] as? [String: Any])?["text"] as? String }
    }
}

@MainActor
struct GeminiLiveTransportTests {
    @Test("connecting opens the token's socket and sends the model setup")
    func connects() async throws {
        let rig = await GeminiRig().started()
        #expect(rig.conversation.phase == .listening)
        let setup = try #require(rig.sockets.sockets.first).sentTexts.first
        #expect(setup.map(decoded)?["setup"] as? [String: String] == ["model": "models/gemini-live"])
        #expect(await rig.service.geminiRequests.count == 1)
        #expect(rig.audio.startCount == 1)
    }

    @Test("ask_hermes submits the model's restated request, answers the call silently and relays the reply as a result")
    func delegatesAndRelays() async throws {
        let rig = await GeminiRig().started()
        await rig.receive(["toolCall": ["functionCalls": [["id": "c1", "name": "ask_hermes", "args": ["request": "Weather in Prague"]]]]])

        #expect(rig.host.submits.map(\.text) == ["Weather in Prague"])
        let response = try #require(rig.sent("toolResponse").first?["toolResponse"] as? [String: Any])
        let answer = try #require((response["functionResponses"] as? [[String: Any]])?.first)
        #expect(answer["id"] as? String == "c1")
        #expect(answer["response"] as? [String: String] == ["status": "working", "scheduling": "SILENT"])

        // The same hand-off again (Gemini repeats one) is the running request, not a new one.
        await rig.receive(["toolCall": ["functionCalls": [["id": "c2", "name": "ask_hermes", "args": ["request": "Weather in Prague"]]]]])
        #expect(rig.host.submits.count == 1)

        rig.host.segments = [VoiceReplySegment(id: "r1", text: "It is 8 degrees and sunny.", isStreaming: false)]
        await rig.clock.advance(by: .seconds(2))
        #expect(rig.sentText() == ["[Task result] It is 8 degrees and sunny."])
    }

    @Test("a result waits while the user is talking and goes out once they stop")
    func resultWaitsForQuiet() async throws {
        let rig = await GeminiRig().started()
        await rig.receive(["toolCall": ["functionCalls": [["id": "c1", "name": "ask_hermes", "args": ["request": "Prices"]]]]])
        await rig.receive(["serverContent": ["inputTranscription": ["text": "and also"]]])
        rig.host.segments = [VoiceReplySegment(id: "r1", text: "Done.", isStreaming: false)]
        await rig.clock.advance(by: .seconds(1))
        #expect(rig.sentText().isEmpty)
        await rig.clock.advance(by: .seconds(3))
        #expect(rig.sentText() == ["[Task result] Done."])
    }

    @Test("cancel_hermes stops the running turn")
    func cancels() async throws {
        let rig = await GeminiRig().started()
        await rig.receive(["toolCall": ["functionCalls": [["id": "c1", "name": "ask_hermes", "args": ["request": "Long job"]]]]])
        rig.host.isTurnRunning = true
        await rig.receive(["toolCall": ["functionCalls": [["id": "c2", "name": "cancel_hermes"]]]])
        #expect(rig.host.interruptCount == 1)
        #expect(rig.conversation.phase == .listening)
    }

    @Test("model audio plays at its rate and the transcript feeds the voice's words, not the user's text, without leaked tool calls")
    func playsAndCaptions() async throws {
        let rig = await GeminiRig().started()
        let pcm = Data([1, 0, 2, 0]).base64EncodedString()
        await rig.receive(["serverContent": [
            "modelTurn": ["parts": [["inlineData": ["mimeType": "audio/pcm;rate=24000", "data": pcm]]]],
            "outputTranscription": ["text": "Sure, checking.াবcall:ask_hermes{request:x}"],
        ]])
        #expect(rig.audio.played.map(\.rate) == [24000])
        #expect(rig.conversation.userText.isEmpty)
    }

    @Test("a quota refusal during setup retries without Search, then on the fallback model")
    func quotaFallback() async throws {
        let quota: Result<VoiceSocketMessage, any Error> = .failure(VoiceSocketError.closedByServer(code: 1011, reason: "Quota exceeded"))
        let rig = await GeminiRig { index in index < 2 ? quota : setupComplete }.started()
        let requests = await rig.service.geminiRequests
        #expect(requests.map(\.noSearch) == [false, true, true])
        #expect(requests.map(\.model) == [nil, "gemini-live", GeminiLiveTransport.fallbackModel])
        #expect(rig.conversation.phase == .listening)
    }

    @Test("a refused key ends the call with Gemini's reason")
    func refusedKeyEnds() async throws {
        let rig = await GeminiRig().started()
        rig.socket.push(.failure(VoiceSocketError.closedByServer(code: 1008, reason: "API key not valid")))
        await rig.clock.settle()
        #expect(rig.log.ended == [.closedByServer("Gemini rejected the key or token: API key not valid")])
        #expect(rig.audio.stopCount == 1)
    }

    @Test("a dropped socket resumes the session with its handle")
    func resumesAfterDrop() async throws {
        let rig = await GeminiRig().started()
        await rig.receive(["sessionResumptionUpdate": ["resumable": true, "newHandle": "handle-1"]])
        rig.socket.push(.failure(VoiceSocketError.closed))
        await rig.clock.settle()
        let requests = await rig.service.geminiRequests
        #expect(requests.last?.resumeHandle == "handle-1")
        #expect(rig.sockets.sockets.count == 2)
        #expect(rig.log.ended.isEmpty)
    }

    @Test("muting tells Gemini the audio stream ended")
    func mute() async throws {
        let rig = await GeminiRig().started()
        rig.conversation.setMuted(true)
        await rig.clock.settle()
        #expect(rig.audio.inputMuted == [true])
        #expect(rig.sent("realtimeInput").contains { ($0["realtimeInput"] as? [String: Any])?["audioStreamEnd"] as? Bool == true })
    }
}

struct GeminiCaptionFilterTests {
    @Test("a tool call split over chunks never reaches the caption")
    func splitLeak() {
        var filter = GeminiCaptionFilter()
        #expect(filter.push("Okay. ক্call", withAudio: false) == "Okay. ")
        #expect(filter.push(":ask_hermes{request:wea", withAudio: false).isEmpty)
        #expect(filter.push("ther}", withAudio: false).isEmpty)
        #expect(filter.push(" Let me see.", withAudio: true) == " Let me see.")
        #expect(filter.push("<no speech>", withAudio: false).isEmpty)
        // A combining mark glued to the period forms one grapheme with it: the period is still speech.
        #expect(filter.push("Done.াবcall", withAudio: false) == "Done.")
    }

    @Test("held text that was not a call is spoken at the end of the turn")
    func heldIsSpeech() {
        var filter = GeminiCaptionFilter()
        #expect(filter.push("Make the call", withAudio: true) == "Make the ")
        #expect(filter.end() == "call")
    }
}
