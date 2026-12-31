import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

@MainActor
@Suite("ChatViewModel")
struct ChatViewModelTests {
    // MARK: Opening

    @Test("an existing session resumes on the gateway and loads its stored transcript")
    func opensExistingSession() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }

        #expect(harness.gateway.calls.contains("resume(s1)"))
        #expect(harness.dashboard.calls.contains("messages(s1)"))
        #expect(harness.model.transcript.userTexts == ["List two fruits"])
        #expect(harness.model.transcript.assistantTexts == ["Apple and pear."])
        #expect(harness.model.title == "List two fruits")
        #expect(harness.model.storedSessionID == "s1")
        #expect(harness.model.modelSubtitle == "Test Model", "the live session's model replaces the list row's")
    }

    @Test("a resumed session that is mid-turn shows the running state")
    func resumeRunning() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = true }
        }
        await harness.start()
        defer { harness.stop() }

        #expect(harness.model.isRunning)
        #expect(harness.model.composer.primaryAction == .stop)
    }

    @Test("opening failures surface as a failed phase that can be retried")
    func openFailureCanRetry() async {
        let harness = ChatHarness(target: .session(Fixture.summary())) { _, gateway in
            gateway.update { $0.resumeError = GatewayError.timeout(method: "session.resume") }
        }
        await harness.start(expecting: .failed("Hermes didn't respond in time."))
        defer { harness.stop() }

        harness.gateway.update { $0.resumeError = nil }
        await harness.model.attach()
        #expect(harness.model.phase == .ready)
    }

    @Test("a new chat touches nothing until the first send, then creates a visible session")
    func newChatCreatesLazily() async throws {
        let harness = ChatHarness(target: .newChat(profile: "default"))
        #expect(harness.sessionsCreated == 0)
        await harness.start()
        defer { harness.stop() }
        #expect(!harness.gateway.calls.contains { $0.hasPrefix("create") || $0.hasPrefix("resume") })

        harness.model.composer.draft = "Reply with exactly: pong"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))

        #expect(harness.gateway.calls.contains("create(default,nil,false)"))
        #expect(harness.sendCalls.last == "submit(rt1,Reply with exactly: pong)")
        #expect(harness.sessionsCreated == 1)
        #expect(harness.model.storedSessionID == "stored1")
        #expect(harness.model.composer.draft.isEmpty)
        let sent = try #require(harness.model.transcript.lastUser)
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        #expect(sent.text == "Reply with exactly: pong")
    }

    @Test("two quick sends in a new chat create exactly one session")
    func overlappingSendsCreateOnce() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "one"
        harness.model.send()
        harness.model.composer.draft = "two"
        harness.model.send()
        #expect(await eventually { harness.gateway.calls.filter { $0.hasPrefix("submit(") }.count == 2 })

        #expect(harness.gateway.calls.filter { $0.hasPrefix("create(") }.count == 1)
        #expect(harness.gateway.calls.filter { $0.hasPrefix("submit(") } == ["submit(rt1,one)", "submit(rt1,two)"])
    }

    @Test("a bot with a Bot Chat resumes it; a bot without one creates a hidden 'Bot Chat' on first send")
    func botChat() async {
        let resumed = ChatHarness(target: .bot(Fixture.bot(canonical: "canon-1")), history: Fixture.history())
        await resumed.start()
        #expect(resumed.gateway.calls.contains("resume(canon-1)"))
        #expect(!resumed.model.canManageSession)
        resumed.stop()

        let created = ChatHarness(target: .bot(Fixture.bot(name: "writer")))
        await created.start()
        defer { created.stop() }
        #expect(!created.gateway.calls.contains { $0.hasPrefix("create") })
        created.model.composer.draft = "hi"
        created.model.send()
        #expect(await created.waitForCall("submit("))
        #expect(created.gateway.calls.contains("create(writer,Bot Chat,true)"))
    }

    // MARK: Sending

    @Test("attachments upload before the prompt; file refs are appended to the text")
    func sendWithAttachments() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "Look at these"
        harness.model.composer.add(Fixture.image("a.jpg"))
        harness.model.composer.add(Fixture.file("note.txt"))
        harness.model.send()
        #expect(await harness.waitForCall("submit("))

        let calls = harness.sendCalls.filter { !$0.hasPrefix("create") }
        #expect(calls == [
            "attachImage(rt1,a.jpg)",
            "attachFile(rt1,note.txt)",
            "submit(rt1,Look at these\n\n@file:/host/attachments/note.txt)",
        ])
        let message = harness.model.transcript.lastUser
        #expect(message?.attachments.map(\.kind) == [.image, .file])
        #expect(message?.attachments.first?.localPreview == Data([1, 2, 3]), "the image itself, not the 160 px thumbnail")
        #expect(harness.model.composer.attachments.isEmpty)
    }

    @Test("an image without text sends Desktop's default prompt")
    func imageOnlyPrompt() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.add(Fixture.image())
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        #expect(harness.sendCalls.last == "submit(rt1,\(ChatViewModel.imageOnlyPrompt))")
    }

    @Test("a failed submit marks the message failed, restores the draft and un-stages images")
    func submitFailureRestoresDraft() async {
        let harness = ChatHarness(target: .newChat(profile: nil)) { _, gateway in
            gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        }
        await harness.start()
        defer { harness.stop() }

        let image = Fixture.image()
        harness.model.composer.draft = "important words"
        harness.model.composer.add(image)
        harness.model.send()

        #expect(await eventually {
            if case .failed = harness.model.transcript.lastUser?.delivery { true } else { false }
        })
        #expect(harness.model.transcript.lastUser?.delivery
            == .failed("The message with your picture wasn't sent: Not connected to Hermes."))
        #expect(harness.model.composer.draft == "important words")
        #expect(harness.model.composer.attachments.map(\.id) == [image.id])
        #expect(harness.gateway.calls.contains("detachImage(/host/images/photo.jpg)"))
    }

    @Test("retrying a failed message resends it without leaving a duplicate in the composer")
    func retryAfterFailure() async throws {
        let harness = ChatHarness(target: .newChat(profile: nil)) { _, gateway in
            gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        }
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "again please"
        harness.model.send()
        #expect(await eventually { harness.model.composer.draft == "again please" })
        let failed = try #require(harness.model.transcript.lastUser)

        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 3)) }
        harness.model.retry(messageID: failed.id)
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        #expect(harness.model.composer.draft.isEmpty)
        #expect(harness.gateway.calls.filter { $0.hasPrefix("submit(") }.count == 2)
    }

    @Test("a queued receipt shows the message as queued")
    func queuedReceipt() async {
        let harness = ChatHarness(target: .newChat(profile: nil)) { _, gateway in
            gateway.update { $0.submitResult = .success(SubmitReceipt(status: .queued, userRowID: 2)) }
        }
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "later"
        harness.model.send()
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .queued })
    }

    @Test("an empty composer sends nothing")
    func emptySendIsNoop() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "   \n "
        harness.model.send()
        // Nothing was handed to the delivery pipeline at all, so there is nothing to wait for.
        #expect(harness.model.transcript.items.isEmpty)
        #expect(harness.model.sendCount == 0)
        #expect(harness.model.deliveryChain == nil)
        #expect(!harness.gateway.calls.contains { $0.hasPrefix("create") || $0.hasPrefix("submit") })
    }

    @Test("stop interrupts the live session")
    func stopInterrupts() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = true }
        }
        await harness.start()
        defer { harness.stop() }

        harness.model.stop()
        #expect(await harness.waitForCall("interrupt(rt-s1)"))
    }

    // MARK: Events

    @Test("events of another runtime session are ignored")
    func foreignEventsIgnored() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }

        harness.emit(.messageStart(turnID: nil), runtimeID: "someone-else")
        harness.emit(.messageDelta(text: "stray", segment: 0, turnID: nil), runtimeID: "someone-else")
        harness.emit(.sessionTitle(storedSessionID: "x", title: "Wrong"), runtimeID: "someone-else")
        harness.emit(.messageStart(turnID: nil), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "mine", segment: 0, turnID: nil), runtimeID: "rt-s1")
        harness.emit(.messageComplete(MessageCompletion(text: "mine", status: .complete)), runtimeID: "rt-s1")

        #expect(await eventually { !harness.model.isRunning && harness.model.transcript.assistantTexts.last == "mine" })
        #expect(!harness.model.transcript.assistantTexts.contains("stray"))
        #expect(harness.model.title == "List two fruits")
    }

    @Test("a streamed turn with reasoning, a tool and text settles into rows")
    func streamedTurn() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"

        harness.emit(.messageStart(turnID: "t"), runtimeID: rt)
        harness.emit(.reasoningDelta(text: "Let me "), runtimeID: rt)
        harness.emit(.reasoningDelta(text: "think."), runtimeID: rt)
        harness.emit(.toolStart(ToolStart(toolID: "c1", name: "terminal", context: "echo hi", args: nil)), runtimeID: rt)
        harness.emit(
            .toolComplete(ToolCompletion(toolID: "c1", name: "terminal", duration: 0.1, result: .object(["exit_code": .number(0)]))),
            runtimeID: rt
        )
        harness.emit(.messageDelta(text: "He", segment: 0, turnID: "t"), runtimeID: rt)
        harness.emit(.messageDelta(text: "llo", segment: 0, turnID: "t"), runtimeID: rt)
        harness.emit(.messageComplete(MessageCompletion(text: "Hello", status: .complete)), runtimeID: rt)

        #expect(await eventually { !harness.model.isRunning && harness.model.transcript.assistantTexts.last == "Hello" })
        let kinds = harness.model.contentRows.map { row -> String in
            switch row {
            case .user: "user"
            case .reasoning: "reasoning"
            case .tools: "tools"
            case .assistant: "assistant"
            default: "other"
            }
        }
        #expect(kinds == ["user", "assistant", "reasoning", "tools", "assistant"])
        guard case let .reasoning(block)? = harness.model.rows.dropFirst(2).first else {
            Issue.record("expected a reasoning row")
            return
        }
        #expect(block.text == "Let me think." && !block.isStreaming)
    }

    @Test("deltas wait for the coalescing interval, then are applied together and never lost")
    func deltasCoalesce() async {
        let gate = AsyncGate()
        let harness = ChatHarness(
            target: .session(Fixture.summary()), history: Fixture.history(), sleep: { _ in await gate.wait() }
        )
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"

        harness.emit(.messageStart(turnID: "t"), runtimeID: rt)
        let pieces = (0..<200).map { "w\($0) " }
        for piece in pieces { harness.emit(.messageDelta(text: piece, segment: 0, turnID: "t"), runtimeID: rt) }

        // Every event reached the view model, but none of the deltas is applied while the interval has not elapsed.
        #expect(await eventually { harness.model.eventCount == 201 })
        #expect(harness.model.transcript.assistantTexts == ["Apple and pear."])
        #expect(await eventually { gate.waiterCount == 1 }, "one flush is scheduled for the whole burst")

        gate.open()
        let expected = pieces.joined().trimmingCharacters(in: .whitespaces)
        #expect(await eventually { harness.model.transcript.assistantTexts.last?.trimmingCharacters(in: .whitespaces) == expected })
        guard case let .assistant(message)? = harness.model.transcript.items.last else {
            Issue.record("expected the streaming assistant bubble last")
            return
        }
        #expect(message.isStreaming)
    }

    @Test("session.title updates the live title and session.info the model")
    func titleAndModelUpdates() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }
        harness.model.composer.draft = "hi"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))

        harness.emit(.sessionTitle(storedSessionID: "stored1", title: "Greeting"), runtimeID: "rt1")
        harness.emit(.sessionInfo(model: "openai/gpt-5", provider: nil, running: nil), runtimeID: "rt1")
        #expect(await eventually { harness.model.title == "Greeting" })
        #expect(await eventually { harness.model.modelSubtitle == "GPT-5" })
    }

    @Test("an error completion adds a notice; its retry regenerates the last turn (drops the failed one) like Desktop")
    func errorNoticeAndRetry() async throws {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }

        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageComplete(MessageCompletion(text: "", status: .error, errorMessage: "Rate limited")), runtimeID: "rt-s1")
        #expect(await eventually {
            if case .notice? = harness.model.rows.last { true } else { false }
        })

        harness.model.retryLastTurn()
        #expect(await harness.waitForCall("rewind("))
        #expect(harness.sendCalls.last == "rewind(rt-s1,1,false,List two fruits)", "truncates from the user row 1, text unchanged")
        #expect(await eventually { harness.gateway.chat.state.withLock { $0.truncations } == [Truncation(rowID: 1, confirmedDeep: false)] })
        #expect(harness.model.transcript.userTexts == ["List two fruits"], "the turn is replaced, not duplicated")
        #expect(!harness.model.rows.contains { if case .notice = $0 { true } else { false } }, "the error goes with the dropped turn")
    }

    // MARK: Reconnect

    @Test("reconnecting re-resumes the session and refetches history")
    func reconnectRefetches() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        #expect(harness.gateway.calls.filter { $0 == "resume(s1)" }.count == 1)
        #expect(harness.model.isReconnecting == false)

        let lateRow = RawMessage(rowID: 3, role: .assistant, content: "While you were away", timestamp: Date(timeIntervalSince1970: 3))
        harness.dashboard.update { $0.messagesResult = .success(Fixture.history() + [lateRow]) }
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        #expect(await eventually { harness.model.isReconnecting && harness.model.composer.placeholder == "Reconnecting to Hermes…" })
        harness.gateway.setConnectionState(.connected)

        #expect(await eventually { harness.model.transcript.assistantTexts.contains("While you were away") })
        #expect(harness.gateway.calls.filter { $0 == "resume(s1)" }.count == 2)
        #expect(harness.dashboard.calls.filter { $0 == "messages(s1)" }.count == 2)
        #expect(!harness.model.isReconnecting)
    }

    // MARK: Server requests

    @Test("an approval request shows a card; answering forwards the choice and leaves a note")
    func approvalFlow() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.resumeRunning = true }
        }
        await harness.start()
        defer { harness.stop() }
        let request = Fixture.approval(session: "rt-s1")

        harness.gateway.request(.approval(request))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 1 })
        #expect(harness.model.rows.contains { if case .request = $0 { true } else { false } })
        #expect(!harness.model.showsStatusLine)

        harness.model.answer(request, choice: .session)
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })

        #expect(harness.gateway.state.withLock { $0.approvalAnswers.map { "\($0.id):\($0.choice.rawValue)" } } == ["srq-1:session"])
        let notes = harness.model.rows.compactMap { row -> String? in
            if case let .answered(note) = row { note.text } else { nil }
        }
        #expect(notes == ["Allowed for this session"])
    }

    @Test("requests for other sessions are ignored and server cancellations drop the card")
    func requestScoping() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }

        harness.gateway.request(.approval(Fixture.approval(id: "srq-other", session: "rt-other")))
        harness.gateway.request(.approval(Fixture.approval(id: "srq-mine", session: "rt-s1")))
        #expect(await eventually { harness.model.transcript.pendingRequests.map(\.id) == ["srq-mine"] })

        harness.emit(.requestCancelled(requestID: "srq-mine"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
    }

    @Test("clarify answers are forwarded; skipping sends nil")
    func clarifyFlow() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let request = ClarifyRequest(
            id: "srq-c", sessionID: "rt-s1",
            questions: [ClarifyQuestion(id: "q1", question: "Which?", choices: ["a", "b"], multiSelect: false)]
        )
        harness.gateway.request(.clarify(request))
        #expect(await eventually { harness.model.transcript.pendingRequests.count == 1 })

        harness.model.answer(request, answers: ["q1": "b"])
        #expect(await eventually { harness.model.transcript.pendingRequests.isEmpty })
        #expect(harness.gateway.state.withLock { $0.clarifyAnswers.first?.answers } == ["q1": "b"])
    }

    // MARK: Session management

    @Test("rename, pin and delete go through the dashboard with the stored id")
    func sessionManagement() async {
        let harness = ChatHarness(target: .session(Fixture.summary(title: nil, pinned: false)), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.title == "Untitled session")

        await harness.model.rename(to: "  Fruit list  ")
        #expect(harness.model.title == "Fruit list")
        await harness.model.rename(to: "")
        #expect(harness.model.title == "Untitled session")
        await harness.model.togglePinned()
        #expect(harness.model.isPinned)
        #expect(harness.model.requestDelete())
        #expect(harness.dashboard.calls.suffix(3) == ["rename(s1,Fruit list)", "rename(s1,nil)", "setPinned(true,s1)"])
        #expect(harness.deletedChats.keys == [SessionKey(id: "s1", profile: nil)])
    }

    @Test("a failed rename keeps the title and reports the error")
    func renameFailure() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        harness.dashboard.update { $0.mutationError = DashboardError.http(status: 409, detail: "Conflict") }

        await harness.model.rename(to: "Nope")
        #expect(harness.model.title == "List two fruits")
        #expect(harness.model.errorMessage == "Rename failed. Conflict")
        #expect(harness.model.requestDelete(), "a refused rename does not stop the chat from being handed over")
    }

    @Test("pins are local first: a refused server request shows no error and keeps the pin")
    func pinFailureIsSilent() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        let pins = harness.context.pins
        await harness.start()
        defer { harness.stop() }
        harness.dashboard.update { $0.mutationError = DashboardError.http(status: 403, detail: "permission_denied") }

        await harness.model.togglePinned()
        #expect(harness.model.isPinned)
        #expect(harness.model.errorMessage == nil)
        #expect(pins.effectivePinned(Fixture.summary()))
        #expect(harness.dashboard.calls.contains("setPinned(true,s1)"))

        await harness.model.togglePinned()
        #expect(!harness.model.isPinned)
        #expect(harness.model.errorMessage == nil)
        #expect(!pins.effectivePinned(Fixture.summary(pinned: true)), "the unpin hides a server pin the server would not release")

        await harness.model.togglePinned()
        #expect(pins.effectivePinned(Fixture.summary()), "the pin stays until a delete has really happened")
    }

    @Test("Delete hands the chat to the list (nothing is sent from the chat screen) and the screen closes")
    func deleteGoesThroughTheList() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }

        #expect(harness.model.requestDelete(), "the screen should close")
        #expect(harness.deletedChats.keys == [SessionKey(id: "s1", profile: nil)])
        #expect(!harness.dashboard.calls.contains("delete(s1)"), "the list sends it when its undo window ends")
    }

    @Test("a chat without a stored session has nothing to delete")
    func deleteNeedsAStoredSession() async {
        let harness = ChatHarness(target: .newChat(profile: nil, instance: 0, workspace: nil))
        #expect(!harness.model.requestDelete())
        #expect(harness.deletedChats.keys.isEmpty)
    }

    // MARK: Preferences

    @Test("hiding reasoning and tool activity filters rows, but failed tools always show")
    func preferenceFiltering() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"
        harness.emit(.messageStart(turnID: "t"), runtimeID: rt)
        harness.emit(.reasoningDelta(text: "hmm"), runtimeID: rt)
        harness.emit(.toolStart(ToolStart(toolID: "ok", name: "terminal", context: "ls")), runtimeID: rt)
        harness.emit(
            .toolComplete(ToolCompletion(toolID: "ok", name: "terminal", result: .object(["exit_code": .number(0)]))), runtimeID: rt
        )
        harness.emit(.toolStart(ToolStart(toolID: "bad", name: "terminal", context: "false")), runtimeID: rt)
        harness.emit(
            .toolComplete(ToolCompletion(toolID: "bad", name: "terminal", result: .object(["exit_code": .number(1)]))), runtimeID: rt
        )
        harness.emit(.messageComplete(MessageCompletion(text: "done", status: .complete)), runtimeID: rt)
        #expect(await eventually { !harness.model.isRunning && harness.model.transcript.assistantTexts.last == "done" })

        harness.preferences.showReasoning = false
        harness.preferences.showToolActivity = false
        let rows = harness.model.rows
        #expect(!rows.contains { if case .reasoning = $0 { true } else { false } })
        let toolRows = rows.compactMap { row -> [ToolActivity]? in
            if case let .tools(_, tools) = row { tools } else { nil }
        }
        #expect(toolRows.count == 1)
        #expect(toolRows.first?.map(\.id) == ["tool-bad"])
    }
}

// MARK: Uploads and what is counted as sent

extension ChatViewModelTests {
    @Test("every message that leaves is counted once; one the server refused is not")
    func sentMessagesAreCounted() async {
        let harness = ChatHarness(target: .newChat(profile: nil))
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "one"
        harness.model.send()
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        #expect(harness.sentMessages.ids == ["stored1"])

        harness.gateway.update { $0.submitResult = .failure(GatewayError.rpc(code: 4001, message: "invalid_params")) }
        harness.emit(.messageComplete(MessageCompletion(text: "ok", status: .complete)), runtimeID: "rt1")
        #expect(await eventually { !harness.model.isRunning })
        harness.model.composer.draft = "two"
        harness.model.send()
        #expect(await eventually { if case .failed = harness.model.lastUserDelivery { true } else { false } })
        #expect(harness.sentMessages.ids == ["stored1"])
    }

    @Test("a refused picture says why, on screen and in the diagnostics report, without the file's name")
    func refusedPictureSaysWhy() async throws {
        var reports: [UploadFailure] = []
        let harness = ChatHarness(
            target: .newChat(profile: nil),
            configure: { _, gateway in gateway.update { $0.attachImageError = GatewayError.rpc(code: 4001, message: "invalid_params") } },
            uploadFailed: { reports.append($0) }
        )
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.add(Fixture.image("holiday.jpg"))
        harness.model.composer.add(Fixture.image("second.jpg"))
        harness.model.send()

        #expect(await eventually { harness.model.errorMessage != nil })
        #expect(harness.model.errorMessage == "Picture 1 of 2 wasn't uploaded: Hermes refused it: invalid_params")
        let report = try #require(reports.first)
        #expect(report.stage == .upload && report.failed == 1)
        #expect(report.items == [.init(type: "image/jpeg", bytes: 3), .init(type: "image/jpeg", bytes: 3)])
        let json = try #require(String(bytes: try JSONEncoder().encode(report), encoding: .utf8))
        #expect(!json.contains("holiday"))
        #expect(!harness.gateway.calls.contains { $0.hasPrefix("submit(") })
    }
}
