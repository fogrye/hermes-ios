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
            history: target.storedID.flatMap { transcripts.history(for: $0) },
            fallbackModel: settings.modelName,
            models: models,
            modelFilter: modelFilter,
            modelSnapshots: modelSnapshots
        )
        model.pinStore = chatList.pins
        model.onSessionCreated = { [weak chatList] _ in
            chatList?.requestRefresh()
        }
        model.onHistoryLoaded = { [weak transcripts] storedID, rows in
            transcripts?.store(rows, for: storedID)
        }
        model.onHistoryStale = { [weak prefetcher] storedID in
            prefetcher?.refresh(storedID: storedID, profile: profile)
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
