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

    /// What the user said stays in the bar through the whole turn, and the bar keeps one height in every phase (so nothing
    /// moves when the words wrap onto more lines or the phase changes).
    private func runLongSpeech(landscape: Bool) throws {
        let words = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen"
        let spoken = marker(words)
        startVoice(["@tone5:" + spoken, "stop"])
        startNewChat()
        before()
        if landscape { XCUIDevice.shared.orientation = .landscapeLeft }
        let voiceButton = app.buttons["composer.voice"]
        XCTAssertTrue(voiceButton.waitForExistence(timeout: 10), "no Voice Mode button in the composer")
        voiceButton.tap()
        XCTAssertTrue(element("voice.bar").waitForExistence(timeout: 10), "the voice bar did not replace the composer")

        var heights: [CGFloat] = []
        var keptWhileBusy = false
        var seen = Set<String>()
        var samples = 0
        var sawLongTextLive = false
        // One snapshot per poll: the bar goes away at the end of the scenario, and a query racing with that fails.
        let finished = wait(90) {
            guard let tree = self.tree() else { return false }
            guard let bar = tree.first("voice.bar") else { return true }
            let state = tree.first("voice.state")?.label ?? ""
            if !state.isEmpty { seen.insert(state) }
            let isBusy = ["Thinking", "Speaking", "Transcribing"].contains { state.hasPrefix($0) }
            // Not while the bar is still growing out of the composer (its first two samples).
            samples += 1
            if samples > 2, isBusy || state.hasPrefix("Listening") { heights.append(bar.frame.height) }
            let caption = tree.first("voice.caption")?.label ?? ""
            if state.hasPrefix("Listening"), caption.contains("eighteen") { sawLongTextLive = true }
            if isBusy, caption.contains("eighteen") { keptWhileBusy = true }
            return false
        }
        note("states seen: \(seen.sorted()); bar heights: \(Set(heights.map { Int($0.rounded()) }).sorted())")
        shot("long-speech-end")
        XCTAssertTrue(finished, "the stop phrase did not end voice mode (states: \(seen.sorted()))")
        XCTAssertTrue(sawLongTextLive || keptWhileBusy, "the recognised words never showed in the bar")
        XCTAssertTrue(keptWhileBusy, "the recognised words were not kept in the bar while Hermes worked (states: \(seen.sorted()))")
        if let low = heights.min(), let high = heights.max(), high - low > 1 {
            finding("layout", "the voice bar changed height between phases: \(low) … \(high)")
        }
        pause(1.5)
        checkChatScreen("long speech")
    }

    func testLongSpeechKeepsItsWordsAndTheBarHeight() throws {
        try runLongSpeech(landscape: false)
    }

    func testLongSpeechInLandscape() throws {
        try runLongSpeech(landscape: true)
    }

    // MARK: Approvals by voice

    /// What the answered cards of the chat say ("Allowed once", "Denied"): the line under the gated tool, or the note that
    /// stands in for a card with no tool, in order.
    private var answeredNotes: [String] {
        guard let tree = tree() else { return [] }
        let underTools = tree.all("chat.tool.answer").filter { $0.type == .staticText && !$0.label.isEmpty }.map(\.label)
        return underTools + tree.all("chat.request.answered").map(\.label)
    }

    /// An approval turn driven only by the scripted microphone: `lines` are what the user says after the first (the request
    /// that makes Hermes ask). Returns the states the bar showed and the notes the answered card left.
    private func runApprovalByVoice(_ lines: [String]) -> (states: Set<String>, answers: [String]) {
        let request = marker("approve please")
        startVoice([request] + lines + ["stop"])
        startNewChat()
        before()
        let voiceButton = app.buttons["composer.voice"]
        XCTAssertTrue(voiceButton.waitForExistence(timeout: 10), "no Voice Mode button in the composer")
        voiceButton.tap()
        XCTAssertTrue(element("voice.bar").waitForExistence(timeout: 10), "the voice bar did not replace the composer")

        var states = Set<String>()
        var askedWithCard = false
        // The bar says what to say while the card is on screen; the state line never changes the bar's size.
        var heights = Set<Int>()
        let ended = wait(150) {
            guard let tree = self.tree() else { return false }
            guard tree.exists("voice.bar") else { return true }
            let state = tree.first("voice.state")?.label ?? ""
            if !state.isEmpty { states.insert(state) }
            if let bar = tree.first("voice.bar"), !state.isEmpty { heights.insert(Int(bar.frame.height.rounded())) }
            if state.hasPrefix("Say approve or deny"), tree.exists("approval.once") {
                if !askedWithCard { self.shot("asked-by-voice") }
                askedWithCard = true
            }
            return false
        }
        note("states seen: \(states.sorted()); bar heights: \(heights.sorted()); answers: \(answeredNotes)")
        XCTAssertTrue(ended, "the scripted stop phrase did not end voice mode (states: \(states.sorted()))")
        XCTAssertTrue(askedWithCard, "the bar never asked for an answer while the card was shown (states: \(states.sorted()))")
        // (The bar grows out of the composer in its first samples; heights are evidence, the long-speech scenario judges them.)
        let answers = answeredNotes
        checkChatScreen("approval by voice")
        shot("approval-by-voice-end")
        return (states, answers)
    }

    func testApproveByVoiceRunsTheTool() throws {
        let result = runApprovalByVoice(["approve"])
        XCTAssertEqual(result.answers, ["Allowed once"], "saying approve did not answer the card once (\(result.answers))")
        pause(1)
        XCTAssertFalse(app.buttons["approval.once"].exists, "the approval card is still shown after approving by voice")
    }

    func testDenyByVoice() throws {
        let result = runApprovalByVoice(["deny"])
        XCTAssertEqual(result.answers, ["Denied"], "saying deny did not answer the card with Deny (\(result.answers))")
    }

    /// A sentence that contains "yes" never approves: the card stays until a whole-utterance answer comes.
    func testASentenceDoesNotApprove() throws {
        let result = runApprovalByVoice(["sure yes go ahead and run it", "deny"])
        XCTAssertEqual(result.answers, ["Denied"], "a sentence containing yes changed the outcome (\(result.answers))")
    }
}
