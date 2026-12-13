import AVFAudio
import Foundation
import HermesVoice
import UIKit
@preconcurrency import WebRTC

/// Owns the shared audio session for a GPT-Live call. WebRTC runs in manual-audio mode: this link
/// activates the session, tells WebRTC when it may use it, and pauses/resumes around interruptions
/// and route changes. A pause never ends the call.
@MainActor
final class LiveAudioLink {
    /// The call's audio paused (`true`) or came back (`false`).
    var onPausedChanged: (@MainActor (Bool) -> Void)?

    private let tuning: VoiceTuning
    private var observers: [NSObjectProtocol] = []
    private var isRunning = false
    private var isPaused = false
    private var isWebRTCAudioOn = false
    private var resumeTask: Task<Void, Never>?

    init(tuning: VoiceTuning = .standard) {
        self.tuning = tuning
    }

    func start() throws {
        guard !isRunning else { return }
        try applySession(activate: true)
        isRunning = true
        isPaused = false
        enableWebRTCAudio()
        observe()
    }

    func stop() {
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        observers = []
        resumeTask?.cancel()
        resumeTask = nil
        guard isRunning else { return }
        isRunning = false
        isPaused = false
        disableWebRTCAudio()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Session

    private func applySession(activate: Bool) throws {
        let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .defaultToSpeaker]
        let configuration = RTCAudioSessionConfiguration.webRTC()
        configuration.category = AVAudioSession.Category.playAndRecord.rawValue
        configuration.mode = AVAudioSession.Mode.voiceChat.rawValue
        configuration.categoryOptions = options
        RTCAudioSessionConfiguration.setWebRTC(configuration)
        let rtc = RTCAudioSession.sharedInstance()
        rtc.useManualAudio = true
        if !isRunning { rtc.isAudioEnabled = false }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
        if activate { try session.setActive(true) }
    }

    private func enableWebRTCAudio() {
        guard !isWebRTCAudioOn else { return }
        isWebRTCAudioOn = true
        let rtc = RTCAudioSession.sharedInstance()
        rtc.audioSessionDidActivate(AVAudioSession.sharedInstance())
        rtc.isAudioEnabled = true
    }

    private func disableWebRTCAudio() {
        guard isWebRTCAudioOn else { return }
        isWebRTCAudioOn = false
        let rtc = RTCAudioSession.sharedInstance()
        rtc.isAudioEnabled = false
        rtc.audioSessionDidDeactivate(AVAudioSession.sharedInstance())
    }

    // MARK: Notifications

    private func observe() {
        let center = NotificationCenter.default
        // Notifications can arrive on any thread: extract values there, then hop.
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
                Task { @MainActor [weak self] in
                    switch type {
                    case .began?: self?.interruptionBegan()
                    case .ended?: self?.tryResume()
                    default: break
                    }
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                Task { @MainActor [weak self] in self?.routeChanged(reason) }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in self?.tryResume() }
            }
        ]
    }

    private func interruptionBegan() {
        guard isRunning, !isPaused else { return }
        pause()
    }

    /// Resumes whether or not the system says it should; a failed resume is retried shortly.
    private func tryResume() {
        guard isRunning, isPaused else { return }
        if !resume() { scheduleResume() }
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
        guard isRunning, reason != .categoryChange else { return }
        if isPaused {
            tryResume()
            return
        }
        do {
            try applySession(activate: true)
        } catch {
            pause()
            scheduleResume()
        }
    }

    private func pause() {
        isPaused = true
        disableWebRTCAudio()
        onPausedChanged?(true)
    }

    @discardableResult
    private func resume() -> Bool {
        guard isRunning, isPaused else { return true }
        do {
            try applySession(activate: true)
        } catch {
            return false
        }
        resumeTask?.cancel()
        resumeTask = nil
        isPaused = false
        enableWebRTCAudio()
        onPausedChanged?(false)
        return true
    }

    private func scheduleResume() {
        resumeTask?.cancel()
        let delays = tuning.resumeDelays.filter { $0 > .zero }
        resumeTask = Task { [weak self] in
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, self.isRunning, self.isPaused else { return }
                if self.resume() { return }
            }
        }
    }
}
