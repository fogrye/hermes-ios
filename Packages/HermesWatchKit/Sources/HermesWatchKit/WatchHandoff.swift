import Foundation
import HermesCore

/// What the iPhone hands the Watch over WatchConnectivity (`updateApplicationContext`, key `contextKey`): the signed-in
/// account (server and sign-in) and the agent new chats start with. The Watch then talks to the server itself.
/// `account == nil` means the iPhone signed out: the Watch forgets its account and shows "Looking for iPhone…".
///
/// **The account carries no refresh token, ever.** The server rotates the refresh token on every use and revokes the whole
/// sign-in when an already-rotated one comes back, so only the iPhone may hold and use it. The Watch gets the access token
/// (and its expiry) and asks the iPhone for a new one when it runs out (`renewKey` message, answered under `tokensKey`).
public struct WatchHandoff: Codable, Sendable, Equatable {
    public static let contextKey = "hermes.handoff"

    public var account: Account?
    /// The iPhone's agent for new chats (`nil`: the default agent). The Watch uses it until the user picks one there.
    public var newChatProfile: String?
    /// The iPhone's device id with the server's plugin: the Watch reports what it sends under it.
    public var deviceID: String?
    public var sentAt: Date

    public init(account: Account?, newChatProfile: String?, deviceID: String? = nil, sentAt: Date = Date()) {
        self.account = account?.withoutRefreshToken
        self.newChatProfile = newChatProfile
        self.deviceID = deviceID
        self.sentAt = sentAt
    }

    /// A hand-off from an iPhone build that still sent the refresh token: it is dropped on arrival.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        account = try container.decodeIfPresent(Account.self, forKey: .account)?.withoutRefreshToken
        newChatProfile = try container.decodeIfPresent(String.self, forKey: .newChatProfile)
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
        sentAt = try container.decode(Date.self, forKey: .sentAt)
    }

    enum CodingKeys: String, CodingKey { case account, newChatProfile, deviceID, sentAt }

    /// The application-context dictionary for `WCSession.updateApplicationContext`.
    public func context() throws -> [String: Any] {
        [Self.contextKey: try JSONEncoder().encode(self)]
    }

    /// The application-context reply a renewal request is answered with.
    public static let tokensKey = "hermes.tokens"
    /// The key of a renewal request: the stale access token the Watch was refused with.
    public static let renewKey = "hermes.renew"

    /// Reads a received application context; `nil` when it carries no hand-off.
    public static func decode(context: [String: Any]) -> Self? {
        guard let data = context[contextKey] as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

extension Account {
    /// The account as the Watch may hold it: the same sign-in without the refresh token (the iPhone alone rotates it).
    public var withoutRefreshToken: Account {
        guard case var .bearer(tokens) = credential, tokens.refreshToken != nil else { return self }
        tokens.refreshToken = nil
        var copy = self
        copy.credential = .bearer(tokens)
        return copy
    }
}
