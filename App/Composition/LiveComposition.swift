import Foundation
import HermesCore
import HermesGateway
import HermesMedia
import HermesNetworking
import HermesShare
import HermesVoice

/// Builds the production object graph. The only place that knows the concrete service types.
enum LiveComposition {
    static func makeAppModel(options: LaunchOptions = .current) -> AppModel {
        // Downloads a previous run left in tmp (a killed app, a share sheet that never reported back).
        Task.detached(priority: .utility) { FileStaging.purgeAbandoned() }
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
            let cache = ServerCache(server: account.server.description)
            if options.resetState { cache.resetNow() }
            let session = AppSession(
                account: account,
                dashboard: dashboard,
                gateway: gateway,
                cron: dashboard,
                memory: dashboard,
                projects: LiveProjects(rest: dashboard, gateway: gateway),
                preferences: preferences,
                media: Self.media(for: options),
                defaults: .standard,
                cache: cache,
                shareContainer: .live(),
                signOut: hooks.signOut
            )
            session.voice.makeAudio = { VoiceAudioEngine() }
            session.voice.makePeer = { WebRTCLivePeer() }
            #if DEBUG
            if let script = options.voiceScript {
                let scripted = ScriptedVoiceScript(lines: script)
                session.voice.makeAudio = { ScriptedVoiceInput(script: scripted) }
                session.voice.makeRecognizer = { _, _ in ScriptedVoiceRecognizer(script: scripted) }
            }
            if let url = options.geminiMock, let service = session.voice.service {
                session.voice.service = MockGeminiService(base: service, url: url)
                session.voice.makeAudio = { ScriptedVoiceInput(script: ScriptedVoiceScript(lines: [])) }
            }
            #endif
            session.voice.activityHost = VoiceActivityKitHost()
            return session
        }
        // The Lock Screen's Allow Once / Deny buttons run in this process and answer through the session.
        LiveActivityIntentBridge.install(model: model)
        // The voice Live Activity's Mute and End buttons and "Talk to Hermes" run in this process as well.
        VoiceIntentBridge.install(model: model)
        // A notification's buttons (Allow Once, Deny, a choice, a typed answer) run in this process too.
        NotificationActionBridge.install(model: model)
        return model
    }
}

extension LiveComposition {
    /// The microphone and speech engines: the live ones, or (Debug builds) the scripted voice-note input of a UI test.
    static func media(for options: LaunchOptions) -> MediaFactory {
        #if DEBUG
        if let script = options.dictationScript { return .scripted(ScriptedDictationScript(lines: script)) }
        #endif
        return .live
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
