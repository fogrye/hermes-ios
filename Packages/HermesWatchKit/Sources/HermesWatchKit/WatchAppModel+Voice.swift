import Foundation
import HermesCore
import Observation

// Voice mode: starting, following and ending the one conversation the Watch runs.
extension WatchAppModel {
    /// A new chat by voice: with `profile`'s agent, or with the agent for new chats when `nil`.
    public func startNewVoiceChat(profile: String?) {
        guard demoScreen == nil else { return }
        let newChat = newChatAgent
        let chosen = profile.map { agent(forProfile: $0) } ?? newChat ?? Self.fallbackAgent
        var overrides = SessionOverrides.none
        // The model picked in Settings belongs to the agent for new chats.
        if chosen == newChat, let model = settings.newChatModel, let provider = live.modelProviders[model] {
            overrides.model = ModelSelection(provider: provider, model: model)
        }
        begin(agent: chosen, target: .new(profile: ProfileScope.normalized(chosen.profile), overrides: overrides))
    }

    /// Continues a recent chat by voice.
    public func openChat(_ chat: WatchChat) {
        guard demoScreen == nil else { return }
        begin(agent: chat.agent, target: .resume(chat.key))
    }

    /// `hermes://voice?profile=<name>` (a complication) starts a new voice chat; `hermes://chat?session=<id>&profile=<name>`
    /// (a notification) continues that chat by voice.
    @discardableResult
    public func handle(url: URL) -> Bool {
        if let profile = WatchVoiceLink.profile(in: url) {
            startNewVoiceChat(profile: profile)
            return true
        }
        guard url.scheme == "hermes", url.host == "chat",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let session = items.first(where: { $0.name == "session" })?.value, !session.isEmpty
        else { return false }
        let profile = items.first { $0.name == "profile" }?.value
        let key = SessionKey(id: session, profile: profile)
        let known = recentChats.first { $0.key == key }
        openChat(known ?? WatchChat(key: key, title: "", agent: agent(forProfile: profile), lastActive: nil, waitingForYou: false))
        return true
    }

    public func toggleMute() {
        live.run?.toggleMute()
    }

    /// Send now · Interrupt · Resume · Try again.
    public func primaryAction() {
        live.run?.primaryAction()
    }

    /// Ends the conversation (also while it connects) and closes the voice screen.
    public func endVoice() {
        guard let run = live.run else {
            if voice != nil { voice = nil }
            return
        }
        live.run = nil
        clearVoice()
        let previous = live.teardown
        live.teardown = Task {
            await previous?.value
            await run.end()
        }
    }

    /// Allow once or Deny, by tap. The sheet closes at once; when the answer does not arrive the request comes back.
    public func answerApproval(_ approval: WatchApproval, allow: Bool) {
        guard let host = live.run?.host else { return }
        _ = host.answerApproval(allow ? .once : .deny, requestID: approval.id)
    }

    /// Closes the approval sheet without an answer: the request stays open and the chat stays "Waiting for you".
    public func dismissApproval() {
        approvalDismissed = true
    }

    // MARK: Session

    private func begin(agent: WatchAgent, target: WatchVoiceRun.Target) {
        guard connection == .signedIn, let gateway = live.gateway, let dashboard = live.dashboard else { return }
        let run = WatchVoiceRun(
            agent: agent, target: target,
            environment: WatchVoiceRun.Environment(gateway: gateway, dashboard: dashboard, settings: settings)
        )
        run.onFinished = { [weak self, weak run] in
            guard let self, let run, live.run === run else { return }
            endVoice()
        }
        let previous = live.run
        live.run = run
        approvalDismissed = false
        live.lastApprovalID = nil
        waveform = Self.flatWaveform
        voice = run.frame().state
        // A conversation that is still ending (its microphone, its audio engine) goes first.
        let waiting = live.teardown
        live.teardown = Task {
            await waiting?.value
            await previous?.end()
            run.start()
        }
        follow(run)
    }

    private func clearVoice() {
        voice = nil
        approvalDismissed = false
        live.lastApprovalID = nil
        waveform = Self.flatWaveform
    }

    /// Mirrors the run into `voice` and `waveform` every time something it shows changes.
    private func follow(_ run: WatchVoiceRun) {
        guard live.run === run else { return }
        let frame = withObservationTracking {
            run.frame()
        } onChange: { [weak self, weak run] in
            Task { @MainActor in
                guard let self, let run else { return }
                self.follow(run)
            }
        }
        show(frame)
    }

    private func show(_ frame: WatchVoiceRun.Frame) {
        if voice != frame.state { voice = frame.state }
        // A new approval opens the sheet again; it stays closed once dismissed.
        let approvalID = frame.state.approval?.id
        if approvalID != live.lastApprovalID {
            live.lastApprovalID = approvalID
            approvalDismissed = false
        }
        let level: Float
        switch frame.state.phase {
        case .listening: level = frame.input
        case .speaking: level = frame.output
        default: level = 0
        }
        switch frame.state.phase {
        case .listening, .speaking:
            var bars = waveform
            bars.removeFirst()
            bars.append(Self.bar(for: level))
            waveform = bars
        default:
            if waveform != Self.flatWaveform { waveform = Self.flatWaveform }
        }
    }

    static let flatWaveform = [Double](repeating: 0.1, count: 14)

    /// A bar height (0…1) for a meter level (0…1): quiet speech stays visible.
    private static func bar(for level: Float) -> Double {
        0.1 + 0.9 * pow(Double(min(max(level, 0), 1)), 0.6)
    }
}
