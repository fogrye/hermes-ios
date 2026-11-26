import HermesCore

extension ChatListViewModel {
    /// As `archive`, for "Chat deleted · Undo". A chat the list has not loaded (opened from a link, a project or the
    /// header of its own screen) is deleted the same way; there is just no row to hide.
    ///
    /// The server refuses to delete a chat whose turn runs: that turn is stopped now (at the tap, so it is over by the time
    /// the window settles) and the request waits for it. Undo brings the row back; the stop has already happened, which the
    /// toast says.
    func delete(_ session: SessionSummary) {
        let running = isTurnRunning(session)
        let stopped = running ? Task { [weak self] in await self?.stopTurn(of: session.key) } : nil
        remove(
            session, message: running ? "Reply stopped · chat deleted" : "Chat deleted", failure: "Delete failed"
        ) { [dashboard] in
            await stopped?.value
            try await dashboard.deleteSession(sessionID: session.id, profile: session.profile)
        }
    }

    /// Interrupts the turn of a chat (running, or waiting for an answer) and waits until the server reports it over, for
    /// at most `configuration.stopTimeout`. Best effort: when it is still running the delete request fails and says so.
    func stopTurn(of key: SessionKey) async {
        func live() async -> ActiveSession? {
            guard let sessions = try? await gateway.activeSessions() else { return nil }
            return sessions.first { $0.storedID == key.id && ($0.isRunningTurn || $0.isAwaitingInput) }
        }
        guard let active = await live() else { return }
        try? await gateway.interrupt(runtimeID: active.runtimeID)
        var waited: Duration = .zero
        while waited < configuration.stopTimeout {
            try? await sleep(configuration.stopPoll)
            waited += configuration.stopPoll
            if await live() == nil { return }
        }
    }
}
