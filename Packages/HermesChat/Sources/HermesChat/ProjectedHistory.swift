import HermesCore

/// The transcript items of stored REST rows (`GET /api/sessions/{id}/messages`), projected once.
///
/// Projecting a long chat parses every user message, every tool call's arguments and every tool result, which is too
/// much to do on the main actor while a chat opens. The value is `Sendable`: build it on any executor, then hand it to
/// `ChatTranscript.init(history:)` / `replaceHistory(_:)` where only a cheap merge with the local messages remains.
public struct ProjectedHistory: Sendable, Equatable {
    public let items: [TranscriptItem]

    public init(rows: [RawMessage]) {
        items = HistoryProjection.project(rows)
    }

    /// Items that were projected earlier and kept (the transcript cache on disk): nothing is parsed again.
    public init(items: [TranscriptItem]) {
        self.items = items
    }
}
