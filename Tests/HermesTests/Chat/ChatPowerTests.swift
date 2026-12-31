import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

private func entry(
    _ command: String,
    kind: SlashSuggestion.Kind = .command,
    category: String? = "Session",
    mode: SlashArgumentMode? = nil,
    disposition: String? = nil,
    usage: Int = 0,
    origin: String? = nil,
    alias: Bool = false
) -> CommandCatalog.Entry {
    CommandCatalog.Entry(
        command: command, description: "desc of \(command)", category: category, kind: kind, argumentMode: mode,
        desktopDisposition: disposition, usage: usage, origin: origin, isAlias: alias
    )
}

private let catalog = CommandCatalog(entries: [
    entry("/new"), entry("/reset", alias: true), entry("/retry"), entry("/reasoning", mode: .options), entry("/undo", mode: .text),
    entry("/clear", disposition: "terminal"), entry("/model", disposition: "hidden"), entry("/btw", mode: .text),
    entry("/review", category: "Tools & Skills", mode: .text),
    entry("/work-log", kind: .skill, category: nil, usage: 5, origin: "hub"),
    entry("/apple-notes", kind: .skill, category: nil, usage: 0, origin: "bundled"),
    entry("/findmy", kind: .skill, category: nil, usage: 2, origin: "bundled"),
])

@Suite("Chat power – autocomplete")
struct AutocompleteTests {
    @Test("triggers: a leading slash command, an @ token at the end, never prose")
    func triggers() {
        #expect(ComposerTrigger.detect(in: "/re") == .slash(text: "/re"))
        #expect(ComposerTrigger.detect(in: "/reasoning h") == .slash(text: "/reasoning h"))
        #expect(ComposerTrigger.detect(in: "/") == .slash(text: "/"))
        #expect(ComposerTrigger.detect(in: "/usr/local") == nil)
        #expect(ComposerTrigger.detect(in: "hello /re") == nil)
        #expect(ComposerTrigger.detect(in: "/re\nmore") == nil)
        #expect(ComposerTrigger.detect(in: "look at @fi") == .mention(word: "@fi"))
        #expect(ComposerTrigger.detect(in: "@file:a/b") == .mention(word: "@file:a/b"))
        #expect(ComposerTrigger.detect(in: "mail me a@b.com") == nil)
        #expect(ComposerTrigger.detect(in: "look at @fi ") == nil)
        #expect(ComposerTrigger.detect(in: "plain") == nil)
    }

    @Test("browsing lists commands in catalog order without aliases, hidden or phone-unsupported ones; unused bundled skills stay out")
    func browsing() {
        let names = SlashRanking.suggestions(query: "", in: catalog).map(\.display)
        #expect(names == ["/new", "/retry", "/reasoning", "/undo", "/btw", "/review", "/work-log", "/findmy"])
    }

    @Test("searching ranks exact, prefix, word and substring; commands before skills; aliases only when typed exactly")
    func searching() {
        #expect(SlashRanking.suggestions(query: "re", in: catalog).map(\.display) == ["/reasoning", "/retry", "/review"])
        #expect(SlashRanking.suggestions(query: "reset", in: catalog).map(\.display) == ["/reset"])
        #expect(!SlashRanking.suggestions(query: "res", in: catalog).map(\.display).contains("/reset"), "an alias prefix is hidden")
        let notes = SlashRanking.suggestions(query: "notes", in: catalog).map(\.display)
        #expect(notes == ["/apple-notes"], "a never-used skill is found by search")
        #expect(SlashRanking.suggestions(query: "log", in: catalog).map(\.display) == ["/work-log"])
        #expect(SlashRanking.suggestions(query: "ndo", in: catalog).map(\.display) == ["/undo"], "subsequence matches rank last")
        #expect(SlashRanking.suggestions(query: "clear", in: catalog).isEmpty, "terminal-only commands are hidden")
        #expect(SlashRanking.suggestions(query: "btw", in: catalog).map(\.display) == ["/btw"], "the side question is handled")
        #expect(SlashRanking.suggestions(query: "reload-mcp", in: catalog).isEmpty, "unhandled commands stay hidden")
        #expect(SlashRanking.suggestions(query: "zzz", in: catalog).isEmpty)
    }

    @Test("match scores")
    func scores() {
        #expect(SlashRanking.match("undo", in: "undo") == 100)
        #expect(SlashRanking.match("un", in: "undo") == 80)
        #expect(SlashRanking.match("notes", in: "apple-notes") == 60)
        #expect(SlashRanking.match("ndo", in: "undo") == 40)
        #expect(SlashRanking.match("uo", in: "undo") == 20)
        #expect(SlashRanking.match("x", in: "undo") == 0)
    }

    @Test("usage hints and summaries come out of the description")
    func hints() {
        let item = ComposerSuggestion(
            title: "/undo", detail: "Back up N user turns (default 1) (usage: /undo [N])", kind: .command, insertion: "/undo",
            continuesWithSpace: true
        )
        #expect(item.usageHint == "[N]")
        #expect(item.summary == "Back up N user turns (default 1)")
        let plain = ComposerSuggestion(title: "/new", detail: "Start", kind: .command, insertion: "/new", continuesWithSpace: false)
        #expect(plain.usageHint == nil && plain.summary == "Start")
    }

    @MainActor
    private func model(_ gateway: FakeGateway) -> ComposerSuggestionsModel {
        ComposerSuggestionsModel(
            service: gateway, scope: { .init(runtimeID: "rt1", profile: nil) }, sleep: { _ in }, debounce: .zero
        )
    }

    @MainActor
    @Test("typing a slash loads the catalog once, filters locally and inserts a command with its argument space")
    func slashFlow() async {
        let gateway = FakeGateway()
        gateway.chat.update { $0.catalog = catalog }
        let suggestions = model(gateway)
        suggestions.draftChanged("/re")
        #expect(await eventually { suggestions.items.map(\.title) == ["/reasoning", "/retry", "/review"] })
        suggestions.draftChanged("/rea")
        #expect(suggestions.items.map(\.title) == ["/reasoning"], "answered from the cached catalog")
        #expect(gateway.calls.filter { $0.hasPrefix("catalog(") }.count == 1)
        let reasoning = suggestions.items[0]
        #expect(suggestions.accepted(reasoning, in: "/rea") == "/reasoning ")
        suggestions.draftChanged("/")
        let retry = suggestions.items.first { $0.title == "/retry" }!
        #expect(suggestions.accepted(retry, in: "/") == "/retry", "a command without arguments gets no space")
        suggestions.draftChanged("plain text")
        #expect(suggestions.items.isEmpty)
    }

    @MainActor
    @Test("argument completions come from the server and replace from the column it names")
    func argumentFlow() async {
        let gateway = FakeGateway()
        gateway.chat.update {
            $0.catalog = catalog
            $0.slashCompletions["/reasoning h"] = SlashCompletions(
                items: [
                    SlashSuggestion(text: "high", display: "high", kind: .option),
                    SlashSuggestion(text: "hide", display: "hide", kind: .option),
                ],
                replaceFrom: 11
            )
        }
        let suggestions = model(gateway)
        suggestions.draftChanged("/reasoning h")
        #expect(await eventually { suggestions.items.count == 2 })
        #expect(suggestions.items.map(\.kind) == [.option, .option])
        #expect(suggestions.accepted(suggestions.items[0], in: "/reasoning h") == "/reasoning high")
    }

    @MainActor
    @Test("@ references come from complete.path; a folder keeps going, a file ends with a space")
    func mentionFlow() async {
        let gateway = FakeGateway()
        gateway.chat.update {
            $0.pathCompletions["@fi"] = [
                PathSuggestion(text: "@folder:src/", display: "src/", meta: "dir"),
                PathSuggestion(text: "@file:README.md", display: "README.md", meta: ""),
                PathSuggestion(text: "@file:", display: "@file:", meta: "attach file"),
            ]
        }
        let suggestions = model(gateway)
        suggestions.draftChanged("look at @fi")
        #expect(await eventually { suggestions.items.count == 3 })
        #expect(suggestions.items.map(\.kind) == [.folder, .file, .reference])
        #expect(suggestions.accepted(suggestions.items[0], in: "look at @fi") == "look at @folder:src/")
        #expect(suggestions.accepted(suggestions.items[1], in: "look at @fi") == "look at @file:README.md ")
        #expect(suggestions.accepted(suggestions.items[2], in: "look at @fi") == "look at @file:")
    }

    @MainActor
    @Test("a dismissed list stays hidden until the draft changes")
    func dismiss() async {
        let gateway = FakeGateway()
        gateway.chat.update { $0.catalog = catalog }
        let suggestions = model(gateway)
        suggestions.draftChanged("/re")
        #expect(await eventually { !suggestions.items.isEmpty })
        suggestions.dismiss(draft: "/re")
        #expect(suggestions.items.isEmpty)
        suggestions.draftChanged("/re")
        #expect(suggestions.items.isEmpty)
        suggestions.draftChanged("/ret")
        #expect(await eventually { suggestions.items.map(\.title) == ["/retry"] })
    }

    @Test("typed commands split like the server splits them")
    func commandLine() {
        #expect(SlashCommandLine("/undo 2") == SlashCommandLine("/UNDO   2 "))
        #expect(SlashCommandLine("/undo 2")?.argument == "2")
        #expect(SlashCommandLine("/reset")?.canonicalName == "new")
        #expect(SlashCommandLine("/compact the build")?.canonicalName == "compress")
        #expect(SlashCommandLine("/goal fix\n\nthe leak")?.argument == "fix\n\nthe leak")
        #expect(SlashCommandLine("/usr/local") == nil)
        #expect(SlashCommandLine("/") == nil)
        #expect(SlashCommandLine("run /clean") == nil)
        let terminal = SlashCommandLine.unavailableMessage(command: "/clear", disposition: "terminal")
        #expect(terminal == "/clear is only available in the terminal interface.")
    }
}

@MainActor
@Suite("Chat power – busy sends, queue, rewind, undo")
struct ChatPowerFlowTests {
    private func harness(
        running: Bool = false, history: [RawMessage] = Fixture.history(), configure: @escaping (FakeGateway) -> Void = { _ in }
    ) async -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: history) { _, gateway in
            gateway.update { $0.resumeRunning = running }
            configure(gateway)
        }
        await harness.start()
        return harness
    }

    private func twoTurns() -> [RawMessage] {
        Fixture.history() + [
            RawMessage(rowID: 3, role: .user, content: "second", timestamp: Date(timeIntervalSince1970: 3)),
            RawMessage(rowID: 4, role: .assistant, content: "Second reply.", timestamp: Date(timeIntervalSince1970: 4)),
        ]
    }

    @Test("what a mid-turn send does: the preference, but attachments, a blocked turn and Add to Queue always queue")
    func busyDelivery() {
        func delivery(
            _ behavior: BusySendBehavior, forced: Bool = false, attachments: Bool = false, blocked: Bool = false
        ) -> BusyDelivery {
            ChatViewModel.busyDelivery(behavior: behavior, forceQueue: forced, hasAttachments: attachments, isBlocked: blocked)
        }
        #expect(delivery(.deliverNow) == .steer)
        #expect(delivery(.addToQueue) == .queue)
        #expect(delivery(.deliverNow, forced: true) == .queue)
        #expect(delivery(.deliverNow, attachments: true) == .queue)
        #expect(delivery(.deliverNow, blocked: true) == .queue)
        #expect(delivery(.addToQueue, forced: true, attachments: true, blocked: true) == .queue)
    }

    @Test("the preference defaults to delivering now, persists, and ignores an unknown stored word")
    func busySendPreference() {
        let defaults = TestDefaults.make()
        #expect(Preferences(defaults: defaults).busySend == .deliverNow)
        Preferences(defaults: defaults).busySend = .addToQueue
        #expect(Preferences(defaults: defaults).busySend == .addToQueue)
        defaults.set("interrupt", forKey: "preferences.busySend")
        #expect(Preferences(defaults: defaults).busySend == .deliverNow)
    }

    @Test("Send mid-turn delivers now by default: it steers, and the row says steering until the turn takes it")
    func steerSend() async {
        let h = await harness(running: true)
        defer { h.stop() }
        #expect(h.model.isRunning)
        h.model.composer.draft = "mention bananas"
        h.model.send()
        #expect(await eventually { h.model.transcript.lastUser?.delivery == .steering })
        #expect(h.gateway.calls.contains("steer(rt-s1,mention bananas)"))
        #expect(h.model.controls.queue.isEmpty)
    }

    @Test("a steer that finds the turn gone is sent as an ordinary message")
    func steerRejected() async {
        let h = await harness(running: true) { $0.chat.update { $0.correction = .rejected } }
        defer { h.stop() }
        h.model.composer.draft = "late"
        h.model.send()
        #expect(await h.waitForCall("submit(rt-s1,late)"))
        #expect(await eventually { h.model.transcript.lastUser?.delivery == .sent })
    }

    @Test("with \"Adds to queue\" Send keeps the message on the device; it goes when the turn ends; edit and delete work")
    func queue() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.preferences.busySend = .addToQueue
        h.model.composer.draft = "first queued"
        h.model.send()
        h.model.composer.draft = "second queued"
        h.model.send()
        #expect(h.model.controls.queue.map(\.text) == ["first queued", "second queued"])
        #expect(!h.gateway.calls.contains { $0.hasPrefix("submit(") || $0.hasPrefix("steer(") }, "nothing is sent mid-turn")
        #expect(h.model.transcript.userTexts == ["List two fruits"], "queued messages are not in the transcript yet")

        let second = h.model.controls.queue[1].id
        h.model.editQueued(second)
        #expect(h.model.composer.draft == "second queued")
        #expect(h.model.controls.queue.count == 1)

        h.emit(.messageComplete(MessageCompletion(text: "done", status: .complete)), runtimeID: "rt-s1")
        #expect(await h.waitForCall("submit(rt-s1,first queued)"))
        #expect(await eventually { h.model.controls.queue.isEmpty })
    }

    @Test("Add to Queue queues whatever the preference says; a typed command is not queued")
    func queueButton() async {
        let h = await harness(running: true)
        defer { h.stop() }
        #expect(h.preferences.busySend == .deliverNow)
        h.model.composer.draft = "for later"
        #expect(h.model.composer.canQueue)
        h.model.queueDraft()
        #expect(h.model.controls.queue.map(\.text) == ["for later"])
        #expect(h.model.composer.draft.isEmpty)
        #expect(!h.gateway.calls.contains { $0.hasPrefix("steer(") || $0.hasPrefix("submit(") })

        h.model.composer.draft = "/btw which file?"
        #expect(!h.model.composer.canQueue, "a slash command runs at once and cannot wait")
        h.model.queueDraft()
        #expect(h.model.controls.queue.count == 1)
        #expect(h.model.composer.draft == "/btw which file?")

        h.model.composer.draft = "/usr/local is full"
        #expect(h.model.composer.canQueue, "a path is prose")
    }

    @Test("a queued message the turn did not outlive is sent at once")
    func queueAfterTurnEnded() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.emit(.messageComplete(MessageCompletion(text: "done", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
        h.model.composer.draft = "too late to wait"
        h.model.sendWhileBusy(forceQueue: true)
        #expect(await h.waitForCall("submit(rt-s1,too late to wait)"))
        #expect(await eventually { h.model.controls.queue.isEmpty })
    }

    @Test("Send now steers a queued message into the running turn, and sends it plainly once the turn is over")
    func sendQueuedNow() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "urgent"
        h.model.queueDraft()
        h.model.composer.draft = "calm"
        h.model.queueDraft()
        let urgent = h.model.controls.queue[0].id
        h.model.sendQueuedNow(urgent)
        #expect(await eventually { h.model.transcript.lastUser?.text == "urgent" && h.model.transcript.lastUser?.delivery == .steering })
        #expect(h.gateway.calls.contains("steer(rt-s1,urgent)"))
        #expect(h.model.controls.queue.map(\.text) == ["calm"])

        // The turn is stopped (the queue pauses): Send now sends it as an ordinary message.
        h.model.stop()
        h.emit(.messageComplete(MessageCompletion(text: "", status: .interrupted)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
        #expect(h.model.controls.isQueuePaused)
        h.model.sendQueuedNow(h.model.controls.queue[0].id)
        #expect(await h.waitForCall("submit(rt-s1,calm)"))
        #expect(h.model.controls.queue.isEmpty)
    }

    @Test("Stop pauses the queue; Resume sends the next message once the turn is over")
    func stopPausesQueue() async {
        let h = await harness(running: true)
        defer { h.stop() }
        h.model.composer.draft = "later"
        h.model.queueDraft()
        h.model.stop()
        #expect(h.model.controls.isQueuePaused)
        h.emit(.messageComplete(MessageCompletion(text: "", status: .interrupted)), runtimeID: "rt-s1")
        #expect(await eventually { !h.model.isRunning })
        #expect(!h.gateway.calls.contains { $0.hasPrefix("submit(") })
        h.model.resumeQueue()
        #expect(await h.waitForCall("submit(rt-s1,later)"))
    }

    @Test("the queue sends one message at a time: while the server holds the last one for its next turn, the rest wait")
    func drainWaitsForTheServerHeldMessage() async {
        let h = await harness(running: true) {
            $0.update { $0.submitResult = .success(SubmitReceipt(status: .queued, userRowID: nil)) }
        }
        defer { h.stop() }
        h.model.composer.draft = "first"
        h.model.queueDraft()
        h.model.composer.draft = "second"
        h.model.queueDraft()
        #expect(h.model.isRunning)
        #expect(h.model.controls.queue.map(\.text) == ["first", "second"])
        h.emit(.messageComplete(MessageCompletion(text: "done", status: .complete)), runtimeID: "rt-s1")
        #expect(await h.waitForCall("submit(rt-s1,first)"))
        #expect(await eventually { h.model.transcript.lastUser?.delivery == .queued })
        for _ in 0..<5 { await drainMainActor() }
        #expect(!h.gateway.calls.contains("submit(rt-s1,second)"), "the server still holds the first one")
        #expect(h.model.controls.queue.map(\.text) == ["second"])

        // The server starts the held message: the turn runs, and the next queued message goes out when it ends.
        h.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: nil)) }
        h.emit(.messageStart(turnID: "t2"), runtimeID: "rt-s1")
        #expect(await eventually { h.model.transcript.lastUser?.delivery == .sent })
        h.emit(.messageComplete(MessageCompletion(text: "done", status: .complete)), runtimeID: "rt-s1")
        #expect(await h.waitForCall("submit(rt-s1,second)"))
    }

    @Test("Edit & Resend rewinds before the message and sends the new text; later turns need confirmation")
    func editResend() async {
        let h = await harness(history: twoTurns())
        defer { h.stop() }
        h.model.beginEdit(itemID: "row-1")
        #expect(await eventually { h.model.controls.editing?.rowID == 1 })
        #expect(h.model.composer.draft == "List two fruits")
        h.model.composer.draft = "List three fruits"
        h.model.send()
        #expect(h.model.controls.confirmation == .rewind(
            RewindRequest(kind: .edit, itemID: "row-1", rowID: 1, text: "List three fruits", keptAttachments: []), laterTurns: 1
        ))
        #expect(h.model.transcript.userTexts == ["List two fruits", "second"], "nothing changes before the user agrees")
        guard let confirmation = h.model.controls.confirmation else { return }
        h.model.confirm(confirmation)
        #expect(await h.waitForCall("rewind("))
        #expect(h.gateway.calls.contains("rewind(rt-s1,1,true,List three fruits)"))
        #expect(await eventually { h.model.transcript.userTexts == ["List three fruits"] })
        #expect(h.model.controls.editing == nil)
    }

    @Test("Regenerate of the last reply sends the same text truncating before it, without a confirmation")
    func regenerate() async {
        let h = await harness(history: twoTurns())
        defer { h.stop() }
        h.model.requestRegenerate(fromItem: "row-4")
        #expect(await h.waitForCall("rewind("))
        #expect(h.gateway.calls.contains("rewind(rt-s1,3,false,second)"))
        #expect(h.model.controls.confirmation == nil)
        #expect(await eventually { h.model.transcript.userTexts == ["List two fruits", "second"] })
        #expect(h.model.transcript.assistantTexts == ["Apple and pear."], "the old reply is gone")
    }

    @Test("a regenerated turn shows its status line together with the new message, not when the server announces the turn")
    func regenerateShowsStatusAtOnce() async {
        let gate = AsyncGate()
        let h = await harness(history: twoTurns()) { gateway in
            gateway.chat.update { $0.rewindGate = gate }
        }
        defer { h.stop() }
        #expect(!h.model.showsStatusLine, "an idle chat shows none")
        h.model.requestRegenerate(fromItem: "row-4")
        #expect(await h.waitForCall("rewind("))
        #expect(h.model.transcript.userTexts == ["List two fruits", "second"])
        #expect(h.model.transcript.assistantTexts == ["Apple and pear."], "the old reply is already gone")
        #expect(h.model.showsStatusLine, "its place is taken by the status line at once")
        gate.open()
        #expect(await eventually { !h.model.controls.isRewinding })
        #expect(h.model.showsStatusLine, "and it stays through the acknowledgement")
    }

    @Test("a refused rewind restores the transcript and says why")
    func rewindRefused() async {
        let h = await harness(history: twoTurns()) { gateway in
            gateway.chat.update { $0.rewindResult = .failure(GatewayError.rpc(code: 4009, message: "session busy")) }
        }
        defer { h.stop() }
        h.model.requestRegenerate(fromItem: "row-4")
        #expect(await eventually { h.model.errorMessage != nil })
        #expect(h.model.errorMessage?.hasPrefix("Regenerate failed") == true)
        #expect(h.model.transcript.userTexts == ["List two fruits", "second"])
        #expect(h.model.transcript.assistantTexts == ["Apple and pear.", "Second reply."])
    }

    /// A stored picture lies where the server keeps what it was given (v1.1.2: `cache/documents`), and a submit that names it
    /// there is refused `invalid_params` — after the rewind has already cut the message away. So it is uploaded again.
    @Test("Regenerate uploads the message's picture again instead of naming the old file on the host")
    func regenerateWithPicture() async {
        let h = await pictureHarness()
        defer { h.stop() }
        h.model.requestRegenerate(fromItem: "row-4")
        #expect(await h.waitForCall("rewind("))
        let calls = h.gateway.calls
        let upload = calls.firstIndex { $0 == "attachImage(rt-s1,upload_a.png)" }
        let rewind = calls.firstIndex { $0.hasPrefix("rewind(") }
        #expect(upload != nil && rewind != nil && (upload ?? 0) < (rewind ?? 0), "uploaded before the chat is cut: \(calls)")
    }

    @Test("a picture that cannot be read back stops the rewind before anything is cut")
    func regenerateWithLostPicture() async {
        let h = await pictureHarness()
        defer { h.stop() }
        h.dashboard.update { $0.mediaResult = .failure(DashboardError.notFound) }
        h.model.requestRegenerate(fromItem: "row-4")
        #expect(await eventually { h.model.errorMessage != nil })
        #expect(!h.gateway.calls.contains { $0.hasPrefix("rewind(") })
        #expect(h.model.transcript.userTexts == ["List two fruits", "look at this"])
    }

    private func pictureHarness() async -> ChatHarness {
        let h = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history() + [
            RawMessage(
                rowID: 3, role: .user, content: "look at this\n@image:/home/cache/documents/upload_a.png",
                timestamp: Date(timeIntervalSince1970: 3)
            ),
            RawMessage(rowID: 4, role: .assistant, content: "A cat.", timestamp: Date(timeIntervalSince1970: 4)),
        ])
        h.dashboard.update { $0.mediaResult = .success(Data([0x89, 0x50, 0x4E, 0x47])) }
        await h.start()
        return h
    }

    @Test("the error row's Retry regenerates the last turn instead of adding a duplicate message")
    func retryLastTurn() async {
        let h = await harness(history: twoTurns())
        defer { h.stop() }
        h.model.retryLastTurn()
        #expect(await h.waitForCall("rewind("))
        #expect(h.model.transcript.userTexts == ["List two fruits", "second"])
    }

    @Test("undo asks first, drops the last turn, and puts its text back into the composer")
    func undo() async {
        let h = await harness(history: twoTurns())
        defer { h.stop() }
        h.model.requestUndo()
        #expect(h.model.controls.confirmation == .undo(removing: 1))
        guard let confirmation = h.model.controls.confirmation else { return }
        h.model.confirm(confirmation)
        #expect(await eventually { h.model.composer.draft == "second" })
        #expect(h.gateway.calls.filter { $0.hasPrefix("undo(") }.count == 1)
        #expect(h.model.transcript.userTexts == ["List two fruits"])
    }

    @Test("rewinding is not offered while a turn runs")
    func noRewindWhileRunning() async {
        let h = await harness(running: true, history: twoTurns())
        defer { h.stop() }
        #expect(!h.model.canRewind)
        h.model.requestRegenerate(fromItem: "row-4")
        h.model.requestUndo()
        #expect(h.model.controls.confirmation == nil)
        #expect(!h.gateway.calls.contains { $0.hasPrefix("rewind(") })
    }

    @Test("compress reloads the transcript when it changed and reports the server's summary")
    func compress() async {
        let h = await harness(history: twoTurns()) { gateway in
            gateway.chat.update { $0.compression = CompressionResult(headline: "Compressed: 4 → 2", removedMessages: 2) }
        }
        defer { h.stop() }
        await h.model.compress(focus: "fruit")
        #expect(h.gateway.calls.contains("compress(rt-s1,fruit)"))
        #expect(h.model.controls.notice == "Compressed: 4 → 2")
        #expect(!h.model.controls.isCompressing)
    }

    @Test("branching opens the child chat on top of this one")
    func branch() async {
        let h = await harness(history: twoTurns())
        defer { h.stop() }
        await h.model.branchChat()
        guard case let .push(.session(summary))? = h.model.controls.navigation else {
            Issue.record("a push was expected")
            return
        }
        #expect(summary.id == "stored-branch")
        #expect(summary.forkParentID == h.model.storedSessionID, "the child knows where it was branched from")
        #expect(summary.forkParentID != nil)
        #expect(h.gateway.calls.contains("branch(rt-s1,nil)"))
    }

    @Test("the child chat's history is in the cache before it is pushed, so its first frame shows it")
    func branchHistoryIsCachedBeforeThePush() async {
        let h = await harness(history: twoTurns())
        defer { h.stop() }
        let key = SessionKey(id: "stored-branch", profile: nil)
        #expect(h.context.transcripts.history(for: key) == nil)
        await h.model.branchChat()
        guard case .push? = h.model.controls.navigation else {
            Issue.record("a push was expected")
            return
        }
        #expect(h.dashboard.calls.contains("messages(stored-branch)"))
        #expect(h.context.transcripts.history(for: key)?.rows.count == twoTurns().count)
    }

    @Test("meter: the breakdown wins once it knows the window; usage events fill in until then")
    func meter() async {
        let h = await harness()
        defer { h.stop() }
        h.emit(.sessionInfo(model: "m", provider: nil, running: nil), runtimeID: "rt-s1")
        #expect(h.model.controls.meter == nil)
        h.model.controls.apply(usage: SessionUsage(calls: 1, contextUsed: 10_000, contextMax: 100_000, contextPercent: 10))
        #expect(h.model.controls.meter?.percent == 10)
        h.model.controls.apply(usage: SessionUsage(calls: 2))
        #expect(h.model.controls.meter?.used == 10_000, "counters without a window keep the last window")
        let breakdown = ContextBreakdown(
            categories: [], contextUsed: 20_000, contextMax: 100_000, contextPercent: 20, isEstimate: true
        )
        h.model.controls.apply(breakdown: breakdown)
        #expect(h.model.controls.meter?.tokensLabel == "~20K / 100K")
    }

    @Test("meter: the server builds a resumed session's agent after the resume answered, so session.info asks for the window again")
    func meterIsAskedAgainWhenTheAgentIsReady() async {
        let h = await harness()
        defer { h.stop() }
        #expect(await eventually { h.gateway.calls.contains("contextBreakdown(rt-s1)") })
        #expect(h.model.controls.meter == nil, "the attach's answer was all zeros: the agent was not built yet")
        #expect(h.model.showsContextGauge, "a chat with a session holds the gauge's slot without a reading")
        h.gateway.chat.update {
            $0.breakdown = ContextBreakdown(categories: [], contextUsed: 13_000, contextMax: 256_000, contextPercent: 5, isEstimate: true)
        }
        h.emit(.sessionInfo(model: "m", provider: nil, running: nil), runtimeID: "rt-s1")
        #expect(await eventually { h.model.controls.meter?.tokensLabel == "~13K / 256K" })
    }

    @Test("meter: session.info with a window already known does not ask the server again")
    func meterIsNotAskedAgainOnceKnown() async {
        let h = await harness()
        defer { h.stop() }
        #expect(await eventually { h.gateway.calls.contains("contextBreakdown(rt-s1)") })
        h.model.controls.apply(usage: SessionUsage(calls: 1, contextUsed: 10_000, contextMax: 100_000, contextPercent: 10))
        let before = h.gateway.calls.filter { $0.hasPrefix("contextBreakdown(") }.count
        h.emit(.sessionInfo(model: "m", provider: nil, running: nil), runtimeID: "rt-s1")
        h.emit(.sessionTitle(storedSessionID: nil, title: "After"), runtimeID: "rt-s1")
        #expect(await eventually { h.model.title == "After" })
        #expect(h.gateway.calls.filter { $0.hasPrefix("contextBreakdown(") }.count == before)
    }

    @Test("meter: an answer without a window that comes late does not erase the window a later one gave")
    func aZeroBreakdownDoesNotEraseTheWindow() async {
        let h = await harness()
        defer { h.stop() }
        let known = ContextBreakdown(categories: [], contextUsed: 20_000, contextMax: 100_000, contextPercent: 20, isEstimate: false)
        h.model.controls.apply(breakdown: known)
        h.model.controls.apply(
            breakdown: ContextBreakdown(categories: [], contextUsed: 0, contextMax: 0, contextPercent: 0, isEstimate: false)
        )
        #expect(h.model.controls.meter?.percent == 20)
        #expect(h.model.controls.breakdown == known)
    }

    @Test("typed commands: /undo N validates, /steer needs text, a skill sends its body but shows the invocation")
    func commands() async {
        let h = await harness(history: twoTurns()) { gateway in
            gateway.chat.update {
                $0.slashOutcome = .skill(message: "[SKILL BODY]", display: "/work fix it", name: "work")
            }
        }
        defer { h.stop() }
        await h.model.runCommand(SlashCommandLine("/undo x")!)
        #expect(h.model.controls.notice == "Usage: /undo [N]")
        await h.model.runCommand(SlashCommandLine("/steer")!)
        #expect(h.model.controls.notice == "Usage: /steer <message>")
        await h.model.runCommand(SlashCommandLine("/work fix it")!)
        #expect(await h.waitForCall("submit(rt-s1,[SKILL BODY])"))
        #expect(h.model.transcript.userTexts.last == "/work fix it")
        await h.model.runCommand(SlashCommandLine("/new")!)
        #expect(h.model.controls.navigation == .replaceWithNewChat)
    }
}
