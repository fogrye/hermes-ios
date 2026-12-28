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
    private var voiceState: String { tree()?.first("voice.state")?.label ?? "" }

    /// Polls a voice conversation: one snapshot per question, with a pause in between for the app to work in, for as long as the
    /// server may take over the turns in it. (A conversation starts with a new chat, whose agent starts from cold: over a minute
    /// on a loaded runner, where a fixed 90 s for the whole conversation ended it in "Thinking".)
    private func follow(_ condition: () -> Bool) -> Bool {
        waitPaced(Self.serverTurnBudget, every: 0.4, condition)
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
        let finished = follow {
            guard let tree = self.tree() else { return false }
            let state = tree.first("voice.state")?.label ?? ""
            if !state.isEmpty { seen.insert(state) }
            if !replied {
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
        let finished = follow {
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
        let ended = follow {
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

    // MARK: Approvals by voice with Gemini Live

    /// Gemini Live against the local mock of its WebSocket (`scripts/mock/mock_gemini_live.py`, started by the caller;
    /// `TEST_RUNNER_UX_GEMINI_WS=ws://127.0.0.1:<port>`): the mock "hears" a request, hands it to Hermes, waits for the app to
    /// say that an approval is pending, and then "hears" `path`'s line. Returns the states the bar showed and the notes the
    /// answered card left.
    private func runGeminiApproval(_ path: String) throws -> (states: Set<String>, answers: [String]) {
        guard let server = ProcessInfo.processInfo.environment["UX_GEMINI_WS"] else {
            throw XCTSkip("UX_GEMINI_WS (the mock Gemini Live WebSocket) is not set")
        }
        _ = fixtureChat("voice")
        extraLaunchEnvironment["HERMES_UITEST_GEMINI_WS"] = server + path
        start()
        startNewChat()
        before()
        let voiceButton = app.buttons["composer.voice"]
        XCTAssertTrue(voiceButton.waitForExistence(timeout: 10), "no Voice Mode button in the composer")
        voiceButton.tap()
        XCTAssertTrue(element("voice.bar").waitForExistence(timeout: 10), "the voice bar did not replace the composer")

        var states = Set<String>()
        var asked = false
        let answered = follow {
            guard let tree = self.tree() else { return false }
            let state = tree.first("voice.state")?.label ?? ""
            if !state.isEmpty { states.insert(state) }
            if state.hasPrefix("Say approve or deny"), tree.exists("approval.once") {
                if !asked { self.shot("gemini-asked-by-voice") }
                asked = true
            }
            return !self.answeredNotes.isEmpty
        }
        note("states seen: \(states.sorted()); asked with card: \(asked); answers: \(answeredNotes)")
        shot("gemini-approval-end")
        XCTAssertTrue(asked, "the bar never asked for an answer while the card was shown (states: \(states.sorted()))")
        XCTAssertTrue(answered, "the spoken answer never reached the card (states: \(states.sorted()))")
        let answers = answeredNotes
        if element("voice.end").exists { element("voice.end").tap() }
        return (states, answers)
    }

    func testGeminiApproveByVoice() throws {
        let result = try runGeminiApproval("/approve/plain/speak")
        XCTAssertEqual(result.answers, ["Allowed once"], "saying approve to Gemini did not answer the card once (\(result.answers))")
    }

    func testGeminiDenyByVoice() throws {
        let result = try runGeminiApproval("/deny/plain/speak")
        XCTAssertEqual(result.answers, ["Denied"], "saying deny to Gemini did not answer the card with Deny (\(result.answers))")
    }

    /// Gemini's persona hands everything to Hermes: "approve" arrives as a request too, before or after its transcript.
    func testGeminiApproveWhenGeminiHandsTheWordToHermes() throws {
        let result = try runGeminiApproval("/approve/asktool/speak")
        XCTAssertEqual(result.answers, ["Allowed once"], "the hand-off of the word approve answered something else (\(result.answers))")
    }

    func testGeminiApproveWhenTheHandOffComesBeforeTheTranscript() throws {
        let result = try runGeminiApproval("/approve/asktoolfirst/speak")
        XCTAssertEqual(result.answers, ["Allowed once"], "the hand-off of the word approve answered something else (\(result.answers))")
    }

    func testGeminiApproveWhenGeminiAnswersItselfToo() throws {
        let result = try runGeminiApproval("/approve/selfreply/speak")
        XCTAssertEqual(result.answers, ["Allowed once"], "Gemini's own reply consumed the answer (\(result.answers))")
    }

    /// A Gemini that stays silent about a "[System]" note still gets the approval announced.
    func testGeminiApproveWhenSystemNotesAreIgnored() throws {
        let result = try runGeminiApproval("/approve/plain/ignore")
        XCTAssertEqual(result.answers, ["Allowed once"], "the approval was not announced in a way Gemini voices (\(result.answers))")
    }
}
