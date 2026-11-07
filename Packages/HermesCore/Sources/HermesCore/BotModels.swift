import Foundation

/// A session reference embedded in a profile row (`last_session`, `canonical_session`).
public struct BotSessionRef: Hashable, Sendable, Decodable {
    /// The durable registry id (the identity of the session).
    public var id: String
    /// The compression-lineage tip: the live session the durable id currently maps to (equal to `id` until the conversation
    /// is compacted). Desktop opens this one.
    public var resolvedID: String?
    public var title: String?
    public var preview: String?
    public var lastActive: Date?
    public var messageCount: Int?

    /// The session to open for this reference.
    public var openID: String { resolvedID ?? id }

    public init(
        id: String,
        resolvedID: String? = nil,
        title: String? = nil,
        preview: String? = nil,
        lastActive: Date? = nil,
        messageCount: Int? = nil
    ) {
        self.id = id
        self.resolvedID = resolvedID
        self.title = title
        self.preview = preview
        self.lastActive = lastActive
        self.messageCount = messageCount
    }

    enum CodingKeys: String, CodingKey {
        case id, title, preview
        case resolvedID = "resolved_id"
        case lastActive = "last_active"
        case startedAt = "started_at"
        case messageCount = "message_count"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        resolvedID = (try? c.decodeIfPresent(String.self, forKey: .resolvedID)).flatMap { $0.isEmpty ? nil : $0 }
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        preview = try? c.decodeIfPresent(String.self, forKey: .preview)
        lastActive = c.unixDate(.lastActive) ?? c.unixDate(.startedAt)
        messageCount = try? c.decodeIfPresent(Int.self, forKey: .messageCount)
    }
}

/// Desktop's per-bot presentation metadata (`ui_meta["hermes-bots"]`).
public struct BotMeta: Hashable, Sendable, Decodable {
    public var color: String?
    /// Data URL of a custom image when `imageKind == "photo"`.
    public var image: String?
    public var imageKind: String?
    public var title: String?
    public var description: String?
    public var pinned: Bool
    public var hidden: Bool
    /// Avatar shape: one of Desktop's flat shapes (`circle`, `squircle`, `pill`, `triangle`, `hexagon`, `cloud`, `drop`) or a
    /// generated face (`blobatar`, `blobatar:<seed>`, `blobatar:<seed>:<kind>`). Free-form on the wire; anything else draws a circle.
    public var shape: String?
    /// Set by Desktop when the look was customised by hand.
    public var custom: Bool
    /// The user-made section the bot is filed under (Desktop's "sections"); the name rides along so a client that never
    /// made the section can rebuild its heading.
    public var sectionID: String?
    public var sectionName: String?
    /// Group names the bot belongs to (Desktop-driven group chats; read-only here).
    public var groups: [String]
    /// Creation time (ms since 1970) written by Desktop; a new bot tops the list until another one is used.
    public var created: Double?
    /// A short emoji shown instead of the initials. Not a Desktop field: Desktop keeps unknown keys and ignores them.
    public var emoji: String?

    public init(
        color: String? = nil,
        image: String? = nil,
        imageKind: String? = nil,
        title: String? = nil,
        description: String? = nil,
        pinned: Bool = false,
        hidden: Bool = false,
        shape: String? = nil,
        custom: Bool = false,
        sectionID: String? = nil,
        sectionName: String? = nil,
        groups: [String] = [],
        created: Double? = nil,
        emoji: String? = nil
    ) {
        self.color = color
        self.image = image
        self.imageKind = imageKind
        self.title = title
        self.description = description
        self.pinned = pinned
        self.hidden = hidden
        self.shape = shape
        self.custom = custom
        self.sectionID = sectionID
        self.sectionName = sectionName
        self.groups = groups
        self.created = created
        self.emoji = emoji
    }

    enum CodingKeys: String, CodingKey {
        case color, image, title, description, pinned, hidden, shape, custom, groups, created, emoji
        case imageKind
        case sectionID = "sectionId"
        case sectionName
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        color = try? c.decodeIfPresent(String.self, forKey: .color)
        image = try? c.decodeIfPresent(String.self, forKey: .image)
        imageKind = try? c.decodeIfPresent(String.self, forKey: .imageKind)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        pinned = c.flexibleBool(.pinned)
        hidden = c.flexibleBool(.hidden)
        shape = (try? c.decodeIfPresent(String.self, forKey: .shape)).flatMap { $0.isEmpty ? nil : $0 }
        custom = c.flexibleBool(.custom)
        sectionID = (try? c.decodeIfPresent(String.self, forKey: .sectionID)).flatMap { $0.isEmpty ? nil : $0 }
        sectionName = (try? c.decodeIfPresent(String.self, forKey: .sectionName)).flatMap { $0.isEmpty ? nil : $0 }
        groups = (try? c.decodeIfPresent([String].self, forKey: .groups)) ?? []
        created = try? c.decodeIfPresent(Double.self, forKey: .created)
        emoji = (try? c.decodeIfPresent(String.self, forKey: .emoji)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// A bot is a Hermes profile (row of the `profiles.list` RPC).
public struct BotProfile: Hashable, Sendable, Decodable, Identifiable {
    /// Profile name; also the `profile` scope for every request about this bot.
    public var name: String
    public var displayName: String?
    public var description: String?
    public var model: String?
    public var provider: String?
    public var isDefault: Bool
    public var hasAvatar: Bool
    public var lastSession: BotSessionRef?
    /// The bot's "Bot Chat" session, when it exists.
    public var canonicalSession: BotSessionRef?
    /// A worker session is running a turn right now.
    public var isWorking: Bool
    public var meta: BotMeta?
    /// The `hermes-bots` object exactly as the server holds it (keys this app does not know included), for merging writes.
    public var rawMeta: JSONValue?
    /// Revision of `hermes-bots` for compare-and-set writes; `nil` when the server does not report revisions.
    public var metaRevision: Int?

    public var id: String { name }

    /// Desktop shows the default profile as "Hermes".
    public var title: String {
        if let meta = meta?.title, !meta.isEmpty { return meta }
        if let displayName, !displayName.isEmpty { return displayName }
        return isDefault && name == "default" ? "Hermes" : name
    }

    /// Most recent activity across the bot chat and its last session.
    public var lastActive: Date? {
        [canonicalSession?.lastActive, lastSession?.lastActive].compactMap { $0 }.max()
    }

    /// What orders the Bots list, as in Desktop: the newest of the bot's creation and its last message, so a freshly
    /// created bot tops the list until another one is used.
    public var activity: Date? {
        let created = meta?.created.map { Date(timeIntervalSince1970: $0 / 1000) }
        return [created, lastActive].compactMap { $0 }.max()
    }

    public init(
        name: String,
        displayName: String? = nil,
        description: String? = nil,
        model: String? = nil,
        provider: String? = nil,
        isDefault: Bool = false,
        hasAvatar: Bool = false,
        lastSession: BotSessionRef? = nil,
        canonicalSession: BotSessionRef? = nil,
        isWorking: Bool = false,
        meta: BotMeta? = nil,
        rawMeta: JSONValue? = nil,
        metaRevision: Int? = nil
    ) {
        self.name = name
        self.displayName = displayName
        self.description = description
        self.model = model
        self.provider = provider
        self.isDefault = isDefault
        self.hasAvatar = hasAvatar
        self.lastSession = lastSession
        self.canonicalSession = canonicalSession
        self.isWorking = isWorking
        self.meta = meta
        self.rawMeta = rawMeta
        self.metaRevision = metaRevision
    }

    enum CodingKeys: String, CodingKey {
        case name, description, model, provider
        case displayName = "display_name"
        case isDefault = "is_default"
        case hasAvatar = "has_avatar"
        case lastSession = "last_session"
        case canonicalSession = "canonical_session"
        case workerSession = "worker_session"
        case uiMeta = "ui_meta"
        case uiMetaRevisions = "ui_meta_revisions"
    }

    private struct UIMeta: Decodable {
        var bots: JSONValue?
        enum CodingKeys: String, CodingKey { case bots = "hermes-bots" }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bots = try? c.decodeIfPresent(JSONValue.self, forKey: .bots)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        displayName = (try? c.decodeIfPresent(String.self, forKey: .displayName)).flatMap { $0.isEmpty ? nil : $0 }
        description = (try? c.decodeIfPresent(String.self, forKey: .description)).flatMap { $0.isEmpty ? nil : $0 }
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        provider = try? c.decodeIfPresent(String.self, forKey: .provider)
        isDefault = c.flexibleBool(.isDefault)
        hasAvatar = c.flexibleBool(.hasAvatar)
        lastSession = try? c.decodeIfPresent(BotSessionRef.self, forKey: .lastSession)
        canonicalSession = try? c.decodeIfPresent(BotSessionRef.self, forKey: .canonicalSession)
        isWorking = (try? c.decodeIfPresent(JSONValue.self, forKey: .workerSession)).map { !$0.isNull } ?? false
        let rawUIMeta = (try? c.decodeIfPresent(UIMeta.self, forKey: .uiMeta))?.bots
        rawMeta = rawUIMeta
        meta = rawUIMeta.flatMap { value in
            (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode(BotMeta.self, from: $0) }
        }
        if let revisions = try? c.decodeIfPresent([String: Int].self, forKey: .uiMetaRevisions) {
            metaRevision = revisions["hermes-bots"] ?? 0
        } else {
            metaRevision = nil
        }
    }
}
