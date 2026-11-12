import Foundation

/// What the app leaves for the share sheet: whether anybody is signed in, the agents, their Bot Chats, the group chats
/// and the recent chats. The sheet picks a destination from it without a network call, a Keychain read or a socket.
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

    /// A group chat (room) of the Bots tab.
    public struct GroupChat: Codable, Hashable, Sendable, Identifiable {
        /// One of the bots in the room: the face the row draws.
        public struct Member: Codable, Hashable, Sendable {
            public var title: String
            /// File name inside `ShareContainer.avatars`; `nil` draws the initial.
            public var avatarFile: String?

            public init(title: String, avatarFile: String? = nil) {
                self.title = title
                self.avatarFile = avatarFile
            }
        }

        public var roomID: String
        public var name: String
        public var members: [Member]
        public var lastActive: Date?
        public var id: String { roomID }

        public init(roomID: String, name: String, members: [Member], lastActive: Date? = nil) {
            self.roomID = roomID
            self.name = name
            self.members = members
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
    /// The agents whose Bot Chat takes a share, the most recently active first.
    public var botChats: [Agent]
    /// The group chats, the most recently active first.
    public var groupChats: [GroupChat]
    public var chats: [Chat]
    public var updatedAt: Date

    public init(
        signedIn: Bool,
        serverName: String? = nil,
        serverID: String? = nil,
        agents: [Agent] = [],
        botChats: [Agent] = [],
        groupChats: [GroupChat] = [],
        chats: [Chat] = [],
        updatedAt: Date = Date()
    ) {
        version = Self.currentVersion
        self.signedIn = signedIn
        self.serverName = serverName
        self.serverID = serverID
        self.agents = agents
        self.botChats = botChats
        self.groupChats = groupChats
        self.chats = chats
        self.updatedAt = updatedAt
    }

    /// A snapshot written before Bot Chats and group chats were offered has neither list.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        signedIn = try container.decode(Bool.self, forKey: .signedIn)
        serverName = try container.decodeIfPresent(String.self, forKey: .serverName)
        serverID = try container.decodeIfPresent(String.self, forKey: .serverID)
        agents = try container.decode([Agent].self, forKey: .agents)
        botChats = try container.decodeIfPresent([Agent].self, forKey: .botChats) ?? []
        groupChats = try container.decodeIfPresent([GroupChat].self, forKey: .groupChats) ?? []
        chats = try container.decode([Chat].self, forKey: .chats)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    /// Every avatar file the snapshot names; the app keeps these and removes the rest.
    public var avatarFiles: Set<String> {
        var names = Set(agents.compactMap(\.avatarFile))
        names.formUnion(botChats.compactMap(\.avatarFile))
        names.formUnion(groupChats.flatMap { $0.members.compactMap(\.avatarFile) })
        names.formUnion(chats.compactMap(\.avatarFile))
        return names
    }

    /// Nobody is signed in: the sheet says so instead of offering destinations.
    public static func signedOut(at date: Date = Date()) -> Self { Self(signedIn: false, updatedAt: date) }
}

/// What a pick in the sheet means to the app, stamped with the gateway it was made from (`ShareContext.serverID`).
extension ShareContext.Agent {
    /// A new chat with this agent.
    public func newChatDestination(serverID: String?) -> ShareDestination {
        ShareDestination(profile: profile, serverID: serverID)
    }

    /// This agent's Bot Chat.
    public func botChatDestination(serverID: String?) -> ShareDestination {
        ShareDestination(profile: profile, botChat: true, serverID: serverID)
    }
}

extension ShareContext.Chat {
    public func destination(serverID: String?) -> ShareDestination {
        ShareDestination(profile: profile, sessionID: sessionID, serverID: serverID)
    }
}

extension ShareContext.GroupChat {
    public func destination(serverID: String?) -> ShareDestination {
        ShareDestination(roomID: roomID, serverID: serverID)
    }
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
