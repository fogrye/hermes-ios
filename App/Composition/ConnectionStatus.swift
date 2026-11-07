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

        /// A spinner accompanies the states that resolve by themselves.
        var isBusy: Bool { self != .signInRequired }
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

/// The status as a navigation title: a small spinner and the text.
struct ConnectionStatusLabel: View {
    let display: ConnectionStatus.Display

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if display.isBusy { ProgressView().controlSize(.small) }
            Text(display.text)
                .font(.headline)
                .fadeTruncation()
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connection.status")
    }
}

extension View {
    /// While the connection is unhealthy, the navigation bar's center shows the status instead of the title.
    func connectionStatusTitle(_ status: ConnectionStatus) -> some View {
        toolbar {
            if let display = status.display {
                ToolbarItem(placement: .principal) {
                    ConnectionStatusLabel(display: display).transition(.opacity)
                }
            }
        }
    }
}
