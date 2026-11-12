import Foundation
import HermesCore

/// A chat that was never saved on this device, opened while the server cannot be reached.
extension ChatViewModel {
    /// The stored chat has no saved transcript here and the connection is down: the screen says so in place of a skeleton or
    /// a blocking error (the bar and the composer stay; the transcript loads when the connection returns).
    var isUnavailableOffline: Bool {
        guard storedSessionID != nil, phase != .ready else { return false }
        switch connection {
        case .reconnecting, .disconnected, .failed: return true
        case .connecting, .connected: return false
        }
    }
}
