import HermesCore

/// The account-level stores one chat screen reads and writes. `AppSession.makeChatViewModel(for:)` builds it, so the
/// chat model needs no post-init callbacks and no optional stores.
struct ChatSessionContext {
    /// Half-typed messages of this account's chats.
    let drafts: ChatDraftStore
    /// Local pins: pinning from the chat goes through the same store as the list.
    let pins: LocalPinStore
    /// Open approval/clarify requests (after each `session.resume`, and answers given in the chat).
    let awaitingInput: AwaitingInput
    /// Stored transcripts of recently seen chats: the first frame of a re-opened chat, refilled after each fetch.
    let transcripts: TranscriptCache
    let catalog: ModelCatalog
    let modelFilter: ModelFilterStore
    /// What each chat last showed as model and reasoning level.
    let modelSnapshots: ModelSnapshotStore
    /// This chat created its stored session (new chat / first bot message): the chat list refetches.
    let sessionCreated: () -> Void
    /// The agents of the Bots list (what an `@agent` mention in a message resolves against).
    var roster: @MainActor () -> [BotProfile] = { [] }
    /// The row the chat list holds for a stored session (`nil` when it is not among the loaded rows): where a chat opened
    /// without a row learns its fork parent, and what a fork's "Forked from …" names.
    var knownSession: @MainActor (SessionKey) -> SessionSummary? = { _ in nil }
    /// The chat showed its newest messages: the Chats list reads the row and the server's read mark moves (see
    /// `ChatListViewModel.markRead`). Answers whether the server took it.
    var markRead: @MainActor (SessionKey) async -> Bool = { _ in true }
    /// Deletes a chat through the chat list: the row goes, "Chat deleted · Undo" is offered there and the server is asked
    /// when the undo window ends.
    var deleteSession: @MainActor (SessionKey) -> Void = { _ in }
    /// Where the reader left each chat that was left in the middle (kept on disk with the transcripts): the chat opens there.
    var positions = TranscriptPositionStore()
    /// The chat's saved copy was dropped because live events outdated it: fetches it again now (see
    /// `HistoryPrefetcher.refetch`), so the chat opens from the cache next time.
    var refetchTranscript: @MainActor (SessionKey) -> Void = { _ in }
    /// The app's voice sessions (`nil` where voice mode does not exist: tests, previews).
    var voice: VoiceSessionCoordinator?
    /// This chat was started from this phone, or a message leaves it for the chat (the stored session id): the server's plugin is
    /// told, so that notices are for the chats this phone writes into only (`OwnSessionReporter`).
    var ownSession: @MainActor (String) -> Void = { _ in }
    /// A message left this phone for the chat (the stored session id): once per message, so that the plugin can tell the turns
    /// this phone started from those of Desktop in the same chat.
    var messageSent: @MainActor (String) -> Void = { _ in }
    /// A message with pictures or files did not go out: kept with the diagnostics reports.
    var uploadFailed: @MainActor (UploadFailure) -> Void = { _ in }
    /// A photo or file could not be attached: kept with the diagnostics reports.
    var attachFailed: @MainActor (any Error) -> Void = { _ in }
}
