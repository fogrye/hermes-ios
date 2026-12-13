import Foundation
import HermesCore
import HermesVoice
import Testing

@testable import Hermes

/// "Read aloud" under a reply: one reply at a time, a second tap stops it, a problem is reported.
@MainActor
struct ReadAloudTests {
    /// What the controller asked its factories for.
    @MainActor
    private final class Log {
        var audios: [FakeVoiceAudio] = []
        var profiles: [String?] = []
        var startError: (any Error)?
    }

    /// A controller over fakes; `log` and `speaker` show what each reading was given.
    @MainActor
    private struct Rig {
        let controller: ReadAloudController
        let speaker = FakeSpeaker()
        let log = Log()

        init() {
            let log = log
            let speaker = speaker
            controller = ReadAloudController(
                makeAudio: {
                    let audio = FakeVoiceAudio()
                    audio.startError = log.startError
                    log.audios.append(audio)
                    return audio
                },
                makeSpeaker: { profile in
                    log.profiles.append(profile)
                    return speaker
                }
            )
        }
    }

    private func session(_ rig: Rig, _ index: Int = 0) async -> FakeSpeechSession? {
        _ = await eventually { rig.speaker.sessions.count > index && !rig.speaker.sessions[index].appended.isEmpty }
        return rig.speaker.sessions.indices.contains(index) ? rig.speaker.sessions[index] : nil
    }

    @Test("a reply is read: its text goes to the speaker, the audio is played, and the item clears when the speech ends")
    func readsAReply() async throws {
        let rig = Rig()
        rig.controller.toggle(itemID: "a1", text: "Apple and pear.", profile: "researcher")
        #expect(rig.controller.speakingItemID == "a1")

        let session = try #require(await session(rig))
        #expect(session.appended == ["Apple and pear."])
        #expect(await eventually { session.wasFinished })
        #expect(rig.log.profiles == ["researcher"])

        session.emit(.audio(pcm: Data([1, 0, 2, 0]), sampleRate: 24000))
        let audio = try #require(rig.log.audios.first)
        #expect(await eventually { audio.played.count == 1 })
        #expect(audio.played.first?.sampleRate == 24000)
        #expect(rig.controller.speakingItemID == "a1")

        session.emit(.finished)
        #expect(await eventually { rig.controller.speakingItemID == nil })
        #expect(rig.controller.errorMessage == nil)
        #expect(audio.stopCount == 1)
    }

    @Test("tapping the reply being read stops it: audio and speech are cut at once")
    func secondTapStops() async throws {
        let rig = Rig()
        rig.controller.toggle(itemID: "a1", text: "A long reply.", profile: nil)
        let session = try #require(await session(rig))
        let audio = try #require(rig.log.audios.first)

        rig.controller.toggle(itemID: "a1", text: "A long reply.", profile: nil)
        #expect(rig.controller.speakingItemID == nil)
        #expect(audio.stopPlaybackCount == 1)
        #expect(audio.stopCount == 1)
        #expect(await eventually { session.wasStopped })
        #expect(rig.log.audios.count == 1)
    }

    @Test("tapping another reply switches: the first stops, the second is read")
    func otherItemSwitches() async throws {
        let rig = Rig()
        rig.controller.toggle(itemID: "a1", text: "First reply.", profile: nil)
        let first = try #require(await session(rig))
        let firstAudio = try #require(rig.log.audios.first)

        rig.controller.toggle(itemID: "a2", text: "Second reply.", profile: nil)
        #expect(rig.controller.speakingItemID == "a2")
        #expect(await eventually { first.wasStopped })
        #expect(firstAudio.stopCount == 1)

        let second = try #require(await session(rig, 1))
        #expect(second.appended == ["Second reply."])
        #expect(rig.log.audios.count == 2)
    }

    @Test("a speech failure clears the item and reports it")
    func failureReportsAnError() async throws {
        let rig = Rig()
        rig.controller.toggle(itemID: "a1", text: "Hello there.", profile: nil)
        let session = try #require(await session(rig))
        session.emit(.failed(beforeAudio: true))
        #expect(await eventually { rig.controller.speakingItemID == nil })
        #expect(rig.controller.errorMessage == "Couldn't read this aloud.")
    }

    @Test("no audio output (the audio engine fails to start) is reported the same way")
    func audioFailureReportsAnError() async {
        let rig = Rig()
        rig.log.startError = DictationError.failed("no route")
        rig.controller.toggle(itemID: "a1", text: "Hello there.", profile: nil)
        #expect(await eventually { rig.controller.errorMessage != nil })
        #expect(rig.controller.errorMessage == "Couldn't read this aloud.")
        #expect(rig.controller.speakingItemID == nil)
        #expect(rig.speaker.sessions.isEmpty)
    }

    @Test("a phone call or route loss stops the reading")
    func interruptionStops() async throws {
        let rig = Rig()
        rig.controller.toggle(itemID: "a1", text: "Hello there.", profile: nil)
        _ = try #require(await session(rig))
        let audio = try #require(rig.log.audios.first)
        #expect(await eventually { audio.eventListeners > 0 })
        audio.emit(.interruptionBegan)
        #expect(await eventually { rig.controller.speakingItemID == nil })
        #expect(rig.controller.errorMessage == nil)
    }

    @Test("while a voice session is active (reading disabled) a tap does nothing; an empty reply is not read either")
    func disabledAndEmpty() async {
        let rig = Rig()
        rig.controller.isEnabled = false
        rig.controller.toggle(itemID: "a1", text: "Hello there.", profile: nil)
        #expect(rig.controller.speakingItemID == nil)
        #expect(rig.log.audios.isEmpty)

        rig.controller.isEnabled = true
        rig.controller.toggle(itemID: "a2", text: "  \n ", profile: nil)
        #expect(rig.controller.speakingItemID == nil)
        #expect(rig.log.audios.isEmpty)
    }

    @Test("stop() silences a reading in progress")
    func stopSilences() async throws {
        let rig = Rig()
        rig.controller.toggle(itemID: "a1", text: "Hello there.", profile: nil)
        _ = try #require(await session(rig))
        let audio = try #require(rig.log.audios.first)
        rig.controller.stop()
        #expect(rig.controller.speakingItemID == nil)
        #expect(audio.stopPlaybackCount == 1)
    }
}
