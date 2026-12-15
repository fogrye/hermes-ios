import Foundation
import HermesChat
import HermesCore
import HermesVoice
import Testing

@testable import Hermes

/// Approving by voice, app side: what the chat tells the conversation about an approval, how a spoken answer reaches the
/// server (the card's own path), the words spoken, and the setting.
@MainActor
struct VoiceApprovalTests {
    private func harness() -> ChatHarness {
        ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), voice: true)
    }

    private func answers(_ harness: ChatHarness) -> [String] {
        harness.gateway.state.withLock { $0.approvalAnswers.map { "\($0.id):\($0.choice.rawValue)" } }
    }

    // MARK: Chat side

    @Test("a pending approval is described for the conversation, with the choices the card offers")
    func pendingApprovalIsDescribed() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let voice = harness.model.voice
        #expect(voice.pendingApproval == nil)
        harness.gateway.request(.approval(Fixture.approval(session: "rt-s1")))
        #expect(await eventually { voice.pendingApproval != nil })
        let prompt = try #require(voice.pendingApproval)
        #expect(prompt.id == "srq-1")
        #expect(prompt.summary == "run the command rm -rf /tmp/x (Delete files)")
        #expect(prompt.choices == [.once, .session, .always, .deny])
        #expect(voice.pendingInput == .approval)
    }

    @Test("a spoken answer is the card's answer: the same gateway call, once, and the approval stops counting at once")
    func answerGoesThroughTheCardPath() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let voice = harness.model.voice
        harness.gateway.request(.approval(Fixture.approval(session: "rt-s1")))
        #expect(await eventually { voice.pendingApproval != nil })

        #expect(voice.answerApproval(.session, requestID: "srq-1"))
        #expect(voice.pendingInput == .none)
        #expect(voice.pendingApproval == nil)
        #expect(await eventually { answers(harness) == ["srq-1:session"] })
        // Not again, and never for a request that is not pending.
        #expect(!voice.answerApproval(.once, requestID: "srq-1"))
        #expect(!voice.answerApproval(.once, requestID: "srq-other"))
        await Task.yield()
        #expect(answers(harness) == ["srq-1:session"])
    }

    @Test("several approvals are offered one at a time, in order")
    func approvalsOneAtATime() async throws {
        let harness = harness()
        await harness.start()
        defer { harness.stop() }
        let voice = harness.model.voice
        harness.gateway.request(.approval(Fixture.approval(id: "srq-1", session: "rt-s1")))
        harness.gateway.request(.approval(Fixture.approval(id: "srq-2", session: "rt-s1")))
        #expect(await eventually { voice.pendingApproval?.id == "srq-1" })
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 2 })

        #expect(voice.answerApproval(.deny, requestID: "srq-1"))
        #expect(await eventually { voice.pendingApproval?.id == "srq-2" })
        #expect(voice.pendingInput == .approval)
        #expect(await eventually { answers(harness) == ["srq-1:deny"] })
    }

    // MARK: Words

    @Test("an approval is read aloud as its command, a plugin rule as the tool, and a long command is cut at a word")
    func spokenSummaries() {
        func request(command: String, description: String = "", tool: String? = nil) -> ApprovalRequest {
            ApprovalRequest(id: "r", sessionID: nil, command: command, description: description, choices: [], toolName: tool)
        }
        let line = "run the command ls -la"
        #expect(PromptCopy.spokenSummary(of: request(command: "ls -la")) == line)
        #expect(PromptCopy.spokenSummary(of: request(command: "ls -la", description: "list files")) == "\(line) (list files)")
        #expect(PromptCopy.spokenSummary(of: request(command: "cd /tmp\nrm -rf x")) == "run the command cd /tmp")
        #expect(PromptCopy.spokenSummary(of: request(command: "", tool: "read_file")) == "use read_file")
        let rule = request(command: "<read_file> (plugin approval rule)", description: "Reads a file")
        #expect(PromptCopy.spokenSummary(of: rule) == "use read_file (Reads a file)")
        #expect(PromptCopy.spokenSummary(of: request(command: "", description: "Something risky")) == "Something risky")
        #expect(PromptCopy.spokenSummary(of: request(command: "")) == "continue")
        let long = (1...40).map { "word\($0)" }.joined(separator: " ")
        let spoken = PromptCopy.spokenSummary(of: request(command: long))
        #expect(spoken.hasPrefix("run the command word1 word2"))
        #expect(spoken.count <= "run the command ".count + PromptCopy.spokenCommandLimit)
        #expect(spoken.last?.isNumber == true)
    }

    // MARK: Setting

    @Test("Approve by Voice is on by default, is remembered, and reaches the conversation's options")
    func settingReachesTheOptions() async throws {
        let defaults = TestDefaults.make()
        #expect(Preferences(defaults: defaults).voiceApproveByVoice)
        Preferences(defaults: defaults).voiceApproveByVoice = false
        #expect(!Preferences(defaults: defaults).voiceApproveByVoice)
        #expect(defaults.object(forKey: "preferences.voice.approveByVoice") as? Bool == false)

        let harness = harness()
        let rig = try #require(harness.voiceRig)
        #expect(rig.coordinator.makeOptions(profile: nil, stopPhrases: .builtIn).approveByVoice)
        harness.preferences.voiceApproveByVoice = false
        #expect(!rig.coordinator.makeOptions(profile: nil, stopPhrases: .builtIn).approveByVoice)
    }
}
