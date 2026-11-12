import HermesCore
import Observation
import SwiftUI

/// What the running turns this socket sees are doing right now ("Running ls -la", thinking, writing), for the live line
/// of a chat row. Fed by the gateway's event stream through the same `TurnTracker` rules as the Live Activity (sequence
/// numbers, replays, settled turns); it costs nothing on the wire, and so only knows turns of sessions this socket is
/// attached to (chats opened in the app, sessions the Live Activity adopted). A turn this socket never sees stays a plain
/// row, as before. Only changes of the step publish: streaming deltas do not touch the observable state. While Settings →
/// "Show Tool Calls" is off the line never names a tool ("Working…"): the answer is worked out when it is read, so the
/// rows follow the switch at once, in the middle of a turn too.
@MainActor
@Observable
final class RunningTools {
    enum Status: Equatable {
        case thinking
        case tool(String)
        /// A tool runs and tool calls are hidden.
        case working
        case writing

        /// "Running ls -la…", "Thinking…", "Working…", "Writing…".
        var line: String {
            switch self {
            case .thinking: "Thinking…"
            case let .tool(title): title.hasSuffix("…") ? title : title + "…"
            case .working: "Working…"
            case .writing: "Writing…"
            }
        }
    }

    /// The step of each running turn by stored session id.
    private(set) var statuses: [String: Status] = [:]

    @ObservationIgnored private var tracker = TurnTracker()
    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let storedID: (String) -> String?
    @ObservationIgnored private let now: () -> Date
    /// Whether a tool may be named ("Show Tool Calls"); read inside `status(forStored:)`, so the observation of its caller
    /// follows the preference.
    @ObservationIgnored private let showsToolActivity: () -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The stored session each runtime session was last mapped to (a finished turn must clear its entry even when the
    /// mapping lookup has since forgotten it).
    @ObservationIgnored private var mapped: [String: String] = [:]

    /// `storedID` maps a runtime session id to the stored one (`AwaitingInput.storedID(forRuntime:)`).
    init(
        gateway: any GatewayServicing,
        storedID: @escaping (String) -> String?,
        showsToolActivity: @escaping () -> Bool = { true },
        now: @escaping () -> Date = Date.init
    ) {
        self.gateway = gateway
        self.storedID = storedID
        self.showsToolActivity = showsToolActivity
        self.now = now
    }

    /// The step of the stored session's running turn, as the live line shows it.
    func status(forStored id: String) -> Status? {
        guard let status = statuses[id] else { return nil }
        if case .tool = status, !showsToolActivity() { return .working }
        return status
    }

    /// Starts listening. Idempotent.
    func start() {
        guard task == nil else { return }
        let events = gateway.events()
        task = Task { [weak self] in
            for await event in events { self?.receive(event) }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        tracker.removeAll()
        mapped = [:]
        if !statuses.isEmpty { statuses = [:] }
    }

    func receive(_ event: GatewayEvent) {
        _ = tracker.apply(event, now: now())
        guard let runtimeID = event.sessionID, !runtimeID.isEmpty else { return }
        let status = tracker.turn(runtimeID: runtimeID).map(Self.status(of:))
        if let stored = storedID(runtimeID) ?? mapped[runtimeID] {
            mapped[runtimeID] = stored
            if statuses[stored] != status { statuses[stored] = status }
        }
        if status == nil { mapped[runtimeID] = nil }
    }

    private static func status(of turn: TurnTracker.Turn) -> Status {
        switch turn.step {
        case .thinking: .thinking
        case let .tool(title, _): .tool(title)
        case .writing: .writing
        }
    }
}

extension EnvironmentValues {
    @Entry var runningTools: RunningTools?
}
