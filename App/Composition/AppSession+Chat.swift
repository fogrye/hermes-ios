import HermesCore

extension AppSession {
    /// A chat screen model. Cheap (the chat attaches when its view appears): a chat seen before starts with its cached
    /// transcript, so the screen is complete in its first frame. A share that opened this chat is handed to it here; the
    /// model is also the open screen for the chat, so a share that arrives while it is on screen goes straight to it.
    func makeChatViewModel(for target: ChatTarget) -> ChatViewModel {
        let media = media
        let dashboard = dashboard
        let preferences = preferences
        let profile = target.profile
        let context = ChatSessionContext(
            drafts: drafts,
            pins: chatList.pins,
            awaitingInput: awaitingInput,
            transcripts: transcripts,
            catalog: models,
            modelFilter: modelFilter,
            modelSnapshots: modelSnapshots,
            sessionCreated: { [weak chatList] in chatList?.requestRefresh() },
            roster: { [weak bots] in bots?.bots ?? [] },
            knownSession: { [weak chatList] in chatList?.knownSession($0) },
            markRead: { [weak chatList] in await chatList?.markRead($0) ?? false },
            deleteSession: { [weak chatList] in chatList?.delete(closing: $0) },
            positions: positions,
            refetchTranscript: { [weak prefetcher] in prefetcher?.refetch($0) },
            voice: voice,
            ownSession: { [weak ownSessions] in ownSessions?.report($0) },
            messageSent: { [weak ownSessions, weak liveActivity] in
                ownSessions?.sent($0)
                liveActivity?.messageSent(storedID: $0)
            },
            uploadFailed: keepUploadFailure,
            attachFailed: keepAttachFailure
        )
        let model = ChatViewModel(
            target: target,
            dashboard: dashboard,
            gateway: gateway,
            preferences: preferences,
            context: context,
            makeRecorder: { media.makeRecorder() },
            makeTranscriber: { media.makeTranscriber(preferences.dictationEngine, dashboard, profile) },
            fallbackModel: profile == nil ? settings.modelName : bots.bot(named: profile ?? "")?.model,
            fallbackProvider: profile == nil ? settings.modelInfo?.provider : bots.bot(named: profile ?? "")?.provider,
            workspace: workspaceState(for: target)
        )
        // A share that opened this chat: its text and files are in the composer from the first frame.
        if let share = shareInbox.take(for: target) {
            let inbox = shareInbox
            model.prefill(with: share) { inbox.finish(share.shareID) }
        }
        if case .newChat = target { model.voice.startsWhenReady = voice.takePendingStart() }
        shareInbox.attach(model, key: ShareOpening.key(of: target))
        return model
    }

    /// A chat opened from outside (a Live Activity, the Share extension) opens at its end: whatever the reader had left of its
    /// reading position is forgotten before the screen is made.
    func openAtEnd(_ target: ChatTarget) {
        guard let stored = target.storedID else { return }
        positions.forget(TranscriptPositionStore.key(SessionKey(id: stored, profile: target.profile)))
    }

    /// `openAtEnd` for a group chat.
    func openAtEnd(room: HostedRoom) {
        positions.forget(TranscriptPositionStore.key(room: room.roomID))
    }

    /// The project chip a chat shows in its first frame: from the cached project tree and the newest row of the chat (a new
    /// chat: from the folder it was started in).
    private func workspaceInfo(for target: ChatTarget) -> ChatWorkspaceInfo? {
        switch target {
        case let .session(summary): projects.workspaceInfo(for: chatList.knownSession(summary.key) ?? summary)
        case let .newChat(_, _, workspace): workspace?.info
        case .bot: nil
        }
    }

    private func workspaceState(for target: ChatTarget) -> ChatWorkspaceState {
        var offersRunIn = false
        if case let .newChat(profile, _, _) = target { offersRunIn = projects.hasProjects(forProfile: profile) }
        return ChatWorkspaceState(workspaceInfo(for: target), offersRunIn: offersRunIn)
    }
}

extension ChatTarget {
    /// The stored session id known before the chat opens (`nil` for a chat that has no session yet).
    var storedID: String? {
        switch self {
        case let .session(summary): summary.id
        case .newChat: nil
        case let .bot(bot): bot.canonicalSession?.openID
        }
    }
}
