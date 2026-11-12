import Foundation

/// What a transcript's status text is. The server writes the line of a running turn in several voices; a client that draws
/// its own working indicator keeps the information (a named provider wait, a status the server wrote) and drops the
/// decoration, and one that hides tool activity leaves the tool's name out.
public enum StatusKind: Sendable, Equatable {
    /// A spinner frame the agent rewrites while it waits ("(°ロ°) brainstorming..."): decoration, never information. Hermes
    /// Desktop drops these too (`providerWaitText` in `store/provider-wait.ts`).
    case spinner
    /// A named wait on the provider ("⏳ waiting on the model…", "⚠ rate limited…", "⚙ processing prompt — 31%").
    case wait
    /// The tool the agent is preparing or running (`tool.generating`, `tool.progress`).
    case tool
    /// A line the server wrote with `status.update`, or nothing in particular.
    case server

    /// How a `thinking.delta` frame is classified: the wait notices the core mints after a long silence are real, every
    /// other frame is a spinner rewrite. The pattern is Desktop's (`providerWaitText`).
    public static func ofThinkingFrame(_ text: String) -> Self {
        let wait = #/
            (?:⏳|⚠|↻|⚙)\s*
            (?:(?:still\s+)?waiting\ on|loading|processing\ prompt|no\ (?:output|response)|model\ returned|rate\ limited
              |provider\ (?:overloaded|temporarily\ unavailable))
        /#.ignoresCase()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).prefixMatch(of: wait) == nil ? .spinner : .wait
    }
}
