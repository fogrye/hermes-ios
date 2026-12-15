import Foundation
import HermesCore
import HermesVoice
import Observation

/// The voice mode of one chat: what its composer and voice bar read, and the chat side of a running conversation
/// (`VoiceTurnHosting`, answered by the chat model, see `ChatViewModel+Voice`). The session itself lives in the
/// coordinator, which allows one at a time.
@MainActor
@Observable
final class VoiceChatController: VoiceTurnHosting {
    /// The coordinator starts this chat's session at once when the chat opens (Siri, `hermes://voice`).
    @ObservationIgnored var startsWhenReady = false
    @ObservationIgnored private let coordinator: VoiceSessionCoordinator?
    @ObservationIgnored private weak var chat: ChatViewModel?
    /// Shown by the meter while no session runs (the bar is not on screen then).
    @ObservationIgnored private let idleLevels = VoiceLevels()

    init(coordinator: VoiceSessionCoordinator?) {
        self.coordinator = coordinator
    }

    func attach(_ chat: ChatViewModel) {
        self.chat = chat
    }

    // MARK: What the views read

    var isAvailable: Bool { coordinator?.isAvailable == true }

    var isActive: Bool { coordinator?.active === self }

    var phase: VoicePhase {
        guard isActive, let coordinator else { return .idle }
        return coordinator.session?.phase ?? .connecting
    }

    /// What the user said: live while they speak, then kept (see `VoiceSessionControlling.userText`).
    var userText: String { isActive ? coordinator?.session?.userText ?? "" : "" }

    /// Speech heard in the open utterance: the "Send now" button's condition.
    var hasHeardSpeech: Bool { isActive ? coordinator?.session?.hasHeardSpeech ?? false : false }

    /// An approval waits for "approve" or "deny" (the bar says so instead of "Waiting for your answer").
    var awaitsVoiceApproval: Bool { isActive ? coordinator?.session?.awaitsVoiceApproval ?? false : false }

    var isMuted: Bool { isActive ? coordinator?.session?.isMuted ?? false : false }

    var talkMode: VoiceTalkMode { coordinator?.preferences.voiceTalkMode ?? .handsFree }

    var engineLabel: String? { isActive ? coordinator?.liveEngineName : nil }

    /// The running session's levels (one instance for as long as the session lasts, which is as long as the bar is shown).
    var levels: VoiceLevels { (isActive ? coordinator?.session?.levels : nil) ?? idleLevels }

    var readAloud: ReadAloudController? { coordinator?.readAloud }

    var runtimeID: String? { chat?.runtime?.runtimeID }

    // MARK: What the conversation reads about this chat

    var profile: String? { chat?.target.profile }
    var storedSessionID: String? { chat?.storedSessionID }
    var title: String? { chat?.title }

    // MARK: Intents

    func start() {
        guard let coordinator, !isActive else { return }
        chat?.composer.haptics.recordStart()
        Task { await coordinator.start(self) }
    }

    func end() {
        guard isActive else { return }
        chat?.composer.haptics.recordStop()
        Task { await endAndWait() }
    }

    /// Ends this chat's session (a chat leaving the screen waits for it).
    func endAndWait() async {
        await coordinator?.end(self)
    }

    func toggleMute() {
        guard isActive, let session = coordinator?.session else { return }
        session.setMuted(!session.isMuted)
    }

    func primaryTapped() {
        guard isActive else { return }
        coordinator?.session?.primaryAction()
    }

    func holdBegan() {
        guard isActive else { return }
        coordinator?.session?.holdBegan()
    }

    func holdEnded() {
        guard isActive else { return }
        coordinator?.session?.holdEnded()
    }

    /// A notice in this chat's composer. A problem (not a heads-up) also taps the warning haptic.
    func notify(_ message: String, offersSettings: Bool = false, isInfo: Bool = false) {
        guard let chat else { return }
        chat.composer.notice = DictationNotice(message: message, offersSettings: offersSettings, isInfo: isInfo)
        if !isInfo { chat.composer.haptics.warning() }
    }

    // MARK: VoiceTurnHosting

    var isTurnRunning: Bool { chat?.voiceIsTurnRunning ?? false }
    var isConnected: Bool { chat?.voiceIsConnected ?? false }
    var pendingInput: VoicePendingInput { chat?.voicePendingInput ?? .none }
    var pendingApproval: VoiceApprovalPrompt? { chat?.voicePendingApproval }

    func answerApproval(_ choice: ApprovalChoice, requestID: String) -> Bool {
        chat?.voiceAnswerApproval(choice, requestID: requestID) ?? false
    }

    func replySegments() -> [VoiceReplySegment] { chat?.voiceReplySegments() ?? [] }
    func activeToolLabel() -> String? { chat?.voiceActiveToolLabel() }
    func liveSeedHistory() -> [VoiceLiveHistoryMessage] { chat?.voiceSeedHistory() ?? [] }

    func submit(_ text: String, origin: PromptOrigin) async throws {
        try await chat?.voiceSubmit(text, origin: origin)
    }

    func interrupt() async {
        await chat?.voiceInterrupt()
    }

    func park(_ text: String) {
        chat?.voicePark(text)
    }
}
