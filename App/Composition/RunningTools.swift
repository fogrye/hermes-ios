import HermesCore
import Observation
import SwiftUI

/// What the running turns this socket sees are doing right now ("Running ls -la", thinking, writing), for the live line
/// of a chat row. Fed by the gateway's event stream through the same `TurnTracker` rules as the Live Activity (sequence
/// numbers, replays, settled turns); it costs nothing on the wire, and so only knows turns of sessions this socket is
/// attached to (chats opened in the app, sessions the Live Activity adopted). A turn this socket never sees stays a plain
/// row, as before. Only changes of the step publish: streaming deltas do not touch the observable state.
@MainActor
@Observable
final class RunningTools {
    enum Status: Equatable {
        case thinking
        case tool(String)
        case writing

        /// "Running ls -la…", "Thinking…", "Writing…".
        var line: String {
            switch self {
            case .thinking: "Thinking…"
            case let .tool(title): title.hasSuffix("…") ? title : title + "…"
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
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The stored session each runtime session was last mapped to (a finished turn must clear its entry even when the
    /// mapping lookup has since forgotten it).
    @ObservationIgnored private var mapped: [String: String] = [:]

    /// `storedID` maps a runtime session id to the stored one (`AwaitingInput.storedID(forRuntime:)`).
    init(gateway: any GatewayServicing, storedID: @escaping (String) -> String?, now: @escaping () -> Date = Date.init) {
        self.gateway = gateway
        self.storedID = storedID
        self.now = now
    }

    func status(forStored id: String) -> Status? { statuses[id] }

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
