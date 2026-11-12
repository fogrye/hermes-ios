import Foundation

// Hosted group chats ("rooms"): the models of the gateway's `groups.*` RPCs (Hermes 0.23, `tui_gateway/methods_groups.py`,
// `gateway/hosted_room*.py`; contract `apps/shared/src/gateway-contract.openrpc.json`). Every decoder tolerates unknown
// fields and missing optional ones: the server evolves and legacy rooms carry older rows.

/// Pulls values out of a room payload the lenient way the server's evolving rows need.
extension JSONValue {
    /// A string member, `nil` when absent, `null` or empty.
    func roomText(_ key: String) -> String? {
        guard let text = self[key]?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    /// Epoch seconds as the server writes them (`created_at`, `updated_at`).
    func roomDate(_ key: String) -> Date? {
        self[key]?.doubleValue.map { Date(timeIntervalSince1970: $0) }
    }
}

/// One participant of a room: a bot (Hermes profile) with the handle it answers to.
public struct RoomMember: Hashable, Sendable, Identifiable {
    public var memberID: String
    /// The Hermes profile that takes this member's turns.
    public var profile: String
    /// What `@handle` addresses this member; the profile name, except `hermes` for the default profile.
    public var handle: String
    public var displayName: String?

    public var id: String { memberID }

    public init(memberID: String, profile: String, handle: String, displayName: String? = nil) {
        self.memberID = memberID
        self.profile = profile
        self.handle = handle
        self.displayName = displayName
    }

    /// Legacy rows may lack some fields: the profile, handle and member id stand in for each other.
    public init?(json: JSONValue) {
        let profile = json.roomText("profile")
        let handle = json.roomText("handle")
        guard let memberID = json.roomText("member_id") ?? profile ?? handle else { return nil }
        self.init(
            memberID: memberID,
            profile: profile ?? memberID,
            handle: handle ?? profile ?? memberID,
            displayName: json.roomText("display_name")
        )
    }
}

/// A group chat as `groups.list` / `groups.create` / `groups.state` / `groups.rename` report it.
public struct HostedRoom: Hashable, Sendable, Identifiable {
    public var roomID: String
    public var name: String
    public var members: [RoomMember]
    public var authorityGatewayID: String?
    public var authorityEpoch: Int?
    public var revision: Int
    public var createdAt: Date?
    public var updatedAt: Date?
    public var disbandedAt: Date?
    /// Sequence number of the newest log event (`nil` when the server did not say).
    public var latestSeq: Int?

    public var id: String { roomID }

    public init(
        roomID: String,
        name: String,
        members: [RoomMember],
        authorityGatewayID: String? = nil,
        authorityEpoch: Int? = nil,
        revision: Int = 0,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        disbandedAt: Date? = nil,
        latestSeq: Int? = nil
    ) {
        self.roomID = roomID
        self.name = name
        self.members = members
        self.authorityGatewayID = authorityGatewayID
        self.authorityEpoch = authorityEpoch
        self.revision = revision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.disbandedAt = disbandedAt
        self.latestSeq = latestSeq
    }

    public init?(json: JSONValue) {
        guard let roomID = json.roomText("room_id") else { return nil }
        self.init(
            roomID: roomID,
            name: json["name"]?.stringValue ?? "",
            members: (json["members"]?.arrayValue ?? []).compactMap(RoomMember.init(json:)),
            authorityGatewayID: json.roomText("authority_gateway_id"),
            authorityEpoch: json["authority_epoch"]?.intValue,
            revision: json["revision"]?.intValue ?? 0,
            createdAt: json.roomDate("created_at"),
            updatedAt: json.roomDate("updated_at"),
            disbandedAt: json.roomDate("disbanded_at"),
            latestSeq: json["latest_seq"]?.intValue
        )
    }

    public func member(id: String) -> RoomMember? { members.first { $0.memberID == id } }

    public func member(handle: String) -> RoomMember? {
        members.first { $0.handle.caseInsensitiveCompare(handle) == .orderedSame }
    }
}

/// A member as `groups.create` takes it: the app proposes the roster, the server validates it.
public struct RoomMemberDraft: Hashable, Sendable {
    public var profile: String
    public var handle: String
    public var displayName: String?

    public init(profile: String, handle: String, displayName: String? = nil) {
        self.profile = profile
        self.handle = handle
        self.displayName = displayName
    }

    /// Desktop's roster row: the profile doubles as the member id and the target is local to the gateway.
    public var wireJSON: JSONValue {
        var row: [String: JSONValue] = [
            "member_id": .string(profile),
            "profile": .string(profile),
            "handle": .string(handle),
            "target": .object(["kind": .string("local"), "profile": .string(profile)]),
        ]
        if let displayName, !displayName.isEmpty { row["display_name"] = .string(displayName) }
        return .object(row)
    }

    /// The handle a profile is addressed by in a room: its name, and `hermes` for the primary profile (`default`).
    public static func handle(forProfile profile: String) -> String {
        profile == "default" ? "hermes" : profile
    }
}

/// How a message that names nobody is routed (`groups.context`).
public enum RoomRouting: String, Hashable, Sendable, CaseIterable {
    /// Every member may answer.
    case everyone
    /// The lead member decides who answers.
    case lead
    /// A short model call picks who answers (`auxiliary.group_router`).
    case auto
}

/// The purpose and shared notes every member's turn carries, plus the routing choice.
public struct RoomContext: Hashable, Sendable {
    public var purpose: String
    public var notes: String
    public var routing: RoomRouting
    public var leadMemberID: String?

    /// The server caps the notes at this many UTF-8 bytes after trimming (`validate_context`).
    public static let maxNotesBytes = 4_096

    public init(purpose: String = "", notes: String = "", routing: RoomRouting = .everyone, leadMemberID: String? = nil) {
        self.purpose = purpose
        self.notes = notes
        self.routing = routing
        self.leadMemberID = leadMemberID
    }

    public init(json: JSONValue) {
        self.init(
            purpose: json["purpose"]?.stringValue ?? "",
            notes: json["notes"]?.stringValue ?? "",
            routing: json["routing"]?.stringValue.flatMap(RoomRouting.init(rawValue:)) ?? .everyone,
            leadMemberID: json.roomText("lead_member_id")
        )
    }

    public var notesByteCount: Int { notes.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count }
}

/// `groups.capabilities`: whether this gateway hosts rooms at all and what it can do.
public struct RoomCapabilities: Hashable, Sendable {
    public var protocolVersion: Int
    /// The room driver (the part that schedules member turns) runs.
    public var driver: Bool
    public var methods: [String]
    public var features: [String]
    /// The most events one `groups.log` page returns.
    public var maxLogLimit: Int

    public init(protocolVersion: Int = 0, driver: Bool = false, methods: [String] = [], features: [String] = [], maxLogLimit: Int = 500) {
        self.protocolVersion = protocolVersion
        self.driver = driver
        self.methods = methods
        self.features = features
        self.maxLogLimit = maxLogLimit
    }

    public init(json: JSONValue) {
        self.init(
            protocolVersion: json["protocol_version"]?.intValue ?? 0,
            driver: json["driver"]?.boolValue ?? false,
            methods: (json["methods"]?.arrayValue ?? []).compactMap(\.stringValue),
            features: (json["features"]?.arrayValue ?? []).compactMap(\.stringValue),
            maxLogLimit: json["max_log_limit"]?.intValue ?? 500
        )
    }

    /// The calls the app needs to list, create, read and talk to rooms.
    public static let requiredMethods = ["groups.list", "groups.create", "groups.state", "groups.log", "groups.send"]

    public func supports(_ method: String) -> Bool { methods.contains(method) }

    /// Rooms are usable: the driver runs and every method the app needs exists.
    public var isUsable: Bool { driver && Self.requiredMethods.allSatisfy(supports) }
}

/// A file of a group chat message: what `groups.attachment.upload` answers and what a message's manifest holds
/// (`attachment_id`, `kind`, `name`, `mime`, `size`).
public struct RoomAttachment: Hashable, Sendable, Identifiable {
    /// The kinds the server accepts; a kind it adds later reads as a plain file.
    public enum Kind: String, Hashable, Sendable {
        case image, pdf, file
    }

    public var attachmentID: String
    public var kind: Kind
    public var name: String
    public var mime: String
    public var size: Int

    public var id: String { attachmentID }

    /// What a message takes (`hosted_room_attachments.py`): at most 8 files, 15 MB each and 25 MB together.
    public static let maxPerMessage = 8
    public static let maxBytes = 15_000_000
    public static let maxTotalBytes = 25_000_000

    public init(attachmentID: String, kind: Kind, name: String, mime: String, size: Int) {
        self.attachmentID = attachmentID
        self.kind = kind
        self.name = name
        self.mime = mime
        self.size = size
    }

    public init?(json: JSONValue) {
        guard let attachmentID = json.roomText("attachment_id"), let name = json.roomText("name") else { return nil }
        self.init(
            attachmentID: attachmentID,
            kind: json.roomText("kind").flatMap(Kind.init(rawValue:)) ?? .file,
            name: name,
            mime: json.roomText("mime") ?? "application/octet-stream",
            size: json["size"]?.intValue ?? 0
        )
    }

    /// The entry `groups.send` takes in its manifest: exactly these five fields (the upload receipt's others are refused).
    public var wireJSON: JSONValue {
        .object([
            "attachment_id": .string(attachmentID), "kind": .string(kind.rawValue), "name": .string(name),
            "mime": .string(mime), "size": .number(Double(size)),
        ])
    }

    /// How the server files a picked file: pictures by their type, PDFs by theirs, anything else as a file.
    public static func kind(forMIME mime: String) -> Kind {
        let type = mime.lowercased()
        if type.hasPrefix("image/") { return .image }
        return type == "application/pdf" ? .pdf : .file
    }
}
