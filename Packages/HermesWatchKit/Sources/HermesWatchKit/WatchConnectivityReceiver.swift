#if os(watchOS)
import Foundation
import WatchConnectivity

/// Receives the iPhone's hand-off (`WatchHandoff`, the application context): what it holds when the session activates and
/// every update after that.
final class WatchConnectivityReceiver: NSObject, WCSessionDelegate, @unchecked Sendable { // `onHandoff` is set once and Sendable
    private let onHandoff: @Sendable (WatchHandoff) -> Void

    init(onHandoff: @escaping @Sendable (WatchHandoff) -> Void) {
        self.onHandoff = onHandoff
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        guard activationState == .activated else { return }
        deliver(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        deliver(applicationContext)
    }

    private func deliver(_ context: [String: Any]) {
        guard let handoff = WatchHandoff.decode(context: context) else { return }
        onHandoff(handoff)
    }
}
#endif
