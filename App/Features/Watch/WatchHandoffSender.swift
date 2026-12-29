import Foundation
import HermesCore
import HermesWatchKit
import WatchConnectivity

/// Pushes the signed-in account (and the agent new chats start with) to the paired Apple Watch through
/// `WCSession.updateApplicationContext`. The latest hand-off is remembered and delivered as soon as the session is
/// activated and the Watch app is installed. Nothing sensitive is logged.
@MainActor
final class WatchHandoffSender: NSObject, WCSessionDelegate {
    private var activated = false
    private var started = false
    private var pending: WatchHandoff?
    /// What the system already holds, to skip identical re-sends (account and profile only; `sentAt` always differs).
    private var delivered: WatchHandoff?

    /// Hands the Watch the current account (`nil`: signed out) and the agent for new chats.
    func send(account: Account?, newChatProfile: String?) {
        guard WCSession.isSupported() else { return }
        pending = WatchHandoff(account: account, newChatProfile: newChatProfile)
        start()
        flush()
    }

    private func start() {
        guard !started else { return }
        started = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    private func flush() {
        guard let handoff = pending, activated else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        if let delivered, delivered.account == handoff.account, delivered.newChatProfile == handoff.newChatProfile {
            pending = nil
            return
        }
        do {
            try session.updateApplicationContext(try handoff.context())
            delivered = handoff
            pending = nil
        } catch {
            AppLog.auth.error("handing the account to the Watch failed: \(String(describing: error), privacy: .private)")
        }
    }

    // MARK: WCSessionDelegate

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        let isActive = activationState == .activated
        Task { @MainActor in
            self.activated = isActive
            self.flush()
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            // A newly installed (or reinstalled) Watch app has no context yet.
            self.delivered = nil
            self.flush()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // A switch of paired Watch: activate again for the new one.
        session.activate()
    }
}
