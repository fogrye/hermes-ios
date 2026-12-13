import Foundation
import HermesChat
import HermesCore
import Testing

@testable import Hermes

/// `/voice`, `/voice off` and `/voice status` typed in a chat.
@MainActor
struct VoiceCommandTests {
    private func harness(voice: Bool = true) -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), voice: voice)
        harness.voiceRig?.service.serveGPTLive(available: true)
        return harness
    }

    private func run(_ text: String, in harness: ChatHarness) async throws {
        let line = try #require(SlashCommandLine(text))
        await harness.model.runCommand(line)
    }

    @Test("/voice starts voice mode in this chat")
    func voiceStarts() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        try await run("/voice", in: harness)
        #expect(await eventually { harness.model.voice.isActive })
        #expect(await eventually { harness.voiceRig?.coordinator.session?.phase == .listening })
    }

    @Test("/voice off ends it, and says nothing when voice mode is not on")
    func voiceOffEnds() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        try await run("/voice off", in: harness)
        #expect(!harness.model.voice.isActive)

        try await run("/voice", in: harness)
        #expect(await eventually { harness.voiceRig?.coordinator.session?.phase == .listening })
        try await run("/voice off", in: harness)
        #expect(!harness.model.voice.isActive)
        #expect(harness.voiceRig?.coordinator.active == nil)
        #expect(harness.model.errorMessage == nil)
    }

    @Test("/voice status reports whether voice mode is on, without changing it")
    func voiceStatus() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        try await run("/voice status", in: harness)
        #expect(harness.model.controls.commandOutput?.title == "/voice")
        #expect(harness.model.controls.commandOutput?.text == "Voice mode is off.")
        #expect(!harness.model.voice.isActive)

        try await run("/voice", in: harness)
        #expect(await eventually { harness.model.voice.isActive })
        try await run("/voice status", in: harness)
        #expect(harness.model.controls.commandOutput?.text == "Voice mode is on.")
    }

    @Test("a server without the audio routes says voice mode isn't available, for every form of the command")
    func unavailable() async throws {
        let harness = harness(voice: false)
        await harness.start()
        defer { harness.stop() }
        for text in ["/voice", "/voice off", "/voice status"] {
            harness.model.controls.notice = nil
            try await run(text, in: harness)
            #expect(harness.model.controls.notice == "Voice mode isn't available with this server.", "\(text)")
        }
        #expect(!harness.model.voice.isActive)
        #expect(harness.model.controls.commandOutput == nil)
    }

    @Test("typing /voice and sending runs the command instead of sending a message")
    func typedCommandStartsVoice() async {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        harness.model.composer.draft = "/voice"
        harness.model.send()
        #expect(await eventually { harness.model.voice.isActive })
        #expect(!harness.gateway.calls.contains { $0.hasPrefix("submit(") })
        #expect(harness.model.composer.draft.isEmpty)
    }
}
