#if os(watchOS)
import Foundation
import HermesCore
import WatchConnectivity

/// Why the iPhone could not hand over a new access token.
enum WatchRenewalError: Error {
    case phoneUnreachable
    case badReply
}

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

    /// Asks the iPhone, which alone holds the refresh token, for an access token to replace `stale`. The Watch never refreshes
    /// on its own: a second holder of the rotating refresh token gets the whole sign-in revoked.
    func renewTokens(replacing stale: String) async throws -> TokenSet {
        guard WCSession.isSupported() else { throw WatchRenewalError.phoneUnreachable }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { throw WatchRenewalError.phoneUnreachable }
        return try await withCheckedThrowingContinuation { continuation in
            session.sendMessage([WatchHandoff.renewKey: stale], replyHandler: { reply in
                guard let data = reply[WatchHandoff.tokensKey] as? Data,
                      let tokens = try? JSONDecoder().decode(TokenSet.self, from: data) else {
                    continuation.resume(throwing: WatchRenewalError.badReply)
                    return
                }
                continuation.resume(returning: tokens)
            }, errorHandler: { error in
                continuation.resume(throwing: error)
            })
        }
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
