import Foundation

/// Where a share goes.
public struct ShareDestination: Codable, Equatable, Sendable {
    /// What the destination is, from the fields below.
    public enum Kind: Equatable, Sendable {
        /// A new chat with `profile`.
        case newChat
        /// An existing chat of an agent.
        case chat(sessionID: String)
        /// The agent's Bot Chat (the Bots tab's one conversation per agent).
        case botChat
        /// A group chat (room) of the Bots tab.
        case room(id: String)
    }

    /// The agent that owns the chat; `nil` is the default agent.
    public var profile: String?
    /// The stored session to add to; `nil` starts a new chat with `profile`.
    public var sessionID: String?
    /// The share goes to `profile`'s Bot Chat (`sessionID` is not used).
    public var botChat: Bool
    /// The group chat the share goes to (`profile` and `sessionID` are not used).
    public var roomID: String?

    /// The gateway the destination was picked from (`ShareContext.serverID`). The app takes a share over only while it
    /// is signed in to that gateway; `nil` (a share made before this was kept) is accepted anywhere.
    public var serverID: String?

    public init(
        profile: String? = nil, sessionID: String? = nil, botChat: Bool = false, roomID: String? = nil, serverID: String? = nil
    ) {
        self.profile = profile
        self.sessionID = sessionID
        self.botChat = botChat
        self.roomID = roomID
        self.serverID = serverID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profile = try container.decodeIfPresent(String.self, forKey: .profile)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
        botChat = try container.decodeIfPresent(Bool.self, forKey: .botChat) ?? false
        roomID = try container.decodeIfPresent(String.self, forKey: .roomID)
        serverID = try container.decodeIfPresent(String.self, forKey: .serverID)
    }

    public var kind: Kind {
        if let roomID { return .room(id: roomID) }
        if botChat { return .botChat }
        if let sessionID { return .chat(sessionID: sessionID) }
        return .newChat
    }

    public var isNewChat: Bool { kind == .newChat }
}

/// One staged file of a share.
public struct ShareAttachment: Codable, Equatable, Sendable, Identifiable {
    /// The name the user knows it by ("IMG_0042.HEIC", "Quarterly report.pdf").
    public var filename: String
    /// Path of the file inside the share's folder ("2/IMG_0042.HEIC": every file has a folder of its own, so the name the
    /// user knows survives).
    public var storedName: String
    /// Uniform type identifier of the staged bytes, when known.
    public var typeIdentifier: String?
    public var size: Int
    public var isImage: Bool
    public var id: String { storedName }

    public init(filename: String, storedName: String, typeIdentifier: String?, size: Int, isImage: Bool) {
        self.filename = filename
        self.storedName = storedName
        self.typeIdentifier = typeIdentifier
        self.size = size
        self.isImage = isImage
    }
}

/// An item the share held that the sheet could not take, and why.
public struct ShareSkippedItem: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        case tooLarge, unreadable, unsupported, overLimit
    }

    public var filename: String?
    public var reason: Reason

    public init(filename: String?, reason: Reason) {
        self.filename = filename
        self.reason = reason
    }
}

/// A share waiting for the app (`manifest.json` of `Pending/<id>`).
public struct ShareImport: Codable, Equatable, Sendable, Identifiable {
    public static let currentVersion = 1

    public var version: Int
    public var id: String
    public var createdAt: Date
    public var destination: ShareDestination
    /// What the composer's field starts with: the user's note, then what was shared (text, page title and address).
    public var text: String
    public var attachments: [ShareAttachment]
    /// "Send" in the sheet: the app sends the message as soon as the files are loaded. "Open in Hermes" leaves it in the
    /// composer.
    public var autoSend: Bool

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        destination: ShareDestination,
        text: String,
        attachments: [ShareAttachment],
        autoSend: Bool
    ) {
        version = Self.currentVersion
        self.id = id
        self.createdAt = createdAt
        self.destination = destination
        self.text = text
        self.attachments = attachments
        self.autoSend = autoSend
    }
}

/// A share the app took over: its manifest and where each staged file is.
public struct ClaimedShare: Sendable {
    public let manifest: ShareImport
    public let directory: URL

    public func url(of attachment: ShareAttachment) -> URL {
        directory.appendingPathComponent(attachment.storedName)
    }
}

/// `hermes://share?id=<id>`: what the extension opens so the app takes the share over.
public enum ShareDeepLink {
    public static let scheme = "hermes"
    public static let host = "share"

    public static func url(forShare id: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url ?? URL(string: "\(scheme)://\(host)")!
    }

    /// The share a link names. `.some(nil)` is a share link without an id (the app looks at what waits); `nil` is any
    /// other URL.
    public static func parse(_ url: URL) -> String?? {
        guard url.scheme == scheme, url.host == host else { return nil }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "id" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        return .some(id)
    }
}
