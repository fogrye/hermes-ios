import HermesCore
import Observation
import SwiftUI

/// What the gateway connection looks like to the user: nothing while it is fine (or only just starting), and a short
/// status in the navigation bar once it has been unhealthy for longer than `grace`. A connect that finishes inside the
/// grace delay never shows anything, so opening the app does not flash a "Connecting…" that is gone a moment later.
@MainActor
@Observable
final class ConnectionStatus {
    enum Display: Equatable {
        case connecting
        case waitingForNetwork
        case signInRequired

        var text: String {
            switch self {
            case .connecting: "Connecting…"
            case .waitingForNetwork: "Waiting for network"
            case .signInRequired: "Sign-in required"
            }
        }
    }

    /// The latest socket state, unfiltered (Settings shows it as it is).
    private(set) var state: GatewayConnectionState = .disconnected
    /// The status to show now; `nil` while the connection is fine or inside the grace delay.
    private(set) var display: Display?

    @ObservationIgnored private let grace: Duration
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private var pending: Display?
    @ObservationIgnored private var graceTask: Task<Void, Never>?

    init(grace: Duration = .milliseconds(900), sleep: @escaping Sleep = Sleeper.real) {
        self.grace = grace
        self.sleep = sleep
    }

    /// Feeds the latest socket state.
    func update(_ newState: GatewayConnectionState) {
        state = newState
        let wanted: Display? = switch newState {
        case .connected: nil
        case .connecting, .reconnecting: .connecting
        case .disconnected: .waitingForNetwork
        case .failed: .signInRequired
        }
        guard let wanted else {
            clear()
            return
        }
        if display != nil {
            // Already showing: a change of wording applies at once.
            display = wanted
            return
        }
        guard pending != wanted else { return }
        pending = wanted
        graceTask?.cancel()
        graceTask = Task { [weak self, grace, sleep] in
            do { try await sleep(grace) } catch { return }
            guard let self, !Task.isCancelled, let shown = pending else { return }
            display = shown
        }
    }

    private func clear() {
        graceTask?.cancel()
        graceTask = nil
        pending = nil
        display = nil
    }
}

extension EnvironmentValues {
    @Entry var connectionStatus: ConnectionStatus?
}

/// The status in place of the screen's title. A conditional `.principal` toolbar item is the wrong tool for a large title: on
/// iOS 27.2 (measured; not reproduced on 26.5) removing it when the socket connects left the bar's small inline title ("Chats")
/// showing in the middle of the bar, and while the status showed, its label was at best drawn for a moment (SwiftUI makes the
/// item `navigationItem.titleView`, which a large-title bar keeps at alpha 0). The title text is always there, so the status
/// takes its place: the same line of the same large title, nothing added to the bar, nothing that moves.
private struct ConnectionStatusTitle: ViewModifier {
    let title: LocalizedStringKey
    @Environment(\.connectionStatus) private var status

    func body(content: Content) -> some View {
        // One modifier with one argument (no if/else around `content`): the screen keeps its identity and its state.
        content.navigationTitle(status?.display.map { Text(verbatim: $0.text) } ?? Text(title))
    }
}

extension View {
    /// The screen's navigation title, which reads "Connecting…" (or the other status) while the gateway connection has been
    /// unhealthy for longer than the grace delay.
    func connectionStatusTitle(_ title: LocalizedStringKey) -> some View {
        modifier(ConnectionStatusTitle(title: title))
    }
}
