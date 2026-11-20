import ActivityKit
import Foundation

/// The Live Activity of one running turn. Compiled into the app and into the widget extension (`HermesWidgets`):
/// the app writes it, the widget draws it.
///
/// Attributes are immutable for the life of an activity; everything that changes, the chat title included (a new
/// chat is named while its first turn runs), lives in `ContentState`. ActivityKit allows 4 KB for both together, so
/// the strings below are cut by `ContentState.fitted()` before they are written.
nonisolated struct TurnActivityAttributes: ActivityAttributes, Equatable {
    /// When the turn started: the widget's timer counts from here without any update from the app. A push-to-start carries
    /// it as `Date`'s own coding, seconds since 2001-01-01 (ActivityKit decodes pushes with a default `JSONDecoder`).
    var startedAt: Date

    nonisolated struct ContentState: Codable, Hashable {
        /// What the agent is doing, in the order the activity reads them.
        enum Phase: String, Codable, Hashable {
            case thinking, tool, writing
            /// Waits for an approval: Lock Screen buttons when `request.canAnswerHere`.
            case approval
            /// Waits for the user's answer to a question: opens the chat.
            case clarify
            case done, failed, stopped

            var isFinished: Bool { self == .done || self == .failed || self == .stopped }
            var needsInput: Bool { self == .approval || self == .clarify }
        }

        /// The request an `approval` / `clarify` phase waits on.
        struct Request: Codable, Hashable {
            /// JSON-RPC id (`srq-…`) of the server request.
            var id: String
            var runtimeID: String
            /// Stored id of the chat; `""` while the server has not named it (then nothing can be answered here).
            var storedSessionID: String
            /// Profile scope the answer is sent under; `""` is the default agent.
            var profile: String
            /// The command (approval) or the question (clarify) as the card shows it.
            var text: String
            /// The approval's one-line reason ("recursive delete"); `nil` for a question.
            var reason: String?
            /// The Lock Screen may answer: a short command shown whole, nothing the safety rules keep for the app.
            var canAnswerHere: Bool
        }

        var phase: Phase
        /// Stored id and agent of the chat, what a tap opens (`LiveActivityShared.chatURL`).
        var chatID: String?
        var profile: String?
        var chatTitle: String
        var agentName: String
        /// File name of the agent's avatar in the shared container; `nil` draws the initial.
        var avatarFile: String?
        /// "Thinking", "Running echo hi", "Writing the reply": the line under the title while the turn runs.
        var step: String
        /// SF Symbol of `step`.
        var symbol: String
        var request: Request?
        /// A finished turn: how long it took, and the start of the reply or the error.
        var duration: TimeInterval?
        var excerpt: String?
        /// A note the activity shows instead of `step` ("Allowed once", "Couldn't reach Hermes").
        var notice: String?

        /// Strings cut to what the 4 KB budget and the widget layouts hold.
        func fitted() -> Self {
            var state = self
            state.chatTitle = Self.cut(chatTitle, 80)
            state.agentName = Self.cut(agentName, 40)
            state.step = Self.cut(step, 90)
            state.excerpt = excerpt.map { Self.cut($0, 140) }
            state.notice = notice.map { Self.cut($0, 100) }
            if var request = state.request {
                request.text = Self.cut(request.text, 200)
                request.reason = request.reason.map { Self.cut($0, 80) }
                state.request = request
            }
            return state
        }

        static func cut(_ text: String, _ limit: Int) -> String {
            let collapsed = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            guard collapsed.count > limit else { return collapsed }
            return String(collapsed.prefix(limit - 1)) + "…"
        }
    }
}
