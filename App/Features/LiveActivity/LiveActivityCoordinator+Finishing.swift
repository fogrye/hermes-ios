import Foundation

/// The end of a turn's activity. A finished one stays on the Lock Screen until its chat is opened, at most
/// `finishedLinger`, and it alerts at most once: just after leaving, the end is the server's.
extension LiveActivityCoordinator {
    func finishActivity(_ runtime: String, _ outcome: TurnTracker.Outcome) async {
        defer { endBackgroundTaskIfIdle() }
        let base = lastShown[runtime]
        flushTasks[runtime]?.cancel()
        flushTasks[runtime] = nil
        notices[runtime] = nil
        guard let id = activityByRuntime.removeValue(forKey: runtime), var state = base else {
            lastShown[runtime] = nil
            return
        }
        lastShown[runtime] = nil
        lastUpdate[runtime] = nil
        // Just after leaving, the server's push finishes the activity and alerts there. Ending it first would swallow that
        // alert, and the removal that goes with it would bring a notification on top of an alert already given.
        if !isActive, case .done = outcome, serverPush.covers(activityID: id) {
            awaitingServer.insert(id)
            try? await sleep(serverGrace)
            awaitingServer.remove(id)
        }
        await updateChains[runtime]?.value
        updateChains[runtime] = nil
        let hosted = host.activities.first { $0.id == id }
        if let hosted, !hosted.isActive || hosted.state.phase.isFinished {
            AppLog.liveActivity.notice("\(id, privacy: .public) was finished by the server")
            forgetPush(id)
            return
        }
        // Gone altogether: the user swiped it away, so the server's notification is due again.
        guard let hosted else { return finishPush(id) }
        AppLog.liveActivity.notice("end \(id, privacy: .public): \(String(describing: outcome), privacy: .private)")
        finishPush(id)
        state.request = nil
        state.notice = nil
        state.duration = max(now().timeIntervalSince(hosted.attributes.startedAt), 0)
        switch outcome {
        case let .done(excerpt):
            state.phase = .done
            state.step = "Finished"
            state.symbol = "checkmark.circle.fill"
            state.excerpt = excerpt.flatMap { $0.isEmpty ? nil : $0 }
        case let .failed(message):
            state.phase = .failed
            state.step = "Something went wrong"
            state.symbol = "exclamationmark.triangle.fill"
            state.excerpt = message.flatMap { $0.isEmpty ? nil : $0 }
        case .stopped:
            state.phase = .stopped
            state.step = "Stopped"
            state.symbol = "stop.circle.fill"
            state.excerpt = nil
        case .ended:
            state.phase = .done
            state.step = "Ended"
            state.symbol = "flag.checkered"
            state.excerpt = nil
        }
        // A turn the user stopped is no news to them; anything else stays for them to find.
        let dismissAt: Date? = if outcome == .stopped {
            now().addingTimeInterval(isActive ? 8 : 120)
        } else {
            finishedDismissal(of: state.chatID)
        }
        await host.end(id: id, state: state.fitted(), dismissAt: dismissAt)
    }

    /// When a finished activity of this chat leaves the Lock Screen: at once for the chat the user is looking at.
    func finishedDismissal(of storedID: String?) -> Date? {
        if isActive, let storedID, chatsInFront().contains(storedID) { return nil }
        return now().addingTimeInterval(Self.finishedLinger)
    }

    /// The user is looking at this chat: its finished activities have said what they had to.
    func chatOpened(_ storedID: String) {
        guard isActive else { return }
        for activity in host.activities
        where activity.state.chatID == storedID && (!activity.isActive || activity.state.phase.isFinished) {
            remove(activity)
        }
    }

    func remove(_ activity: HostedActivity) {
        // One that is still running by the system's account was not ended yet: the server forgets it like any other.
        if activity.isActive { finishPush(activity.id) } else { forgetPush(activity.id) }
        Task { [host] in await host.end(id: activity.id, state: activity.state, dismissAt: nil) }
    }

    /// The app ends the activity: the server is told to forget it.
    func finishPush(_ id: String) {
        tokenTasks[id]?.cancel()
        tokenTasks[id] = nil
        serverPush.ended(id: id)
    }

    /// The server ended it: nothing is sent.
    private func forgetPush(_ id: String) {
        tokenTasks[id]?.cancel()
        tokenTasks[id] = nil
        serverPush.finishedByServer(id: id)
    }
}
