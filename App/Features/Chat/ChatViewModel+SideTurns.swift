import Foundation
import HermesChat
import HermesCore

/// Ask Aside (`/btw`), Run in Background (`/bg`) and the session goal (`/goal`).
///
/// A side task never touches the transcript's turn: its card is a row of its own (see `SideTaskBoard`, `ChatRow.side`)
/// and the answer arrives as an event that finishes it. The goal is read with `session.control.read` and follows the
/// `session.control.update` event, which the server publishes after every `/goal` command and every judged turn.
extension ChatViewModel {
    // MARK: Side tasks

    /// Starts a side task: it shows in the strip above the composer at once, the RPC follows, the answer lands as a card
    /// under the newest transcript item. Works while a turn runs and while the chat is idle (a chat without a session creates it).
    func startSideTask(_ kind: SideTaskKind, text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        let localID = "side-\(UUID().uuidString)"
        controls.side.begin(id: localID, kind: kind, prompt: prompt, afterItemID: transcript.items.last?.id, at: now())
        animateNewRows()
        sendKind = .aside
        sendCount += 1
        transcriptDidChange()
        Task { await requestSideTask(localID: localID, kind: kind, prompt: prompt) }
    }

    private func requestSideTask(localID: String, kind: SideTaskKind, prompt: String) async {
        do {
            let live = try await ensureSession()
            let taskID: String
            switch kind {
            case .aside: taskID = try await gateway.askAside(runtimeID: live.runtimeID, text: prompt)
            case .background: taskID = try await gateway.runInBackground(runtimeID: live.runtimeID, text: prompt)
            }
            context.messageSent(live.storedID)
            controls.side.accept(id: localID, taskID: taskID, at: now())
        } catch {
            controls.side.reject(id: localID, message: Self.sideFailure(error), at: now())
        }
        transcriptDidChange()
    }

    nonisolated static func sideFailure(_ error: any Error) -> String {
        if case GatewayError.rpc(_, let message) = error { return message }
        return ErrorText.describe(error)
    }

    /// A finished (or failed) card is dismissed; one that still runs is no longer waited for (the server cannot cancel a
    /// side task, so its result is dropped when it arrives).
    func dismissSideTask(id: String) {
        controls.side.dismiss(id: id)
        transcriptDidChange()
    }

    /// Runs a failed task again.
    func retrySideTask(id: String) {
        guard let task = controls.side.tasks.first(where: { $0.id == id }), case .failed = task.status else { return }
        controls.side.dismiss(id: id)
        startSideTask(task.kind, text: task.prompt)
    }

    /// `btw.complete` / `background.complete`.
    func receiveSideCompletion(_ completion: SideCompletion, at date: Date) {
        controls.side.receive(completion, afterItemID: transcript.items.last?.id, at: date)
    }

    // MARK: Goal

    /// What `/goal` does when the phone knows the word: `nil` leaves the command to the server (`/goal <text>`, `draft`,
    /// `gate`, `wait`, …).
    nonisolated static func goalAction(for argument: String) -> GoalCommand? {
        switch argument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "show", "status": .show
        case "pause": .act(.pause)
        case "resume": .act(.resume)
        case "clear": .act(.clear)
        default: nil
        }
    }

    enum GoalCommand: Equatable {
        case show
        case act(GoalAction)
    }

    /// Reads the goal (a freshly attached session, after a command).
    func refreshGoal(runtimeID: String? = nil) async {
        guard let runtimeID = runtimeID ?? runtime?.runtimeID else { return }
        if let control = try? await gateway.sessionControl(runtimeID: runtimeID) { controls.goal = control.goal }
    }

    /// `/goal` with no text (or `show` / `status`): the goal sheet.
    func showGoal() async {
        await refreshGoal()
        controls.showsGoal = true
    }

    /// Pause, resume or clear the goal. Resuming hands back the continuation prompt: it is sent now, or queued behind the
    /// turn that runs (the server has already resumed the goal, so dropping it would leave a goal nobody told the agent).
    func performGoal(_ action: GoalAction) async {
        do {
            let live = try await ensureSession()
            let result = try await gateway.controlGoal(runtimeID: live.runtimeID, action: action)
            controls.goal = result.control.goal
            if let notice = result.notice { controls.notice = notice }
            if let message = result.message, !message.isEmpty {
                composer.haptics.send()
                if isRunning {
                    controls.isQueuePaused = false
                    controls.enqueue(QueuedMessage(text: message, attachments: []))
                } else {
                    show(OutgoingMessage(localID: Self.newLocalID(), text: message, attachments: []))
                }
            }
        } catch {
            errorMessage = "/goal \(action.word): \(ErrorText.describe(error))"
        }
    }

    /// Sets the goal from the sheet: the same as typing `/goal <text>`.
    func setGoal(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let line = SlashCommandLine("/goal " + trimmed) else { return }
        controls.showsGoal = false
        await runCommand(line)
    }
}

extension GoalAction {
    /// The word after `/goal`.
    var word: String {
        switch self {
        case .pause: "pause"
        case .resume: "resume"
        case .clear: "clear"
        }
    }
}
