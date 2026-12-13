import Foundation
import HermesChat
import HermesCore
import HermesVoice
import Testing

@testable import Hermes

/// The one voice session of the app: which engine the server's status picks, that only one chat talks at a time, and what
/// the Lock Screen card and the intents do.
@MainActor
struct VoiceSessionCoordinatorTests {
    private func harness(history: [RawMessage] = []) -> ChatHarness {
        ChatHarness(target: .session(Fixture.summary()), history: history, voice: true)
    }

    private func rig(_ harness: ChatHarness) throws -> VoiceRig {
        try #require(harness.voiceRig)
    }

    /// Moves the manual clock by the activity gap until `condition` holds (the coordinator's sleep may register after
    /// the state change that asked for it).
    private func advancing(_ rig: VoiceRig, until condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            await rig.advance(VoiceSessionCoordinator.activityGap)
        }
        return condition()
    }

    // MARK: Engine choice

    @Test("a server in chained mode gets the standard conversation, without any notice")
    func chainedWhenTheServerSaysSo() async throws {
        let harness = harness()
        let rig = try rig(harness)
        await rig.start(harness.model.voice)
        defer { Task { await rig.coordinator.endActive() } }
        #expect(rig.coordinator.liveEngineName == nil)
        #expect(rig.coordinator.session is VoiceConversation)
        #expect(harness.model.voice.engineLabel == nil)
        #expect(harness.model.composer.notice == nil)
        #expect(!rig.service.calls.contains("createVoiceLiveSession"))
    }

    @Test("a server that cannot say (status call fails) is treated as chained")
    func chainedWhenTheStatusCallFails() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.update { $0.status = .failure(URLError(.timedOut)) }
        await rig.start(harness.model.voice)
        defer { Task { await rig.coordinator.endActive() } }
        #expect(rig.coordinator.liveEngineName == nil)
        #expect(rig.coordinator.session is VoiceConversation)
        #expect(harness.model.composer.notice == nil)
    }

    @Test("GPT-Live runs when the server is in that mode and it is available, seeded with the chat so far")
    func gptLiveWhenAvailable() async throws {
        let harness = harness(history: Fixture.history())
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        await harness.start()
        defer { harness.stop() }
        await rig.coordinator.start(harness.model.voice)

        #expect(rig.coordinator.liveEngineName == "GPT-Live")
        #expect(rig.coordinator.session is LiveVoiceConversation)
        #expect(harness.model.voice.engineLabel == "GPT-Live")
        #expect(rig.peer.offers == 1)
        #expect(rig.peer.answers == ["v=0\r\n"])
        #expect(rig.coordinator.session?.phase == .listening)
        let history = rig.service.state.withLock { $0.histories.first }
        #expect(history?.map(\.role) == [.user, .assistant])
        #expect(history?.map(\.text) == ["List two fruits", "Apple and pear."])
    }

    @Test("GPT-Live configured but not usable: the user is told and the standard conversation runs")
    func gptLiveUnavailableFallsBack() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: false)
        await rig.start(harness.model.voice)
        defer { Task { await rig.coordinator.endActive() } }

        #expect(rig.coordinator.liveEngineName == nil)
        #expect(rig.coordinator.session is VoiceConversation)
        #expect(harness.model.composer.notice?.message == "GPT-Live isn't set up on this server. Using standard voice.")
        #expect(harness.model.composer.notice?.isInfo == true)
        #expect(rig.peer.offers == 0)
    }

    @Test("a GPT-Live session that cannot start ends at once and says why")
    func gptLiveStartFailure() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        rig.peer.offerError = URLError(.notConnectedToInternet)
        await rig.coordinator.start(harness.model.voice)
        #expect(await eventually { rig.coordinator.active == nil })
        #expect(harness.model.composer.notice?.message.hasPrefix("Couldn't start GPT-Live.") == true)
        #expect(!harness.model.voice.isActive)
    }

    // MARK: One session

    @Test("starting voice in a second chat ends the first chat's session")
    func onlyOneActiveSession() async throws {
        let first = harness()
        let rig = try rig(first)
        rig.service.serveGPTLive(available: true)
        let second = VoiceChatController(coordinator: rig.coordinator)

        await rig.coordinator.start(first.model.voice)
        #expect(first.model.voice.isActive)
        await rig.coordinator.start(second)

        #expect(second.isActive)
        #expect(!first.model.voice.isActive)
        #expect(first.model.voice.phase == .idle)
        #expect(rig.coordinator.active === second)
        #expect(rig.service.calls.filter { $0 == "createVoiceLiveSession" }.count == 2)
        #expect(rig.peer.sent.contains { $0.contains("session.close") })
    }

    @Test("starting again in the chat that already talks does nothing")
    func startingTwiceKeepsOneSession() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        await rig.coordinator.start(harness.model.voice)
        await rig.coordinator.start(harness.model.voice)
        #expect(rig.service.calls.filter { $0 == "createVoiceLiveSession" }.count == 1)
        #expect(harness.model.voice.isActive)
    }

    @Test("a chat leaving the screen cannot end another chat's session")
    func endingIsPerChat() async throws {
        let first = harness()
        let rig = try rig(first)
        rig.service.serveGPTLive(available: true)
        let other = VoiceChatController(coordinator: rig.coordinator)
        await rig.coordinator.start(first.model.voice)

        await other.endAndWait()
        #expect(first.model.voice.isActive)
        await first.model.voice.endAndWait()
        #expect(!first.model.voice.isActive)
    }

    @Test("Read aloud is locked while a voice session runs and works again after it")
    func voiceExcludesReadAloud() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        #expect(rig.coordinator.readAloud.isEnabled)

        await rig.coordinator.start(harness.model.voice)
        #expect(!rig.coordinator.readAloud.isEnabled)
        rig.coordinator.readAloud.toggle(itemID: "a1", text: "Hello there", profile: nil)
        #expect(rig.coordinator.readAloud.speakingItemID == nil)

        await rig.coordinator.endActive()
        #expect(rig.coordinator.readAloud.isEnabled)
    }

    // MARK: Controller

    @Test("Mute silences the microphone of the session and the bar shows it; unmuting restores it")
    func muteThroughTheController() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        await rig.coordinator.start(harness.model.voice)

        harness.model.voice.toggleMute()
        #expect(harness.model.voice.isMuted)
        #expect(rig.peer.microphoneStates.last == false)
        harness.model.voice.toggleMute()
        #expect(!harness.model.voice.isMuted)
        #expect(rig.peer.microphoneStates.last == true)
    }

    // MARK: Lock Screen activity

    @Test("the voice activity starts with the session, follows mute, and ends with it")
    func activityLifecycle() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        await rig.coordinator.start(harness.model.voice)

        #expect(rig.activity.started.count == 1)
        #expect(rig.activity.started.first?.attributes.title == harness.model.title)
        #expect(rig.activity.started.first?.state.phase == .connecting)
        #expect(await eventually { rig.coordinator.session?.phase == .listening })
        #expect(await advancing(rig) { rig.activity.updates.last?.state.phase == .listening })

        await rig.coordinator.handle(.toggleMute)
        #expect(await advancing(rig) { rig.activity.updates.last?.state.isMuted == true })

        await rig.coordinator.endActive()
        #expect(rig.activity.ended == ["voice-activity-1"])
    }

    @Test("no voice activity when Live Activities are off, not allowed, or refused by the system")
    func activityIsOptional() async throws {
        for variant in ["off", "notAllowed", "refused"] {
            let harness = harness()
            let rig = try rig(harness)
            rig.service.serveGPTLive(available: true)
            switch variant {
            case "off": harness.preferences.liveActivitiesEnabled = false
            case "notAllowed": rig.activity.isAllowed = false
            default: rig.activity.startError = URLError(.unknown)
            }
            await rig.coordinator.start(harness.model.voice)
            #expect(rig.activity.started.isEmpty, "\(variant)")
            #expect(harness.model.voice.isActive, "\(variant): the session itself runs")
            await rig.coordinator.endActive()
            #expect(rig.activity.ended.isEmpty, "\(variant)")
        }
    }

    @Test("when the server closes the session the chat says so and the activity goes away")
    func serverClosesTheSession() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        await rig.coordinator.start(harness.model.voice)

        rig.peer.deliverClosed()
        #expect(await eventually { rig.coordinator.active == nil })
        #expect(harness.model.composer.notice?.message == "The voice session ended.")
        #expect(!harness.model.voice.isActive)
        #expect(await eventually { rig.activity.ended.count == 1 })
    }

    // MARK: Intents and links

    @Test("the Lock Screen's End button ends the session")
    func endIntent() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        await rig.coordinator.start(harness.model.voice)

        await rig.coordinator.handle(.end)
        #expect(rig.coordinator.active == nil)
        #expect(rig.coordinator.session == nil)
        #expect(rig.peer.sent.contains { $0.contains("session.close") })
    }

    @Test("the Lock Screen's Mute button toggles mute of the running session and does nothing without one")
    func muteIntent() async throws {
        let harness = harness()
        let rig = try rig(harness)
        rig.service.serveGPTLive(available: true)
        await rig.coordinator.handle(.toggleMute)
        #expect(rig.peer.microphoneStates.isEmpty)

        await rig.coordinator.start(harness.model.voice)
        await rig.coordinator.handle(.toggleMute)
        #expect(harness.model.voice.isMuted)
        await rig.coordinator.handle(.toggleMute)
        #expect(!harness.model.voice.isMuted)
    }

    @Test("Siri's start request opens one new voice chat: the counter moves every time, the pending start is taken once")
    func startRequest() async throws {
        let harness = harness()
        let coordinator = try rig(harness).coordinator
        #expect(coordinator.startRequestCount == 0)
        #expect(!coordinator.takePendingStart())

        await coordinator.handle(.start)
        #expect(coordinator.startRequestCount == 1)
        #expect(coordinator.hasPendingStart)
        #expect(coordinator.takePendingStart())
        #expect(!coordinator.takePendingStart())

        coordinator.requestStart()
        coordinator.requestStart()
        #expect(coordinator.startRequestCount == 3)
    }
}
