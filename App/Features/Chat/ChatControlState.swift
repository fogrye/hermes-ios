import Foundation
import HermesChat
import HermesCore
import Observation

/// A message held back on this device while a turn runs; it is sent when the turn ends (Desktop's composer queue).
nonisolated struct QueuedMessage: Identifiable, Equatable {
    var id = UUID()
    var text: String
    var attachments: [PendingAttachment]

    var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
}

/// The user message being edited in the composer; sending it rewinds the chat to just before it.
nonisolated struct EditTarget: Equatable {
    /// The transcript item (`row-N`).
    var itemID: String
    var rowID: Int
    var originalText: String
    /// Attachments the message already carries on the host: kept as they are (images are queued again, files referenced).
    var keptAttachments: [MessageAttachment]
}

/// Text a command printed (`/status`), shown in a sheet.
nonisolated struct CommandOutput: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var text: String
}

/// A destructive action waiting for the user's yes.
nonisolated enum ControlConfirmation: Identifiable, Equatable {
    case undo(removing: Int)
    case compress(focus: String?)
    /// A rewind that archives `laterTurns` newer user turns.
    case rewind(RewindRequest, laterTurns: Int)

    /// What a rewind says before it drops the turns after its message.
    static func rewindMessage(laterTurns: Int) -> String {
        laterTurns == 1
            ? "This also removes the newer message you sent after it, with its reply."
            : "This also removes the \(laterTurns) newer messages you sent after it, with their replies."
    }

    var id: String {
        switch self {
        case .undo: "undo"
        case .compress: "compress"
        case let .rewind(request, _): "rewind-\(request.itemID)"
        }
    }
}

/// Regenerate or edit: drop the user turn `itemID` (row `rowID`) and everything after it, then send `text`.
nonisolated struct RewindRequest: Equatable {
    enum Kind: Equatable {
        case regenerate, edit
    }

    var kind: Kind
    var itemID: String
    var rowID: Int
    var text: String
    var keptAttachments: [MessageAttachment]
}

/// What the chat knows about its own session beyond the transcript: context usage, what a busy send does, the local queue,
/// an edit in progress, command output and confirmations. Plain state: `ChatViewModel` owns the logic.
@MainActor
@Observable
final class ChatControlState {
    // MARK: Context

    private(set) var usage: SessionUsage?
    private(set) var breakdown: ContextBreakdown?
    /// Another request for the usage numbers is in flight (the sheet shows a spinner).
    var isLoadingBreakdown = false

    /// The context window reading: the breakdown while it knows the window, else what the usage counters report.
    var meter: ContextMeter? { breakdown?.meter ?? usage?.meter }

    func apply(usage: SessionUsage) {
        // Counters without a window must not erase a window an earlier reading gave.
        if usage.meter == nil, let previous = self.usage?.meter {
            var merged = usage
            merged.contextUsed = previous.used
            merged.contextMax = previous.max
            merged.contextPercent = previous.reportedPercent
            merged.contextEstimated = previous.isEstimate
            self.usage = merged
        } else {
            self.usage = usage
        }
    }

    func apply(breakdown: ContextBreakdown) {
        // An answer from before the server built the agent (all zeros) must not erase a window a later one gave: the two
        // requests can finish in either order.
        if breakdown.meter == nil, self.breakdown?.meter != nil { return }
        self.breakdown = breakdown
    }

    // MARK: Side tasks and goal

    /// Ask Aside answers and background tasks: cards beside the conversation (see `SideTaskBoard`).
    var side = SideTaskBoard()
    /// The delegate agents of the chat (`delegate_task`): one card per delegation (see `SubagentBoard`).
    var agents = SubagentBoard()
    /// The agent whose detail sheet is on screen (its id; the sheet reads the board, never a copy).
    var openedAgentID: String?
    /// The session's standing goal (`/goal`), as the server last reported it.
    var goal: SessionGoal?
    /// The goal sheet is on screen.
    var showsGoal = false
    /// The file viewer is on screen: a file a message names, attaches or delivers.
    var fileViewer: FileViewerRequest?
    /// The artifacts sheet is on screen (its request says which turn it shows).
    var artifacts: ArtifactsRequest?

    // MARK: Queue

    private(set) var queue: [QueuedMessage] = []
    /// Stop pauses the queue (Desktop: "Paused by Stop"); Resume or the next send continues it.
    var isQueuePaused = false

    func enqueue(_ message: QueuedMessage) {
        queue.append(message)
    }

    @discardableResult
    func removeQueued(id: QueuedMessage.ID) -> QueuedMessage? {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
        return queue.remove(at: index)
    }

    func popQueued() -> QueuedMessage? {
        queue.isEmpty ? nil : queue.removeFirst()
    }

    func clearQueue() -> [QueuedMessage] {
        defer { queue = [] }
        return queue
    }

    // MARK: Editing, confirmations, output

    var editing: EditTarget?
    var confirmation: ControlConfirmation?
    var commandOutput: CommandOutput?
    /// `session.compress` runs (it can take a while).
    var isCompressing = false
    /// A rewind (regenerate / edit / undo) request is in flight.
    var isRewinding = false
    /// Set by actions that leave this screen's chat (the view hands it to the app and clears it).
    var navigation: ChatNavigation?
    /// A one-shot info toast ("Compressed: …").
    var notice: String?
    @ObservationIgnored let books = Books()
}

/// Where the chat screen asks the app to go next (`/new`, branching).
enum ChatNavigation: Equatable {
    /// A fresh chat takes this one's place.
    case replaceWithNewChat
    /// Open this chat on top of the current one.
    case push(ChatTarget)
}

extension ChatControlState {
    /// Bookkeeping that never shows by itself.
    final class Books {
        /// Server row ids of user messages sent from this screen (`local-…` items), from the submit receipts.
        var userRowIDs: [String: Int] = [:]
        /// The transcript before an optimistic rewind, restored when the server refuses it.
        var rewindBackups: [String: ChatTranscript] = [:]
        /// Deliveries started and not finished: the queue never sends while one is in flight.
        var pendingDeliveries = 0
    }
}
