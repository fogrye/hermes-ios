import HermesCore

extension AppSession {
    /// A fresh chat screen model. Cheap and side-effect free: the chat loads when its view appears.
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
            drafts: drafts
        )
        model.onSessionCreated = { [weak chatList] _ in
            chatList?.requestRefresh()
        }
        return model
    }
}
