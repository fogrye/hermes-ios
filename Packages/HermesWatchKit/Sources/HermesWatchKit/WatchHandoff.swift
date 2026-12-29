import Foundation
import HermesCore

/// What the iPhone hands the Watch over WatchConnectivity (`updateApplicationContext`, key `contextKey`): the signed-in
/// account (server and sign-in) and the agent new chats start with. The Watch then talks to the server itself.
/// `account == nil` means the iPhone signed out: the Watch forgets its account and shows "Looking for iPhone…".
public struct WatchHandoff: Codable, Sendable, Equatable {
    public static let contextKey = "hermes.handoff"

    public var account: Account?
    /// The iPhone's agent for new chats (`nil`: the default agent). The Watch uses it until the user picks one there.
    public var newChatProfile: String?
    public var sentAt: Date

    public init(account: Account?, newChatProfile: String?, sentAt: Date = Date()) {
        self.account = account
        self.newChatProfile = newChatProfile
        self.sentAt = sentAt
    }

    /// The application-context dictionary for `WCSession.updateApplicationContext`.
    public func context() throws -> [String: Any] {
        [Self.contextKey: try JSONEncoder().encode(self)]
    }

    /// Reads a received application context; `nil` when it carries no hand-off.
    public static func decode(context: [String: Any]) -> Self? {
        guard let data = context[contextKey] as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
