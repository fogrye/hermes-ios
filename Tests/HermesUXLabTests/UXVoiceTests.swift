import XCTest

/// Voice mode with a scripted microphone (`HERMES_UITEST_VOICE`, Debug builds): the user "says" each line in order.
@MainActor
final class UXVoiceTests: UXCase {
    /// Launches signed in with a clean slate and the scripted lines. The Chats list shows its landmark only when it has rows,
    /// so the lab's second client makes one chat first (an empty list would never show `chats.list`).
    private func startVoice(_ lines: [String]) {
        _ = fixtureChat("voice")
        if let data = try? JSONEncoder().encode(lines), let json = String(data: data, encoding: .utf8) {
            extraLaunchEnvironment["HERMES_UITEST_VOICE"] = json
        }
        start()
    }

    /// The state line of the bar ("Listening", "Thinking", …), or "" while it is not shown.
    private var voiceState: String {
        let state = element("voice.state")
        return state.exists ? state.label : ""
    }

    func testScriptedConversationThenStopPhrase() throws {
        let hello = marker("say hello")
        startVoice([hello, "stop"])
        startNewChat()
        before()

        let voiceButton = app.buttons["composer.voice"]
        XCTAssertTrue(voiceButton.waitForExistence(timeout: 10), "no Voice Mode button in the composer")
        voiceButton.tap()
        XCTAssertTrue(element("voice.bar").waitForExistence(timeout: 10), "the voice bar did not replace the composer")
        shot("voice-bar")

        // The scripted line becomes a user row, the turn runs, the reply is spoken, and the loop goes back to listening.
        var seen = Set<String>()
        var replied = false
        let finished = wait(90) {
            let state = self.voiceState
            if !state.isEmpty { seen.insert(state) }
            if !replied, let tree = self.tree() {
                replied = tree.userBubbles.contains { $0.text.contains(hello) } && !tree.assistantBlocks.isEmpty
            }
            return replied && state.hasPrefix("Listening")
        }
        note("states seen: \(seen.sorted())")
        XCTAssertTrue(finished, "the scripted line never became a turn with a reply and a return to Listening (states: \(seen.sorted()))")
        if !seen.contains(where: { $0.hasPrefix("Thinking") || $0.hasPrefix("Speaking") }) {
            // Speaking can be too short to sample; the reply rows are the proof of the turn.
            note("neither Thinking nor Speaking was sampled before the reply finished")
        }
        shot("after-reply")
        checkChatScreen("voice turn finished")

        // The second scripted line is the stop phrase: it ends voice mode and is not sent as a message.
        XCTAssertTrue(wait(60) { !self.element("voice.bar").exists }, "the spoken stop phrase did not end voice mode (state: \(self.voiceState))")
        XCTAssertTrue(app.buttons["composer.voice"].waitForExistence(timeout: 10), "the composer did not come back after voice mode")
        pause(1.5)
        let users = shownUserTexts
        if users.contains(where: { $0.lowercased() == "stop" }) { finding("voice", "the stop phrase was sent as a message: \(users)") }
        if users.filter({ $0.contains(hello) }).count != 1 { finding("duplicate", "the scripted line shows \(users.filter { $0.contains(hello) }.count) times: \(users)") }
        shot("voice-ended")
        _ = waitIdle(30)
        checkIdle("after voice mode")
        checkChatScreen("after voice mode")
        checkNoDuplicates("after voice mode", unique: [hello])
    }
}
