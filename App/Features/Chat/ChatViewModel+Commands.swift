import Foundation
import HermesChat
import HermesCore

/// Typed slash commands. The phone runs its own actions for the commands that change the chat itself (like Desktop's
/// `use-prompt-actions/slash.ts`), everything else goes to the server (`slash.exec`, then `command.dispatch` for skills).
extension ChatViewModel {
    /// Runs `/name argument` typed in the composer. Slash commands never wait for the turn: they run at once, even mid-turn.
    func runCommand(_ line: SlashCommandLine) async {
        switch line.canonicalName {
        case "new":
            if case .bot = target {
                // A Bot Chat is one conversation that never resets (Desktop reroutes /new to /compact): fresh working
                // context, same conversation.
                guard !isRunning else { return notify("Stop the current reply first, then run /new.") }
                await compress(focus: nil)
                if errorMessage == nil { notify("This chat never resets, so it was compacted instead.") }
                return
            }
            controls.navigation = .replaceWithNewChat
        case "stop":
            stop()
        case "retry":
            guard lastSentUserMessage != nil else { return notify("Nothing to retry.") }
            guard !isRunning else { return notify("Stop the current reply first, then run /retry.") }
            retryLastTurn()
        case "undo":
            await runUndo(argument: line.argument)
        case "compress":
            guard !isRunning else { return notify("Stop the current reply first, then run /compress.") }
            await compress(focus: line.argument.isEmpty ? nil : line.argument)
        case "branch":
            await branchChat()
        case "steer":
            guard !line.argument.isEmpty else { return notify("Usage: /steer <message>") }
            sendTyped(line.argument, route: isRunning ? .steer : nil)
        case "queue":
            guard !line.argument.isEmpty else { return notify("Usage: /queue <message>") }
            sendTyped(line.argument, route: isRunning ? .queue : nil)
        case "btw":
            guard !line.argument.isEmpty else { return notify("Usage: /btw <question>") }
            composer.haptics.send()
            startSideTask(.aside, text: line.argument)
        case "bg":
            guard !line.argument.isEmpty else { return notify("Usage: /bg <prompt>") }
            composer.haptics.send()
            startSideTask(.background, text: line.argument)
        case "goal":
            switch Self.goalAction(for: line.argument) {
            case .show?: await showGoal()
            case let .act(action)?: await performGoal(action)
            case nil:
                await runOnServer(line)
                await refreshGoal()
            }
        case "title":
            if line.argument.isEmpty { notify("Title: \(title)") } else { await rename(to: line.argument) }
        case "model":
            composer.requestModelPicker()
        case "reasoning":
            await runReasoning(argument: line.argument)
        case "help":
            composer.draft = "/"
        case "resume":
            notify("Open another chat from the Chats tab.")
        default:
            await runOnServer(line)
        }
    }

    private func notify(_ text: String) {
        controls.notice = text
    }

    /// `/steer` and `/queue` carry their message in the argument; idle, they just send it.
    private func sendTyped(_ text: String, route: BusyRoute?) {
        composer.haptics.send()
        switch route {
        case .queue?:
            controls.isQueuePaused = false
            controls.enqueue(QueuedMessage(text: text, attachments: []))
        case .steer?:
            show(OutgoingMessage(localID: Self.newLocalID(), text: text, attachments: [], route: .steer))
        case .redirect?:
            show(OutgoingMessage(localID: Self.newLocalID(), text: text, attachments: [], route: .redirect))
        case .aside?:
            startSideTask(.aside, text: text)
        case .background?:
            startSideTask(.background, text: text)
        case nil:
            show(OutgoingMessage(localID: Self.newLocalID(), text: text, attachments: []))
        }
    }

    /// `/undo [N]`: the last N user turns go; the oldest of them returns to the composer.
    private func runUndo(argument: String) async {
        let turns: Int
        if argument.isEmpty {
            turns = 1
        } else if let count = Int(argument), count > 0, argument.allSatisfy(\.isNumber) {
            turns = count
        } else {
            return notify("Usage: /undo [N]")
        }
        guard !isRunning else { return notify("Stop the current reply first, then run /undo.") }
        guard lastSentUserMessage != nil else { return notify("Nothing to undo.") }
        await performUndo(turns: turns)
    }

    /// `/reasoning` with a level sets it for this chat; with nothing it tells the current one; other words go to the server.
    private func runReasoning(argument: String) async {
        let word = argument.split(separator: " ").first.map { String($0).lowercased() } ?? ""
        if word.isEmpty {
            let level = modelControls.reasoning.map(\.rawValue) ?? "default"
            return notify("Reasoning effort: \(level)")
        }
        if let level = ReasoningEffort(rawValue: word), !argument.contains("--global") {
            await modelControls.setReasoning(level)
            return
        }
        await runOnServer(SlashCommandLine("/reasoning \(argument)")!)
    }

    private func runOnServer(_ line: SlashCommandLine, depth: Int = 0) async {
        if let entry = composer.suggestions?.entry(for: "/" + line.name), let disposition = entry.desktopDisposition,
           let message = SlashCommandLine.unavailableMessage(command: entry.command, disposition: disposition) {
            return notify(message)
        }
        do {
            let live = try await ensureSession()
            let outcome = try await gateway.runSlash(runtimeID: live.runtimeID, name: line.name, argument: line.argument)
            apply(outcome, for: line, depth: depth)
        } catch {
            errorMessage = "/\(line.name): \(ErrorText.describe(error))"
        }
    }

    private func apply(_ outcome: SlashOutcome, for line: SlashCommandLine, depth: Int) {
        switch outcome {
        case let .output(text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            controls.commandOutput = CommandOutput(title: "/\(line.name)", text: trimmed.isEmpty ? "(no output)" : trimmed)
        case let .send(message, notice):
            if let notice, !notice.isEmpty { notify(notice) }
            guard !message.isEmpty else { return }
            // A goal's kickoff waits for the turn that runs instead of stopping it (the server has already set the goal).
            sendTyped(message, route: isRunning ? (line.canonicalName == "goal" ? .queue : .redirect) : nil)
        case let .prefill(message, notice):
            if let notice, !notice.isEmpty { notify(notice) }
            if !message.isEmpty { composer.draft = message }
        case let .skill(message, display, name):
            guard !message.isEmpty else { return notify("/\(name ?? line.name): the skill sent nothing.") }
            let shown = display ?? "/" + [name ?? line.name, line.argument].filter { !$0.isEmpty }.joined(separator: " ")
            composer.haptics.send()
            let route: OutgoingMessage.Route = isRunning ? .redirect : .submit
            show(OutgoingMessage(localID: Self.newLocalID(), text: message, displayText: shown, attachments: [], route: route))
        case let .alias(target):
            guard depth < 3, let next = SlashCommandLine("/\(target) \(line.argument)") else { return }
            Task { await runCommand(next) }
        }
    }
}
