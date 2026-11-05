import Foundation
import HermesCore

/// Model, reasoning and speed changes need the chat's runtime session.
extension ChatViewModel {
    /// The runtime session id for a `config.set`: the live one, a stored session resumed on demand (the request is shared
    /// with the attach that may be running), or `nil` for a chat that has no session yet (its picks ride on `session.create`).
    func runtimeIDForModelChange() async throws -> String? {
        if let runtime { return runtime.runtimeID }
        guard let stored = storedSessionID else { return nil }
        return try await resume(stored).runtimeID
    }
}
