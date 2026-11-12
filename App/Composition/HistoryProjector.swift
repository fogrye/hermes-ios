import HermesChat
import HermesCore

/// Projects stored rows into transcript items off the main actor: a long chat has thousands of rows whose user
/// content, tool arguments and tool results are parsed on the way, which must not run while a screen opens.
nonisolated enum HistoryProjector {
    /// The projection of `rows`. A copy equal to the cached one (the usual answer of a refresh) reuses its projection.
    @concurrent
    static func project(_ rows: [RawMessage], reusing stored: StoredTranscript? = nil) async -> ProjectedHistory {
        if let stored, !stored.restored, stored.rows == rows { return stored.projection }
        return ProjectedHistory(rows: rows)
    }
}
