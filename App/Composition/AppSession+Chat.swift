import HermesCore

extension AppSession {
    /// A chat screen model. Cheap and side-effect free (the chat attaches when its view appears): a chat seen before
    /// starts with its cached transcript, so the screen is complete in its first frame.
    func makeChatViewModel(for target: ChatTarget) -> ChatViewModel {
        let media = media
        let dashboard = dashboard
        let preferences = preferences
        let profile = target.profile
        let model = ChatViewModel(
            target: target,
            dashboard: dashboard,
            gateway: gateway,
            preferences: preferences,
            makeRecorder: { media.makeRecorder() },
            makeTranscriber: { media.makeTranscriber(preferences.dictationEngine, dashboard, profile) },
            drafts: drafts,
            history: target.storedID.flatMap { transcripts.history(for: SessionKey(id: $0, profile: profile)) },
            fallbackModel: profile == nil ? settings.modelName : bots.bot(named: profile ?? "")?.model,
            models: models,
            modelFilter: modelFilter,
            modelSnapshots: modelSnapshots
        )
        model.pinStore = chatList.pins
        model.onOpenRequests = { [awaitingInput] runtimeID, storedID, open in
            awaitingInput.replace(runtimeID: runtimeID, storedID: storedID, with: open)
        }
        model.onRequestAnswered = { [awaitingInput] id in awaitingInput.resolve(requestID: id) }
        model.onSessionCreated = { [weak chatList] _ in
            chatList?.requestRefresh()
        }
        model.onHistoryLoaded = { [weak transcripts] storedID, rows in
            transcripts?.store(rows, for: SessionKey(id: storedID, profile: profile))
        }
        model.onHistoryStale = { [weak prefetcher] storedID in
            prefetcher?.refresh(SessionKey(id: storedID, profile: profile))
        }
        return model
    }
}

extension ChatTarget {
    /// The stored session id known before the chat opens (`nil` for a chat that has no session yet).
    var storedID: String? {
        switch self {
        case let .session(summary): summary.id
        case .newChat: nil
        case let .bot(bot): bot.canonicalSession?.id
        }
    }
}
