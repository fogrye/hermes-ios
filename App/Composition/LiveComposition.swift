import Foundation
import HermesCore
import HermesGateway
import HermesMedia
import HermesNetworking
import HermesShare

/// Builds the production object graph. The only place that knows the concrete service types.
enum LiveComposition {
    static func makeAppModel(options: LaunchOptions = .current) -> AppModel {
        let store = KeychainAccountStore()
        let preferences = Preferences()
        let model = AppModel(
            auth: AuthService(),
            store: store,
            presenter: WebAuthPresenter(),
            proxyPresenter: ProxyAuthPresenter(),
            options: options,
            // The share sheet is told when nobody is signed in (the login screen, an expired session).
            onSignedOut: Self.markShareSheetSignedOut
        ) { account, hooks in
            let dashboard = DashboardClient(
                account: account, store: hooks.store, onProxySessionChange: hooks.onProxySessionChange,
                onSessionExpired: hooks.onSessionExpired
            )
            let gateway = GatewayClient(connectionRequest: { try await dashboard.gatewayConnectionRequest() })
            let previews = ChatPreviewPersistence(server: account.server.description)
            if options.resetState { previews.erase() }
            let agentLooks = AgentLookPersistence(server: account.server.description)
            if options.resetState { agentLooks.erase() }
            let projectsCache = ProjectsPersistence(server: account.server.description)
            if options.resetState { projectsCache.erase() }
            let chatsSnapshot = ListSnapshotPersistence<[SessionSummary]>(name: "Chats", server: account.server.description)
            let cronSnapshot = ListSnapshotPersistence<[CronRowSnapshot]>(name: "Schedules", server: account.server.description)
            if options.resetState {
                chatsSnapshot.erase()
                cronSnapshot.erase()
            }
            return AppSession(
                account: account,
                dashboard: dashboard,
                gateway: gateway,
                cron: dashboard,
                memory: dashboard,
                projects: LiveProjects(rest: dashboard, gateway: gateway),
                preferences: preferences,
                media: .live,
                defaults: .standard,
                previewPersistence: previews,
                agentLooks: agentLooks,
                shareContainer: .live(),
                projectsPersistence: projectsCache,
                chatsSnapshot: chatsSnapshot,
                cronSnapshot: cronSnapshot,
                signOut: hooks.signOut
            )
        }
        // The Lock Screen's Allow Once / Deny buttons run in this process and answer through the session.
        LiveActivityIntentBridge.install(model: model)
        return model
    }
}

extension LiveComposition {
    /// The Share extension's sheet says "sign in" instead of offering destinations.
    @MainActor
    static func markShareSheetSignedOut() {
        if let container = ShareContainer.live() { ShareContextPublisher.writeSignedOut(to: container) }
    }
}

extension MediaFactory {
    /// Microphone + speech engines: the preferred engine first, the other one as fallback when it is unavailable.
    static let live = MediaFactory(
        makeRecorder: { VoiceRecorder() },
        makeTranscriber: { engine, dashboard, profile in
            let onDevice = OnDeviceSpeechTranscriber()
            let server = ServerSpeechTranscriber { try await dashboard.transcribe(audio: $0, mimeType: $1, profile: profile) }
            switch engine {
            case .onDevice: return FallbackSpeechTranscriber(primary: onDevice, fallback: server)
            case .server: return FallbackSpeechTranscriber(primary: server, fallback: onDevice)
            }
        }
    )
}
