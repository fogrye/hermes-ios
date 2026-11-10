import Foundation

/// What the app leaves for the share sheet: whether anybody is signed in, the agents and the recent chats. The sheet
/// picks a destination from it without a network call, a Keychain read or a socket.
public struct ShareContext: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public struct Agent: Codable, Hashable, Sendable, Identifiable {
        /// Profile name; `nil` is the default agent (the server's unscoped profile).
        public var profile: String?
        public var title: String
        /// File name inside `ShareContainer.avatars`.
        public var avatarFile: String?
        public var id: String { profile ?? "default" }

        public init(profile: String?, title: String, avatarFile: String? = nil) {
            self.profile = profile
            self.title = title
            self.avatarFile = avatarFile
        }
    }

    public struct Chat: Codable, Hashable, Sendable, Identifiable {
        /// Stored session id (unique within its agent).
        public var sessionID: String
        public var profile: String?
        public var title: String
        public var agentTitle: String?
        public var avatarFile: String?
        public var lastActive: Date?
        public var id: String { "\(profile ?? ""):\(sessionID)" }

        public init(
            sessionID: String,
            profile: String?,
            title: String,
            agentTitle: String? = nil,
            avatarFile: String? = nil,
            lastActive: Date? = nil
        ) {
            self.sessionID = sessionID
            self.profile = profile
            self.title = title
            self.agentTitle = agentTitle
            self.avatarFile = avatarFile
            self.lastActive = lastActive
        }
    }

    public var version: Int
    public var signedIn: Bool
    /// The gateway the account uses, for the line under the title ("kuvsh.pro").
    public var serverName: String?
    /// Identifies the gateway (a digest of its address): a share is stamped with it, so the app hands it only to the
    /// account it was made for. `nil` in a snapshot written before this was kept.
    public var serverID: String?
    public var agents: [Agent]
    public var chats: [Chat]
    public var updatedAt: Date

    public init(
        signedIn: Bool,
        serverName: String? = nil,
        serverID: String? = nil,
        agents: [Agent] = [],
        chats: [Chat] = [],
        updatedAt: Date = Date()
    ) {
        version = Self.currentVersion
        self.signedIn = signedIn
        self.serverName = serverName
        self.serverID = serverID
        self.agents = agents
        self.chats = chats
        self.updatedAt = updatedAt
    }

    /// Nobody is signed in: the sheet says so instead of offering destinations.
    public static func signedOut(at date: Date = Date()) -> Self { Self(signedIn: false, updatedAt: date) }
}

/// Reads and writes the snapshot.
public struct ShareContextStore: Sendable {
    public let container: ShareContainer

    public init(container: ShareContainer) {
        self.container = container
    }

    /// `nil` when the app never wrote one (it has not been opened since it was installed) or the file is not ours.
    public func read() -> ShareContext? {
        guard let data = try? Data(contentsOf: container.contextFile),
              let context = try? Self.decoder.decode(ShareContext.self, from: data),
              context.version <= ShareContext.currentVersion else { return nil }
        return context
    }

    public func write(_ context: ShareContext) throws {
        try FileManager.default.createDirectory(at: container.root, withIntermediateDirectories: true)
        try Self.encoder.encode(context).write(to: container.contextFile, options: .atomic)
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
