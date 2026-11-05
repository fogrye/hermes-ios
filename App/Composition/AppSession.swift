import Foundation
import HermesCore
import Observation

/// Everything that exists while one account is signed in: services, the long-lived tab view models and the
/// gateway lifecycle. Created by `AppModel` on sign-in, torn down on sign-out.
/// (`makeChatViewModel(for:)` lives in `AppSession+Chat.swift`.)
@MainActor
@Observable
final class AppSession {
    let account: Account
    let dashboard: any DashboardServicing
    let gateway: any GatewayServicing
    let preferences: Preferences
    let media: MediaFactory
    /// Half-typed messages of this account's chats, kept while the app runs.
    let drafts = ChatDraftStore()
    let chatList: ChatListViewModel
    let bots: BotsViewModel
    let settings: SettingsViewModel

    /// Latest gateway socket state (drives the "Reconnecting to Hermes…" banner).
    private(set) var connectionState: GatewayConnectionState = .disconnected

    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    /// The gateway start; exposed so callers (and tests) can wait for it.
    @ObservationIgnored private(set) var startTask: Task<Void, Never>?

    init(
        account: Account,
        dashboard: any DashboardServicing,
        gateway: any GatewayServicing,
        preferences: Preferences,
        media: MediaFactory,
        sleep: @escaping Sleep = Sleeper.real,
        signOut: @escaping () async -> Void
    ) {
        self.account = account
        self.dashboard = dashboard
        self.gateway = gateway
        self.preferences = preferences
        self.media = media
        chatList = ChatListViewModel(dashboard: dashboard, gateway: gateway, sleep: sleep)
        bots = BotsViewModel(gateway: gateway, sleep: sleep)
        settings = SettingsViewModel(account: account, dashboard: dashboard, preferences: preferences, signOut: signOut)
    }

    /// True while the socket is down and retrying.
    var isReconnecting: Bool {
        if case .reconnecting = connectionState { return true }
        return false
    }

    /// Opens the gateway and starts the long-lived subscriptions. Idempotent.
    func begin() {
        guard startTask == nil else { return }
        let states = gateway.connectionStates()
        connectionTask = Task { [weak self] in
            for await state in states {
                guard let self else { return }
                connectionState = state
            }
        }
        chatList.start()
        bots.start()
        let gateway = gateway
        startTask = Task { await gateway.start() }
    }

    /// Stops the gateway and every subscription.
    func end() async {
        connectionTask?.cancel()
        connectionTask = nil
        chatList.stop()
        bots.stop()
        await startTask?.value
        startTask = nil
        await gateway.stop()
    }
}
