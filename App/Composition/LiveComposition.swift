import Foundation
import HermesCore
import HermesGateway
import HermesMedia
import HermesNetworking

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
            options: options
        ) { account, hooks in
            let dashboard = DashboardClient(account: account, store: hooks.store, onSessionExpired: hooks.onSessionExpired)
            let gateway = GatewayClient(connectionRequest: { try await dashboard.gatewayConnectionRequest() })
            let previews = ChatPreviewPersistence(server: account.server.description)
            if options.resetState { previews.erase() }
            let agentLooks = AgentLookPersistence(server: account.server.description)
            if options.resetState { agentLooks.erase() }
            return AppSession(
                account: account,
                dashboard: dashboard,
                gateway: gateway,
                cron: dashboard,
                memory: dashboard,
                preferences: preferences,
                media: .live,
                defaults: .standard,
                previewPersistence: previews,
                agentLooks: agentLooks,
                signOut: hooks.signOut
            )
        }
        // The Lock Screen's Allow Once / Deny buttons run in this process and answer through the session.
        LiveActivityIntentBridge.install(model: model)
        return model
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
