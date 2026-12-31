import Foundation
import HermesCore
import HermesNetworking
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
            if isInVoice { isInVoice = false }
            return
        }
        live.run = nil
        clearVoice()
        let previous = live.teardown
        live.teardown = Task {
            await previous?.value
            await run.end()
        }
        // The chat list was not refreshed while the chat ran: once now.
        if live.gateway != nil { scheduleChatsRefresh() }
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
        let reporter = live.sentReporter ?? WatchSentReporter { [weak self] storedID in
            // Read at each try: the account (its client) may have changed, and the phone's id may have arrived meanwhile.
            guard let self, let dashboard = live.dashboard, let deviceID = live.phoneDeviceID else { return }
            _ = try await dashboard.reportOwnSessions(deviceID: deviceID, sessionIDs: [storedID], sent: [storedID])
        }
        live.sentReporter = reporter
        let run = WatchVoiceRun(
            agent: agent, target: target,
            environment: WatchVoiceRun.Environment(
                gateway: gateway, dashboard: dashboard, settings: settings, sent: { reporter.sent($0) }
            )
        )
        run.onFinished = { [weak self, weak run] in
            guard let self, let run, live.run === run else { return }
            endVoice()
        }
        run.setOutputVolume(volume)
        let previous = live.run
        live.run = run
        isInVoice = true
        approvalDismissed = false
        live.lastApprovalID = nil
        live.approvalTask?.cancel()
        live.approvalTask = nil
        stopWaveform()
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
        isInVoice = false
        approvalDismissed = false
        live.lastApprovalID = nil
        live.approvalTask?.cancel()
        live.approvalTask = nil
        stopWaveform()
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
            live.approvalTask?.cancel()
            live.approvalTask = nil
            if approvalID != nil {
                // An approval nobody answers ends the chat, wrist down or not.
                live.approvalTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(300))
                    guard let self, !Task.isCancelled else { return }
                    live.approvalTask = nil
                    endVoice()
                }
            }
        }
        switch frame.state.phase {
        case .listening, .speaking:
            // Quantised: the meter's noise floor in silence must not count as a new level, or the ticker never rests.
            let raw = frame.state.phase == .listening ? frame.input : frame.output
            let level: Float = raw < 0.02 ? 0 : (raw * 20).rounded() / 20
            if level != live.level {
                live.level = level
                live.levelFresh = true
            }
            let resting = level == 0 && waveform.allSatisfy { $0 == Self.floorBar }
            if live.visible, !resting { startWaveform() }
        default:
            live.level = 0
            live.levelFresh = false
            stopWaveform()
            if waveform != Self.flatWaveform { waveform = Self.flatWaveform }
        }
    }

    /// Moves the waveform at ~12 Hz from the newest audio level; with no new level it decays toward flat, then stops.
    private func startWaveform() {
        guard live.waveformTask == nil else { return }
        live.waveformTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(83))
                guard let self, !Task.isCancelled, tickWaveform() else { return }
            }
        }
    }

    private func stopWaveform() {
        live.waveformTask?.cancel()
        live.waveformTask = nil
    }

    /// `false` once the bars are flat and nothing is coming.
    private func tickWaveform() -> Bool {
        var level = live.level
        if live.levelFresh {
            live.levelFresh = false
        } else {
            level = level < 0.02 ? 0 : level * 0.6
            live.level = level
        }
        if level == 0, waveform.allSatisfy({ $0 == Self.floorBar }) {
            live.waveformTask = nil
            return false
        }
        var bars = waveform
        bars.removeFirst()
        bars.append(Self.bar(for: level))
        waveform = bars
        return true
    }

    static let floorBar = 0.1
    static let flatWaveform = [Double](repeating: floorBar, count: 14)

    /// A bar height (0…1) for a meter level (0…1): quiet speech stays visible.
    static func bar(for level: Float) -> Double {
        floorBar + 0.9 * pow(Double(min(max(level, 0), 1)), 0.6)
    }
}
