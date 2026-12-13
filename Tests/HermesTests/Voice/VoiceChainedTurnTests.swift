import Foundation
import HermesChat
import HermesCore
import HermesVoice
import Testing

@testable import Hermes

/// A whole chained voice turn through the real coordinator, conversation and chat model, with fakes for the microphone,
/// recognition, the speaker and the clock: nothing touches audio hardware, Speech or the network.
@MainActor
struct VoiceChainedTurnTests {
    private let runtime = "rt-s1"

    private func harness() -> ChatHarness {
        ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), voice: true)
    }

    /// 100 ms of a loud 16 kHz tone (well above the speech threshold).
    private func loudFrame() -> VoiceMicFrame {
        var data = Data(capacity: 3200)
        for index in 0..<1600 {
            let value: Int16 = index.isMultiple(of: 2) ? 9830 : -9830
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return VoiceMicFrame(pcm: data, sampleRate: 16_000)
    }

    /// The user speaks and presses "Send now": loud frames until the conversation has heard them and moves on.
    private func speak(_ rig: VoiceRig) async -> Bool {
        let session = rig.coordinator.session
        for _ in 0..<400 {
            if session?.phase != .listening { return true }
            rig.audio.feed(loudFrame())
            await rig.advance(.milliseconds(100))
            session?.primaryAction()
            await drainMainActor()
        }
        return session?.phase != .listening
    }

    /// Moves the clock in reply-poll steps until `condition` holds.
    private func tick(_ rig: VoiceRig, until condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            await rig.advance(.milliseconds(150))
        }
        return condition()
    }

    private func reply(_ harness: ChatHarness, _ text: String, complete: Bool = true) {
        harness.emit(.messageStart(turnID: "t"), runtimeID: runtime)
        harness.emit(.messageDelta(text: text, segment: 0, turnID: "t"), runtimeID: runtime)
        if complete { harness.emit(.messageComplete(MessageCompletion(text: text, status: .complete)), runtimeID: runtime) }
    }

    @Test("a spoken turn: the words go out as a voice turn, the reply is spoken as it streams, then it listens again")
    func fullTurn() async throws {
        let harness = harness()
        let rig = try #require(harness.voiceRig)
        rig.recognizer.say("what is two plus two", "")
        await harness.start()
        defer { harness.stop() }
        await rig.start(harness.model.voice)
        #expect(rig.coordinator.session is VoiceConversation)
        #expect(await eventually { rig.recognizer.utterances.count == 1 })

        #expect(await speak(rig))
        #expect(await eventually { harness.gateway.calls.contains("submit(rt-s1,what is two plus two,voice)") })
        #expect(harness.model.transcript.userTexts.last == "what is two plus two")
        #expect(await eventually { rig.speaker.sessions.count == 1 })
        #expect(await eventually { rig.coordinator.session?.phase == .thinking })
        let spoken = try #require(rig.speaker.sessions.first)

        reply(harness, "Four.")
        #expect(await tick(rig) { spoken.wasFinished })
        #expect(spoken.appended.joined() == "Four.")

        spoken.emit(.audio(pcm: Data([1, 0, 2, 0]), sampleRate: 24_000))
        #expect(await eventually { rig.coordinator.session?.phase == .speaking })
        #expect(await eventually { !rig.audio.played.isEmpty })
        #expect(rig.audio.played.first?.sampleRate == 24_000)

        spoken.emit(.finished)
        #expect(await eventually { rig.coordinator.session?.phase == .listening })
        #expect(await eventually { rig.recognizer.utterances.count == 2 })
        await rig.coordinator.endActive()
    }

    @Test("interrupting a spoken reply stops it, tells the server, and the next turn says the user cut in")
    func interruptThenTalk() async throws {
        let harness = harness()
        let rig = try #require(harness.voiceRig)
        rig.recognizer.say("tell me a story", "actually something shorter")
        await harness.start()
        defer { harness.stop() }
        await rig.start(harness.model.voice)
        #expect(await eventually { rig.recognizer.utterances.count == 1 })
        #expect(await speak(rig))
        #expect(await eventually { rig.speaker.sessions.count == 1 })
        let first = try #require(rig.speaker.sessions.first)

        reply(harness, "Once upon a time", complete: false)
        #expect(await tick(rig) { first.appended.joined() == "Once upon a time" })
        first.emit(.audio(pcm: Data([1, 0]), sampleRate: 24_000))
        #expect(await eventually { rig.coordinator.session?.phase == .speaking })

        rig.coordinator.session?.primaryAction()
        #expect(await eventually { first.wasStopped })
        #expect(rig.audio.stopPlaybackCount > 0)
        #expect(await eventually { harness.gateway.calls.contains("interrupt(rt-s1)") })
        // The server ends the interrupted turn.
        harness.emit(
            .messageComplete(MessageCompletion(text: "Once upon a time", status: .interrupted)), runtimeID: runtime
        )
        #expect(await eventually { rig.coordinator.session?.phase == .listening })
        #expect(await eventually { rig.recognizer.utterances.count == 2 })

        #expect(await speak(rig))
        let expected = "submit(rt-s1,actually something shorter,voice-interrupted)"
        #expect(await tick(rig) { harness.gateway.calls.contains(expected) })
        await rig.coordinator.endActive()
    }

    @Test("starting voice mode stops a Read aloud in progress")
    func voiceStopsReadAloud() async throws {
        let harness = harness()
        let rig = try #require(harness.voiceRig)
        rig.coordinator.readAloud.toggle(itemID: "a1", text: "Apple and pear.", profile: nil)
        #expect(await eventually { rig.speaker.sessions.count == 1 && !rig.speaker.sessions[0].appended.isEmpty })
        #expect(rig.coordinator.readAloud.speakingItemID == "a1")
        let reading = try #require(rig.speaker.sessions.first)
        let readingAudio = try #require(rig.readAloudAudios.made.first)

        await harness.start()
        defer { harness.stop() }
        await rig.start(harness.model.voice)

        #expect(rig.coordinator.readAloud.speakingItemID == nil)
        #expect(reading.wasStopped)
        #expect(readingAudio.stopCount > 0)
        await rig.coordinator.endActive()
    }
}
