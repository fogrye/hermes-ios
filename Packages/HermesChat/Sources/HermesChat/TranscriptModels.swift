import Foundation
import HermesCore

// Shared contract between HermesChat (reducer) and the app (rendering).
// Do not change these declarations without coordinating with every consumer.

/// One renderable transcript entry. Items are flat and ordered; the UI groups consecutive `.tool` items.
public enum TranscriptItem: Identifiable, Hashable, Sendable, Codable {
    case user(UserMessage)
    case reasoning(ReasoningBlock)
    case tool(ToolActivity)
    case assistant(AssistantMessage)
    case notice(TranscriptNotice)

    public var id: String {
        switch self {
        case let .user(item): item.id
        case let .reasoning(item): item.id
        case let .tool(item): item.id
        case let .assistant(item): item.id
        case let .notice(item): item.id
        }
    }
}

public struct MessageAttachment: Identifiable, Hashable, Sendable, Codable {
    public enum Kind: Hashable, Sendable, Codable {
        case image
        case file
    }

    public var kind: Kind
    /// Absolute path on the Hermes host (load images via `DashboardServicing.media(path:)`).
    public var path: String
    public var name: String
    /// Local bytes for attachments sent from this device (shown before the server copy loads).
    public var localPreview: Data?

    public var id: String { path }

    public init(kind: Kind, path: String, name: String, localPreview: Data? = nil) {
        self.kind = kind
        self.path = path
        self.name = name
        self.localPreview = localPreview
    }
}

public struct UserMessage: Identifiable, Hashable, Sendable, Codable {
    public enum Delivery: Hashable, Sendable, Codable {
        case sending
        case sent
        case queued
        /// Accepted by the gateway for the running turn (`session.steer` answered `queued`), which has not taken it yet: the
        /// text waits for the turn's next tool boundary. Local and transient: it ends as `.steered` (the stored steer row
        /// shows), `.queued` (the turn ended first and the server runs it as the next turn) or `.failed` (the turn was stopped).
        case steering
        /// Taken into the running turn: the gateway injected it after a tool call and stored it as a steer row (`display_kind`
        /// `steer`), which is also how history shows it.
        case steered
        case failed(String)
        /// Held on this device, not submitted yet: the gateway socket was down when it was sent. It goes out once, in order,
        /// when the connection is back (the "outbox"), or the user takes it back. Not a turn, and nothing runs for it.
        case waiting

        /// Whether a stored row can be in this state: only what the server holds is cached or shown after a reload. A message
        /// still on its way, held, being taken into a turn or failed exists on this device alone.
        public var isStored: Bool {
            switch self {
            case .sent, .steered: true
            case .sending, .queued, .steering, .failed, .waiting: false
            }
        }

        /// Sent into a running turn as a steer, whether the turn has taken it yet or not.
        public var isSteer: Bool { self == .steering || self == .steered }
    }

    public var id: String
    /// Display text with attachment references and the `--- Attached Context ---` block removed.
    public var text: String
    public var attachments: [MessageAttachment]
    public var timestamp: Date?
    public var delivery: Delivery
    /// The turn (as `ChatTranscript` numbers them) a steer was sent into; `nil` for any other message. A steer the turn never
    /// took is judged by it when that turn's end is settled: a turn that began after it has run the steer, however many have
    /// come and gone since (`ChatTranscript.finalizeSteers`).
    public var steerTurn: Int?

    public init(id: String, text: String, attachments: [MessageAttachment] = [], timestamp: Date? = nil, delivery: Delivery = .sent) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.timestamp = timestamp
        self.delivery = delivery
    }
}

public struct AssistantMessage: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    /// Markdown.
    public var text: String
    public var isStreaming: Bool
    public var timestamp: Date?
    /// The turn that wrote this reply was stopped by the user (or interrupted): the reply is what it had when it ended.
    /// The stop belongs to the reply, like Desktop's "Response stopped" under the bubble, so it stays with it however many
    /// messages come after, and the stored history (`display_metadata.interrupted`) says the same on every reload.
    public var isStopped: Bool

    public init(id: String, text: String, isStreaming: Bool = false, timestamp: Date? = nil, isStopped: Bool = false) {
        self.id = id
        self.text = text
        self.isStreaming = isStreaming
        self.timestamp = timestamp
        self.isStopped = isStopped
    }
}

public struct ReasoningBlock: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    /// Markdown.
    public var text: String
    public var isStreaming: Bool
    public var startedAt: Date?
    /// Measured live; `nil` for history rows (render "Thought").
    public var duration: TimeInterval?

    public init(id: String, text: String, isStreaming: Bool = false, startedAt: Date? = nil, duration: TimeInterval? = nil) {
        self.id = id
        self.text = text
        self.isStreaming = isStreaming
        self.startedAt = startedAt
        self.duration = duration
    }
}

/// How the approval that gated a tool call was answered ("Allowed once"): shown on the tool's row, so the outcome
/// stays with the call instead of floating as a separate line. Set by the presentation, never by the reducer.
public struct ToolAnswer: Hashable, Sendable, Codable {
    public var symbol: String
    public var text: String

    public init(symbol: String, text: String) {
        self.symbol = symbol
        self.text = text
    }
}

public struct ToolActivity: Identifiable, Hashable, Sendable, Codable {
    public enum Status: Hashable, Sendable, Codable {
        case running
        case succeeded
        case failed
    }

    /// `tool_id` / `tool_call_id`.
    public var id: String
    public var name: String
    public var context: String?
    public var arguments: JSONValue?
    /// Parsed result (tool rows hold JSON text; non-JSON text becomes `.string`).
    public var result: JSONValue?
    public var status: Status
    public var startedAt: Date?
    public var duration: TimeInterval?
    public var answer: ToolAnswer?
    /// What an edit changed (`write_file`, `patch`), as the gateway rendered it: an ANSI-coloured unified diff. `nil` for other
    /// tools and for an edit that changed nothing. Only the artifacts list reads it.
    public var inlineDiff: String?

    public init(
        id: String,
        name: String,
        context: String? = nil,
        arguments: JSONValue? = nil,
        result: JSONValue? = nil,
        status: Status,
        startedAt: Date? = nil,
        duration: TimeInterval? = nil,
        answer: ToolAnswer? = nil,
        inlineDiff: String? = nil
    ) {
        self.id = id
        self.name = name
        self.context = context
        self.arguments = arguments
        self.result = result
        self.status = status
        self.startedAt = startedAt
        self.duration = duration
        self.answer = answer
        self.inlineDiff = inlineDiff
    }
}

public struct TranscriptNotice: Identifiable, Hashable, Sendable, Codable {
    public enum Kind: Hashable, Sendable, Codable {
        case error
        case info
    }

    public var id: String
    public var kind: Kind
    public var message: String

    public init(id: String, kind: Kind, message: String) {
        self.id = id
        self.kind = kind
        self.message = message
    }
}
